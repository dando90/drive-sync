package it.drivesync.drivesync

import android.content.Context
import android.content.ContentValues
import android.content.pm.ApplicationInfo
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.security.MessageDigest

/** Experimental debug-only creation. A lost response must not be retried.
 * SAF itself does not promise atomic no-replace semantics for every provider. */
class SafJournalCreate(private val context: Context,
                       private val databaseFile: File = context.getDatabasePath("drivesync_history.sqlite")) {
    private data class Pending(val root: String, val stageKey: String, val hash: String, val size: Long)

    fun create(token: String, pairId: String, path: String, operationId: String,
               expectedSize: Long): Map<String, Any> {
        require(pairId.isNotEmpty() && operationId.matches(Regex("^[a-f0-9]{32}$")) && expectedSize >= 0)
        check(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0)
        return ProcessFileLock.runWithLease(token) {
            val before = load(pairId, path, operationId)
            check(before.size == expectedSize) { "Dimensione sorgente non corrispondente" }
            val tree = Uri.parse(before.root)
            SafExperimentalAccess.requireAllowed(context, tree)
            val directory = File(context.filesDir.canonicalFile, "download-staging").canonicalFile
            val source = File(directory, "${before.stageKey}.partial")
            check(directory.parentFile == context.filesDir.canonicalFile &&
                source.absoluteFile == source.canonicalFile && source.isFile && source.length() == before.size) {
                "Sorgente temporanea non valida"
            }
            val modified = source.lastModified()
            val digest = MessageDigest.getInstance("SHA-256")
            source.inputStream().use { input ->
                val bytes = ByteArray(64 * 1024)
                while (true) {
                    val count = input.read(bytes)
                    if (count < 0) break
                    if (count > 0) digest.update(bytes, 0, count)
                }
            }
            val hash = digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
            check(source.isFile && source.length() == before.size && source.lastModified() == modified &&
                hash == before.hash && load(pairId, path, operationId) == before) {
                "Sorgente o registro cambiati"
            }
            claim(pairId, path, operationId, before)
            // If creation succeeds and the reply is lost, the caller retains
            // phase 'creating' and must not automatically call create again.
            val created = SafExperimentalCreate(context).create(tree, path)
            check(load(pairId, path, operationId) == before) { "Registro modificato" }
            val uri = created["uri"] as String
            val identity = context.contentResolver.openFileDescriptor(Uri.parse(uri), "r")?.use {
                Os.fstat(it.fileDescriptor)
            } ?: error("Documento creato non verificabile")
            check(OsConstants.S_ISREG(identity.st_mode) && identity.st_size == 0L) {
                "Documento creato non verificabile"
            }
            SQLiteDatabase.openDatabase(databaseFile.canonicalPath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
                val values = ContentValues().apply {
                    put("document_uri", uri)
                    put("device", identity.st_dev)
                    put("inode", identity.st_ino)
                }
                check(db.update("download_creation_attempts", values,
                    "operation_id = ? AND document_uri IS NULL AND device IS NULL AND inode IS NULL",
                    arrayOf(operationId)) == 1) { "Identità locale non registrata" }
            }
            created + mapOf("rootUri" to before.root)
        }
    }

    private fun claim(pairId: String, path: String, operationId: String, expected: Pending) {
        // load() has already restricted the database to the app database or a
        // debug-only isolated fixture. The unique row survives process death.
        SQLiteDatabase.openDatabase(databaseFile.canonicalPath, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.beginTransaction()
            try {
                db.execSQL("""
                    INSERT INTO download_creation_attempts (operation_id)
                    SELECT p.operation_id FROM download_publications p
                    JOIN download_publication_sources s ON s.operation_id = p.operation_id
                    WHERE p.pair_id = ? AND p.path = ? AND p.operation_id = ?
                      AND p.phase = 'creating' AND p.document_id IS NULL
                      AND p.root_id = ? AND p.stage_key = ? AND s.fingerprint = ? AND s.size = ?
                """.trimIndent(), arrayOf<Any>(pairId, path, operationId, expected.root,
                    expected.stageKey, expected.hash, expected.size))
                check(db.compileStatement("SELECT changes()").use { it.simpleQueryForLong() } == 1L) {
                    "Operazione download cambiata"
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
        }
    }

    private fun load(pairId: String, path: String, operationId: String): Pending {
        val file = databaseFile.canonicalFile
        val production = context.getDatabasePath("drivesync_history.sqlite").canonicalFile
        check(file == production || (file.parentFile == context.cacheDir.canonicalFile &&
            file.name.startsWith("drivesync-probe-") && file.name.endsWith(".sqlite")))
        check(file.isFile) { "Registro non disponibile" }
        return SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
            db.rawQuery("""
                SELECT p.root_id, p.stage_key, s.fingerprint, s.size
                FROM download_publications p
                JOIN download_publication_sources s ON s.operation_id = p.operation_id
                WHERE p.pair_id = ? AND p.path = ? AND p.operation_id = ?
                  AND p.phase = 'creating' AND p.document_id IS NULL
            """.trimIndent(), arrayOf(pairId, path, operationId)).use { rows ->
                check(rows.moveToFirst() && (0..2).all { rows.getType(it) == Cursor.FIELD_TYPE_STRING } &&
                    rows.getType(3) == Cursor.FIELD_TYPE_INTEGER) { "Operazione non disponibile" }
                val value = Pending(rows.getString(0), rows.getString(1), rows.getString(2), rows.getLong(3))
                check(!rows.moveToNext() && value.root.isNotEmpty() &&
                    value.stageKey.matches(Regex("^[a-f0-9]{64}$")) &&
                    value.hash.matches(Regex("^[a-f0-9]{64}$")) && value.size >= 0) { "Registro non valido" }
                value
            }
        }
    }
}
