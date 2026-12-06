package it.drivesync.drivesync

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.system.Os
import android.system.OsConstants
import java.security.MessageDigest

/**
 * Debug-only experiment on a newly created disposable file. The caller must
 * explicitly select an isolated test directory. The file is never deleted
 * automatically, including on an uncertain creation or a failed check.
 * This is not a production writer or proof of atomic publication.
 */
class SafAppendWriteProbe(private val context: Context) {
    fun run(tree: Uri, name: String) {
        SafExperimentalAccess.requireAllowed(context, tree)
        require(Regex("^drivesync-prova-[a-f0-9]{32}\\.txt$").matches(name))
        // Require an actually empty dedicated directory before creating a test
        // file. This is a precondition, not an atomic exclusion of other apps.
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(
            tree, DocumentsContract.getTreeDocumentId(tree))
        val cursor = context.contentResolver.query(children,
            arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID), null, null, null)
            ?: error("Cartella di prova non accessibile")
        cursor.use { rows ->
            check(!rows.extras.getBoolean(DocumentsContract.EXTRA_LOADING, false) &&
                !rows.extras.containsKey(DocumentsContract.EXTRA_ERROR) && !rows.moveToFirst())
        }
        val scanner = SafScanner(context.contentResolver)
        val created = SafExperimentalCreate(context).create(tree, name)
        val uri = Uri.parse(created["uri"] as String)
        val chunks = listOf("DriveSync ".toByteArray(), "prova\n".toByteArray())
        val expected = mutableListOf<Byte>()
        for (chunk in chunks) {
            val before = scanner.scan(tree, name).single()
            check(before["uri"] == uri.toString() && before["size"] == expected.size.toLong())
            val expectedHash = MessageDigest.getInstance("SHA-256").digest(expected.toByteArray())
                .joinToString("") { "%02x".format(it.toInt() and 0xff) }
            check(before["sha256"] == expectedHash)
            context.contentResolver.openFileDescriptor(uri, "r")?.use { read ->
                val original = Os.fstat(read.fileDescriptor)
                check(OsConstants.S_ISREG(original.st_mode) && original.st_size == expected.size.toLong())
                context.contentResolver.openFileDescriptor(uri, "wa")?.use { write ->
                    val opened = Os.fstat(write.fileDescriptor)
                    val flags = Os.fcntlInt(write.fileDescriptor, OsConstants.F_GETFL, 0)
                    check(OsConstants.S_ISREG(opened.st_mode) && opened.st_dev == original.st_dev &&
                        opened.st_ino == original.st_ino && opened.st_size == original.st_size &&
                        flags and OsConstants.O_APPEND != 0)
                    var offset = 0
                    while (offset < chunk.size) {
                        val count = Os.write(write.fileDescriptor, chunk, offset, chunk.size - offset)
                        check(count > 0)
                        offset += count
                    }
                    Os.fsync(write.fileDescriptor)
                } ?: error("Scrittura non disponibile")
            } ?: error("Lettura non disponibile")
            expected.addAll(chunk.toList())
        }
        val after = scanner.scan(tree, name).single()
        val hash = MessageDigest.getInstance("SHA-256").digest(expected.toByteArray())
            .joinToString("") { "%02x".format(it.toInt() and 0xff) }
        check(after["uri"] == uri.toString() && after["size"] == expected.size.toLong() &&
            after["sha256"] == hash)
    }
}
