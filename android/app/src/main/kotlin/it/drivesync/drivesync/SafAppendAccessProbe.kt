package it.drivesync.drivesync

import android.content.Context
import android.net.Uri
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants

/**
 * Debug-only diagnostic: opens an already selected ordinary file without
 * truncation and never writes bytes. A positive result is only evidence that
 * this one descriptor can be reopened in append mode; it is not proof of
 * atomic publication, stable identity after reboot, or provider guarantees.
 */
class SafAppendAccessProbe(private val context: Context) {
    fun probe(tree: Uri, path: String): Boolean {
        SafExperimentalAccess.requireAllowed(context, tree)
        val scanner = SafScanner(context.contentResolver)
        val before = scanner.scan(tree, path).single()
        val uri = Uri.parse(before["uri"] as String)
        val canAppend = context.contentResolver.openFileDescriptor(uri, "r")?.use { pfd ->
            val original = Os.fstat(pfd.fileDescriptor)
            if (!OsConstants.S_ISREG(original.st_mode)) return@use false
            try {
                val fd = Os.open("/proc/self/fd/${pfd.fd}",
                    OsConstants.O_WRONLY or OsConstants.O_APPEND or OsConstants.O_CLOEXEC, 0)
                try {
                    val opened = Os.fstat(fd)
                    val flags = Os.fcntlInt(fd, OsConstants.F_GETFL, 0)
                    OsConstants.S_ISREG(opened.st_mode) && opened.st_dev == original.st_dev &&
                        opened.st_ino == original.st_ino && flags and OsConstants.O_APPEND != 0
                } finally {
                    Os.close(fd)
                }
            } catch (_: ErrnoException) {
                false
            } catch (_: SecurityException) {
                false
            }
        } ?: throw IllegalStateException("File non accessibile")
        check(scanner.scan(tree, path).single() == before) { "File cambiato durante la prova" }
        return canAppend
    }
}
