package it.drivesync.drivesync

import android.content.Context
import android.content.pm.ApplicationInfo
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import java.io.File

/** Experimental debug-only bridge. The intent remains durable on any failure.
 * It does not provide exclusive SAF creation or atomic publication. */
class SafJournalAppend(private val context: Context,
                       private val databaseFile: File = context.getDatabasePath("drivesync_history.sqlite")) {
    private data class Pending(val root: String, val document: String,
                               val stageKey: String, val hash: String, val size: Long,
                               val device: Long, val inode: Long)

    fun append(token: String, pairId: String, path: String, operationId: String,
               offset: Long, expectedSize: Long, cancelled: () -> Boolean = { false }): Long {
        require(pairId.isNotEmpty() && operationId.matches(Regex("^[a-f0-9]{32}$")))
        require(offset >= 0 && expectedSize >= offset)
        check(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            "Funzione disponibile solo per prove"
        }
        return ProcessFileLock.runWithLease(token) {
            check(!cancelled()) { "Operazione interrotta" }
            val before = load(pairId, path, operationId)
            check(before.size == expectedSize) { "Dimensione sorgente non corrispondente" }
            val tree = Uri.parse(before.root)
            SafExperimentalAccess.requireAllowed(context, tree)
            val stage = File(File(context.filesDir.canonicalFile, "download-staging"),
                "${before.stageKey}.partial")
            check(stage.length() == before.size) { "Sorgente temporanea non valida" }
            val next = SafExperimentalAppendChunk(context).append(
                tree, path, before.document, stage, before.hash, offset, before.device, before.inode, cancelled)
            check(next <= expectedSize && (offset == expectedSize || next > offset)) {
                "Avanzamento non valido"
            }
            check(!cancelled() && load(pairId, path, operationId) == before) {
                "Operazione modificata o interrotta"
            }
            next
        }
    }

    private fun load(pairId: String, path: String, operationId: String): Pending {
        val file = databaseFile.canonicalFile
        val production = context.getDatabasePath("drivesync_history.sqlite").canonicalFile
        check(file == production || (file.parentFile == context.cacheDir.canonicalFile &&
            file.name.startsWith("drivesync-probe-") && file.name.endsWith(".sqlite"))) {
            "Registro non valido"
        }
        check(file.isFile) { "Registro non disponibile" }
        return SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
            db.rawQuery("""
                SELECT p.root_id, p.document_id, p.stage_key, s.fingerprint, s.size, a.device, a.inode
                FROM download_publications p
                JOIN download_publication_sources s ON s.operation_id = p.operation_id
                JOIN download_creation_attempts a ON a.operation_id = p.operation_id
                    AND a.document_uri = p.document_id
                WHERE p.pair_id = ? AND p.path = ? AND p.operation_id = ? AND p.phase = 'created'
            """.trimIndent(), arrayOf(pairId, path, operationId)).use { rows ->
                check(rows.moveToFirst() && (0..3).all { rows.getType(it) == Cursor.FIELD_TYPE_STRING } &&
                    (4..6).all { rows.getType(it) == Cursor.FIELD_TYPE_INTEGER }) { "Operazione non disponibile" }
                val value = Pending(rows.getString(0), rows.getString(1), rows.getString(2),
                    rows.getString(3), rows.getLong(4), rows.getLong(5), rows.getLong(6))
                check(!rows.moveToNext() && value.root.isNotEmpty() && value.document.isNotEmpty() &&
                    value.stageKey.matches(Regex("^[a-f0-9]{64}$")) &&
                    value.hash.matches(Regex("^[a-f0-9]{64}$")) && value.size >= 0) {
                    "Registro non valido"
                }
                value
            }
        }
    }
}
