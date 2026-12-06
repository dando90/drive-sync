package it.drivesync.drivesync

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract

/** Reads bounded chunks after checking that the selected document has not changed. */
class SafReader(private val resolver: ContentResolver) {
    fun read(uri: Uri, offset: Long, count: Int, size: Long, modified: Long): ByteArray {
        require(offset >= 0 && count in 1..262144 && size >= count && offset <= size - count && modified > 0) { "Intervallo non valido" }
        checkMetadata(uri, size, modified)
        val result = ByteArray(count)
        resolver.openInputStream(uri)?.use { stream ->
            var skipped = 0L
            while (skipped < offset) {
                if (Thread.currentThread().isInterrupted) throw InterruptedException("Lettura annullata")
                val step = stream.skip(offset - skipped)
                if (step > 0) skipped += step else {
                    check(stream.read() >= 0) { "File troncato durante la lettura" }
                    skipped++
                }
            }
            var position = 0
            while (position < count) {
                if (Thread.currentThread().isInterrupted) throw InterruptedException("Lettura annullata")
                val read = stream.read(result, position, count - position)
                check(read > 0) { "File troncato durante la lettura" }
                position += read
            }
        } ?: throw IllegalStateException("Impossibile leggere il file")
        checkMetadata(uri, size, modified)
        return result
    }

    private fun checkMetadata(uri: Uri, size: Long, modified: Long) {
        val columns = arrayOf(DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED, DocumentsContract.Document.COLUMN_FLAGS)
        val cursor = resolver.query(uri, columns, null, null, null)
            ?: throw IllegalStateException("Impossibile leggere i metadati")
        cursor.use { row ->
            check(!row.extras.getBoolean(DocumentsContract.EXTRA_LOADING, false) &&
                !row.extras.containsKey(DocumentsContract.EXTRA_ERROR)) { "Metadati incompleti" }
            check(row.moveToFirst()) { "File non trovato" }
            val sizeColumn = row.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
            val timeColumn = row.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
            val flagsColumn = row.getColumnIndex(DocumentsContract.Document.COLUMN_FLAGS)
            check(sizeColumn >= 0 && timeColumn >= 0 && flagsColumn >= 0 &&
                !row.isNull(sizeColumn) && !row.isNull(timeColumn) && !row.isNull(flagsColumn) &&
                row.getLong(sizeColumn) == size && row.getLong(timeColumn) == modified) { "File modificato durante il trasferimento" }
            val flags = row.getInt(flagsColumn)
            check(flags and (DocumentsContract.Document.FLAG_PARTIAL or DocumentsContract.Document.FLAG_VIRTUAL_DOCUMENT) == 0) { "Documento non disponibile completamente" }
            check(!row.moveToNext()) { "Metadati ambigui" }
            check(!row.extras.getBoolean(DocumentsContract.EXTRA_LOADING, false) &&
                !row.extras.containsKey(DocumentsContract.EXTRA_ERROR)) { "Metadati incompleti" }
        }
    }
}
