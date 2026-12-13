package it.drivesync.drivesync

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract

/** Read-only preflight. This does not reserve a name or authorize a write. */
class SafTargetResolver(private val resolver: ContentResolver) {
    fun inspect(tree: Uri, relativePath: String): Map<String, Any> {
        val parts = relativePath.split('/')
        require(!relativePath.contains('\\') && parts.all { it.isNotEmpty() && it != "." && it != ".." }) { "Percorso non valido" }
        var parent = DocumentsContract.getTreeDocumentId(tree)
        val visited = mutableSetOf(parent)
        for ((index, name) in parts.withIndex()) {
            val parentUri = DocumentsContract.buildDocumentUriUsingTree(tree, parent)
            val parentColumns = arrayOf(DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_FLAGS)
            val metadata = resolver.query(parentUri, parentColumns, null, null, null)
                ?: throw IllegalStateException("Cartella non accessibile")
            metadata.use { rows ->
                requireComplete(rows.extras)
                check(rows.moveToFirst()) { "Cartella non accessibile" }
                val mime = rows.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val flags = rows.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_FLAGS)
                check(!rows.isNull(mime) && rows.getString(mime) == DocumentsContract.Document.MIME_TYPE_DIR && !rows.isNull(flags)) { "Metadati cartella non validi" }
                val value = rows.getInt(flags)
                check(value and DocumentsContract.Document.FLAG_PARTIAL == 0) { "Cartella parziale" }
                check(value and DocumentsContract.Document.FLAG_DIR_SUPPORTS_CREATE != 0) { "Cartella non scrivibile" }
                check(!rows.moveToNext()) { "Metadati cartella ambigui" }
                requireComplete(rows.extras)
            }
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parent)
            val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_FLAGS)
            val cursor = resolver.query(children, columns, null, null, null)
                ?: throw IllegalStateException("Cartella non accessibile")
            var foundId: String? = null
            var foundMime: String? = null
            var foundFlags = 0
            cursor.use { rows ->
                requireComplete(rows.extras)
                val idColumn = rows.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameColumn = rows.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeColumn = rows.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val flagsColumn = rows.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_FLAGS)
                while (rows.moveToNext()) {
                    check(!rows.isNull(nameColumn)) { "Nome non disponibile" }
                    if (rows.getString(nameColumn) != name) continue
                    check(foundId == null && !rows.isNull(idColumn) && !rows.isNull(mimeColumn) && !rows.isNull(flagsColumn)) { "Elemento ambiguo" }
                    foundId = rows.getString(idColumn)
                    foundMime = rows.getString(mimeColumn)
                    foundFlags = rows.getInt(flagsColumn)
                }
                requireComplete(rows.extras)
            }
            if (index == parts.lastIndex) {
                if (foundId == null) return mapOf("parentUri" to parentUri.toString(), "name" to name, "exists" to false)
                check(foundFlags and DocumentsContract.Document.FLAG_PARTIAL == 0) { "Documento parziale" }
                return mapOf("parentUri" to parentUri.toString(), "name" to name, "exists" to true,
                    "documentUri" to DocumentsContract.buildDocumentUriUsingTree(tree, foundId!!).toString(),
                    "isDirectory" to (foundMime == DocumentsContract.Document.MIME_TYPE_DIR))
            }
            check(foundId != null && foundMime == DocumentsContract.Document.MIME_TYPE_DIR && foundFlags and DocumentsContract.Document.FLAG_PARTIAL == 0) { "Cartella intermedia non disponibile" }
            parent = foundId!!
            check(visited.add(parent)) { "Ciclo nelle cartelle" }
        }
        throw IllegalStateException("Percorso non valido")
    }

    private fun requireComplete(extras: android.os.Bundle) {
        check(!extras.getBoolean(DocumentsContract.EXTRA_LOADING, false) && !extras.containsKey(DocumentsContract.EXTRA_ERROR)) { "Scansione cartella incompleta" }
    }
}
