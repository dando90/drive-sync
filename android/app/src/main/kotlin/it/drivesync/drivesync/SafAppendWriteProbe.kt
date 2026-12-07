package it.drivesync.drivesync

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import java.io.File
import java.security.MessageDigest
import java.util.UUID

class ProbeFolderNotEmpty : IllegalStateException()

/** Debug-only probe on a new disposable file in a user-selected empty folder. */
class SafAppendWriteProbe(private val context: Context) {
    fun run(tree: Uri, name: String) {
        SafExperimentalAccess.requireAllowed(context, tree)
        require(Regex("^drivesync-prova-[a-f0-9]{32}\\.txt$").matches(name))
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
        try {
            val payload = ByteArray(AppendPrefix.CHUNK_SIZE + 57) { (it * 31).toByte() }
            source.outputStream().use { output -> output.write(payload); output.fd.sync() }
            val hash = MessageDigest.getInstance("SHA-256").digest(payload)
                .joinToString("") { "%02x".format(it.toInt() and 0xff) }
            val scanner = SafScanner(context.contentResolver)
            val created = SafExperimentalCreate(context).create(tree, name)
            val uri = created["uri"] as String
            val writer = SafExperimentalAppendChunk(context)
            val first = writer.append(tree, name, uri, source, hash, 0)
            check(first == AppendPrefix.CHUNK_SIZE.toLong())
            val before = scanner.scan(tree, name).single()
            val rejected = try {
                writer.append(tree, name, uri, source, hash, 0)
                false
            } catch (error: IllegalStateException) {
                error.message == "Documento locale modificato"
            }
            check(rejected && scanner.scan(tree, name).single() == before) {
                "Il controllo della posizione non è riuscito"
            }
            val complete = writer.append(tree, name, uri, source, hash, first)
            check(complete == payload.size.toLong())
            val after = scanner.scan(tree, name).single()
            check(after["uri"] == uri && after["size"] == payload.size.toLong() &&
                after["sha256"] == hash)
        } finally {
            // This randomly named private file was exclusively created above.
            // The user-visible test document is deliberately not deleted.
            source.delete()
        }
    }
}
