package it.drivesync.drivesync

import android.content.Context
import android.net.Uri
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest

/**
 * Experimental bounded append for a journal-owned test document only.
 * The caller must hold the shared run lock and validate the durable journal,
 * including the document URI and source identity, before every invocation.
 * It is not a conditional or atomic SAF publication primitive. Other apps
 * can modify the document between checks; it is not connected to the UI.
 * Cancellation is cooperative and cannot interrupt a blocking OS call. A
 * partial write must remain journalled and be verified before any retry.
 */
class SafExperimentalAppendChunk(private val context: Context) {
    fun append(tree: Uri, path: String, expectedUri: String, source: File,
               expectedHash: String, offset: Long, device: Long, inode: Long,
               cancelled: () -> Boolean = { false }): Long {
        fun checkCancelled() { check(!cancelled()) { "Operazione interrotta" } }
        checkCancelled()
        SafExperimentalAccess.requireAllowed(context, tree)
        require(Regex("^[a-f0-9]{64}$").matches(expectedHash))
        val directory = File(context.filesDir, "download-staging").canonicalFile
        val file = source.canonicalFile
        require(directory.parentFile == context.filesDir.canonicalFile && file.parentFile == directory &&
            Regex("^[a-f0-9]{64}\\.partial$").matches(file.name) &&
            source.absoluteFile == file) { "Sorgente temporanea non valida" }
        val beforeSource = file.statOrThrow()
        require(offset >= 0 && offset <= beforeSource.first) { "Posizione non valida" }
        check(hashFile(file, cancelled) == expectedHash && file.statOrThrow() == beforeSource) {
            "Sorgente temporanea modificata"
        }
        val scanner = SafScanner(context.contentResolver)
        val before = scanner.scan(tree, path).single()
        check(before["uri"] == expectedUri && before["size"] == offset) {
            "Documento locale modificato"
        }
        val uri = Uri.parse(expectedUri)
        var prefixHash: ByteArray? = null
        var chunkSize = 0
        FileInputStream(file).use { input ->
            context.contentResolver.openFileDescriptor(uri, "r")?.use { read ->
                val original = Os.fstat(read.fileDescriptor)
                check(OsConstants.S_ISREG(original.st_mode) && original.st_size == offset &&
                    original.st_dev == device && original.st_ino == inode) {
                    "Identità del documento locale cambiata"
                }
                FileInputStream(Os.dup(read.fileDescriptor)).use { target ->
                    val prepared = AppendPrefix.prepare(input, target, offset, beforeSource.first) { cancelled() }
                    val chunk = prepared.chunk
                    prefixHash = prepared.prefixHash
                    chunkSize = chunk.size
                    checkCancelled()
                    if (chunk.isNotEmpty()) {
                        context.contentResolver.openFileDescriptor(uri, "wa")?.use { output ->
                            val opened = Os.fstat(output.fileDescriptor)
                            val flags = Os.fcntlInt(output.fileDescriptor, OsConstants.F_GETFL, 0)
                            check(OsConstants.S_ISREG(opened.st_mode) && opened.st_dev == original.st_dev &&
                                opened.st_ino == original.st_ino && opened.st_size == offset &&
                                flags and OsConstants.O_APPEND != 0) { "Scrittura non verificabile" }
                            var written = 0
                            while (written < chunk.size) {
                                checkCancelled()
                                // Detect changes between partial writes before
                                // adding further bytes. This check is not atomic
                                // with Os.write and does not exclude other apps.
                                val current = Os.fstat(output.fileDescriptor)
                                check(current.st_dev == original.st_dev &&
                                    current.st_ino == original.st_ino &&
                                    current.st_size == offset + written) {
                                    "Documento locale modificato"
                                }
                                val n = Os.write(output.fileDescriptor, chunk, written, chunk.size - written)
                                check(n > 0) { "Scrittura interrotta" }
                                written += n
                            }
                            val completed = Os.fstat(output.fileDescriptor)
                            check(completed.st_dev == original.st_dev &&
                                completed.st_ino == original.st_ino &&
                                completed.st_size == offset + written) {
                                "Documento locale modificato"
                            }
                            Os.fsync(output.fileDescriptor)
                        } ?: error("Scrittura non disponibile")
                    }
                }
            } ?: error("Lettura non disponibile")
        }
        checkCancelled()
        check(file.statOrThrow() == beforeSource && hashFile(file, cancelled) == expectedHash) {
            "Sorgente temporanea modificata"
        }
        val after = scanner.scan(tree, path).single()
        val next = offset + chunkSize
        check(after["uri"] == expectedUri && after["size"] == next &&
            prefixHash != null && after["sha256"] == hex(prefixHash!!)) { "Scrittura non verificata" }
        val finalIdentity = context.contentResolver.openFileDescriptor(uri, "r")?.use {
            Os.fstat(it.fileDescriptor)
        } ?: error("Lettura non disponibile")
        check(OsConstants.S_ISREG(finalIdentity.st_mode) && finalIdentity.st_size == next &&
            finalIdentity.st_dev == device && finalIdentity.st_ino == inode) {
            "Identità del documento locale cambiata"
        }
        return next
    }

    private fun hashFile(file: File, cancelled: () -> Boolean): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                check(!cancelled()) { "Operazione interrotta" }
                val count = input.read(buffer)
                if (count < 0) break
                if (count > 0) digest.update(buffer, 0, count)
            }
        }
        return hex(digest.digest())
    }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }
    private fun File.statOrThrow(): Pair<Long, Long> {
        check(isFile) { "Sorgente temporanea non disponibile" }
        return Pair(length(), lastModified())
    }
}
