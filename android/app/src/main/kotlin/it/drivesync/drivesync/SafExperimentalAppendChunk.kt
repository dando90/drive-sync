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
 */
class SafExperimentalAppendChunk(private val context: Context) {
    fun append(tree: Uri, path: String, expectedUri: String, source: File,
               expectedHash: String, offset: Long): Long {
        SafExperimentalAccess.requireAllowed(context, tree)
        require(Regex("^[a-f0-9]{64}$").matches(expectedHash))
        val directory = File(context.filesDir, "download-staging").canonicalFile
        val file = source.canonicalFile
        require(file.parentFile == directory &&
            Regex("^[a-f0-9]{64}\\.partial$").matches(file.name) &&
            source.absoluteFile == file) { "Sorgente temporanea non valida" }
        val beforeSource = file.statOrThrow()
        require(offset >= 0 && offset <= beforeSource.first) { "Posizione non valida" }
        check(hashFile(file) == expectedHash && file.statOrThrow() == beforeSource) {
            "Sorgente temporanea modificata"
        }
        val scanner = SafScanner(context.contentResolver)
        val before = scanner.scan(tree, path).single()
        check(before["uri"] == expectedUri && before["size"] == offset) {
            "Documento locale modificato"
        }
        val uri = Uri.parse(expectedUri)
        val prefix = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        FileInputStream(file).use { input ->
            context.contentResolver.openFileDescriptor(uri, "r")?.use { read ->
                val original = Os.fstat(read.fileDescriptor)
                check(OsConstants.S_ISREG(original.st_mode) && original.st_size == offset)
                FileInputStream(Os.dup(read.fileDescriptor)).use { target ->
                    var remaining = offset
                    while (remaining > 0) {
                        val count = minOf(buffer.size.toLong(), remaining).toInt()
                        val expected = ByteArray(count)
                        readExactly(input, expected, count)
                        readExactly(target, buffer, count)
                        check(expected.indices.all { expected[it] == buffer[it] }) { "Prefisso locale diverso" }
                        prefix.update(expected)
                        remaining -= count
                    }
                    check(target.read() == -1) { "Documento locale modificato" }
                    context.contentResolver.openFileDescriptor(uri, "wa")?.use { output ->
                        val opened = Os.fstat(output.fileDescriptor)
                        val flags = Os.fcntlInt(output.fileDescriptor, OsConstants.F_GETFL, 0)
                        check(OsConstants.S_ISREG(opened.st_mode) && opened.st_dev == original.st_dev &&
                            opened.st_ino == original.st_ino && opened.st_size == offset &&
                            flags and OsConstants.O_APPEND != 0) { "Scrittura non verificabile" }
                        val count = minOf(256L * 1024, beforeSource.first - offset).toInt()
                        val chunk = ByteArray(count)
                        readExactly(input, chunk, count)
                        prefix.update(chunk)
                        var written = 0
                        while (written < count) {
                            val n = Os.write(output.fileDescriptor, chunk, written, count - written)
                            check(n > 0) { "Scrittura interrotta" }
                            written += n
                        }
                        Os.fsync(output.fileDescriptor)
                    } ?: error("Scrittura non disponibile")
                }
            } ?: error("Lettura non disponibile")
        }
        check(file.statOrThrow() == beforeSource && hashFile(file) == expectedHash) {
            "Sorgente temporanea modificata"
        }
        val after = scanner.scan(tree, path).single()
        val next = offset + minOf(256L * 1024, beforeSource.first - offset)
        check(after["uri"] == expectedUri && after["size"] == next &&
            after["sha256"] == hex(prefix.digest())) { "Scrittura non verificata" }
        return next
    }

    private fun readExactly(input: java.io.InputStream, buffer: ByteArray, length: Int) {
        var offset = 0
        while (offset < length) {
            val n = input.read(buffer, offset, length - offset)
            check(n > 0) { "Lettura incompleta" }
            offset += n
        }
    }

    private fun hashFile(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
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
