package it.drivesync.drivesync

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteConstraintException
import java.io.File
import java.security.MessageDigest
import java.util.UUID

class ProbeFolderNotEmpty : IllegalStateException()

/** Debug-only probe on a new disposable file in a user-selected empty folder. */
class SafAppendWriteProbe(private val context: Context) {
    fun run(tree: Uri, name: String, leaseToken: String) {
        SafExperimentalAccess.requireAllowed(context, tree)
        require(Regex("^drivesync-prova-[a-f0-9]{32}\\.bin$").matches(name))
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(
            tree, DocumentsContract.getTreeDocumentId(tree))
        val cursor = context.contentResolver.query(children,
            arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID), null, null, null)
            ?: error("Cartella di prova non accessibile")
        cursor.use { rows ->
            check(!rows.extras.getBoolean(DocumentsContract.EXTRA_LOADING, false) &&
                !rows.extras.containsKey(DocumentsContract.EXTRA_ERROR))
            if (rows.moveToFirst()) throw ProbeFolderNotEmpty()
        }

        val root = context.filesDir.canonicalFile
        val directory = File(root, "download-staging").canonicalFile
        check(directory.parentFile == root && (directory.isDirectory || directory.mkdirs()))
        val token = (UUID.randomUUID().toString() + UUID.randomUUID().toString()).replace("-", "")
        val source = File(directory, "$token.partial")
        check(source.createNewFile()) { "File temporaneo già presente" }
        var database: File? = null
        try {
            // Keep the diagnostic file readable if the user opens it. The
            // repeated content still exercises a second, partial chunk.
            val line = "DriveSync: prova di scrittura e ripresa.\n".toByteArray(Charsets.UTF_8)
            val payload = ByteArray(AppendPrefix.CHUNK_SIZE + 57) { line[it % line.size] }
            source.outputStream().use { output -> output.write(payload); output.fd.sync() }
            val hash = MessageDigest.getInstance("SHA-256").digest(payload)
                .joinToString("") { "%02x".format(it.toInt() and 0xff) }
            val scanner = SafScanner(context.contentResolver)
            val operationId = UUID.randomUUID().toString().replace("-", "")
            val pairId = "probe-$operationId"
            val testDatabase = File.createTempFile("drivesync-probe-", ".sqlite", context.cacheDir)
            database = testDatabase
            SQLiteDatabase.openOrCreateDatabase(testDatabase, null).use { db ->
                db.execSQL("CREATE TABLE download_publications (pair_id TEXT, path TEXT, operation_id TEXT, root_id TEXT, document_id TEXT, stage_key TEXT, phase TEXT)")
                db.execSQL("CREATE TABLE download_publication_sources (operation_id TEXT, fingerprint TEXT, size INTEGER)")
                db.execSQL("CREATE TABLE download_creation_attempts (operation_id TEXT PRIMARY KEY NOT NULL, document_uri TEXT, device INTEGER, inode INTEGER)")
                db.execSQL("INSERT INTO download_publications VALUES (?, ?, ?, ?, ?, ?, ?)",
                    arrayOf(pairId, name, operationId, tree.toString(), null, token, "creating"))
                db.execSQL("INSERT INTO download_publication_sources VALUES (?, ?, ?)",
                    arrayOf<Any>(operationId, hash, payload.size))
            }
            val creator = SafJournalCreate(context, testDatabase)
            val created = creator.create(leaseToken, pairId, name, operationId, payload.size.toLong())
            val uri = created["uri"] as String
            val afterCreate = scanner.scan(tree, name).single()
            val duplicateRejected = try {
                creator.create(leaseToken, pairId, name, operationId, payload.size.toLong())
                false
            } catch (_: SQLiteConstraintException) { true }
            check(duplicateRejected && scanner.scan(tree, name).single() == afterCreate) {
                "Il controllo della creazione ripetuta non è riuscito"
            }
            SQLiteDatabase.openDatabase(testDatabase.path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
                db.execSQL("UPDATE download_publications SET phase = ?, document_id = ? WHERE operation_id = ?",
                    arrayOf("created", uri, operationId))
            }
            val writer = SafJournalAppend(context, testDatabase)
            val initial = scanner.scan(tree, name).single()
            val rejectedLease = try {
                writer.append("invalid-test-token", pairId, name, operationId, 0, payload.size.toLong())
                false
            } catch (error: IllegalStateException) {
                error.message == "Run lease unavailable"
            }
            check(rejectedLease && scanner.scan(tree, name).single() == initial) {
                "Il controllo del blocco non è riuscito"
            }
            fun invertRecordedInode() {
                SQLiteDatabase.openDatabase(testDatabase.path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
                    db.execSQL("UPDATE download_creation_attempts SET inode = ~inode WHERE operation_id = ?",
                        arrayOf(operationId))
                }
            }
            invertRecordedInode()
            val rejectedIdentity = try {
                writer.append(leaseToken, pairId, name, operationId, 0, payload.size.toLong())
                false
            } catch (error: IllegalStateException) {
                error.message == "Identità del documento locale cambiata"
            } finally {
                invertRecordedInode()
            }
            check(rejectedIdentity && scanner.scan(tree, name).single() == initial) {
                "Il controllo dell'identità locale non è riuscito"
            }
            val first = writer.append(leaseToken, pairId, name, operationId, 0, payload.size.toLong())
            check(first == AppendPrefix.CHUNK_SIZE.toLong())
            val before = scanner.scan(tree, name).single()
            val rejected = try {
                writer.append(leaseToken, pairId, name, operationId, 0, payload.size.toLong())
                false
            } catch (error: IllegalStateException) {
                error.message == "Documento locale modificato"
            }
            check(rejected && scanner.scan(tree, name).single() == before) {
                "Il controllo della posizione non è riuscito"
            }
            SQLiteDatabase.openDatabase(testDatabase.path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
                db.execSQL("UPDATE download_publications SET phase = ? WHERE operation_id = ?",
                    arrayOf("publishing", operationId))
            }
            val rejectedPhase = try {
                writer.append(leaseToken, pairId, name, operationId, first, payload.size.toLong())
                false
            } catch (_: IllegalStateException) { true }
            check(rejectedPhase && scanner.scan(tree, name).single() == before) {
                "Il controllo del registro non è riuscito"
            }
            SQLiteDatabase.openDatabase(testDatabase.path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
                db.execSQL("UPDATE download_publications SET phase = ? WHERE operation_id = ?",
                    arrayOf("created", operationId))
                db.execSQL("DELETE FROM download_publication_sources WHERE operation_id = ?", arrayOf(operationId))
            }
            val rejectedMissingSource = try {
                writer.append(leaseToken, pairId, name, operationId, first, payload.size.toLong())
                false
            } catch (_: IllegalStateException) { true }
            check(rejectedMissingSource && scanner.scan(tree, name).single() == before) {
                "Il controllo della sorgente non è riuscito"
            }
            SQLiteDatabase.openDatabase(testDatabase.path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
                db.execSQL("INSERT INTO download_publication_sources VALUES (?, ?, ?)",
                    arrayOf<Any>(operationId, hash, payload.size))
            }
            val complete = writer.append(leaseToken, pairId, name, operationId, first, payload.size.toLong())
            check(complete == payload.size.toLong())
            val after = scanner.scan(tree, name).single()
            check(after["uri"] == uri && after["size"] == payload.size.toLong() &&
                after["sha256"] == hash)
        } finally {
            // This randomly named private file was exclusively created above.
            // The user-visible test document is deliberately not deleted.
            source.delete()
            database?.delete()
        }
    }
}
