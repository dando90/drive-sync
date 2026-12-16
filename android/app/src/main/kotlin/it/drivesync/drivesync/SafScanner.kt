package it.drivesync.drivesync

import android.content.ContentResolver
import android.database.Cursor
import android.net.Uri
import android.provider.DocumentsContract
import java.security.MessageDigest

/** Produces a complete read-only inventory or throws. */
class SafScanner(private val resolver: ContentResolver) {
    private data class Directory(val id: String, val prefix: String, val expectedName: String? = null)

    fun scan(tree: Uri, targetFile: String? = null, allowMissing: Boolean = false): List<Map<String, Any>> {
        require(!allowMissing || targetFile != null) { "Percorso richiesto" }
        if (targetFile != null) {
            require(!targetFile.contains('\\') && targetFile.split('/').all { it.isNotEmpty() && it != "." && it != ".." }) { "Percorso non valido" }
        }
        val result = mutableListOf<Map<String, Any>>()
        val pending = ArrayDeque<Directory>()
        val visited = mutableSetOf<String>()
        val root = Directory(DocumentsContract.getTreeDocumentId(tree), "")
        val documentIds = mutableSetOf(root.id)
        verifyDirectory(tree, root)
        pending.add(root)
        val scanned = mutableListOf<Directory>()
        val listings = mutableMapOf<String, DirectoryListing>()
        while (pending.isNotEmpty()) {
            checkInterrupted()
            val directory = pending.removeLast()
            check(visited.add(directory.id)) { "Ciclo nelle cartelle" }
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, directory.id)
            val columns = arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                DocumentsContract.Document.COLUMN_SIZE,
                DocumentsContract.Document.COLUMN_FLAGS
            )
            val names = mutableSetOf<String>()
            val entries = DirectoryListing()
            val cursor = resolver.query(children, columns, null, null, null)
                ?: throw IllegalStateException("Impossibile leggere la cartella")
            cursor.use { rows ->
                rows.requireComplete()
                while (rows.moveToNext()) {
                    checkInterrupted()
                    val id = rows.requiredString(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                    val name = rows.requiredString(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                    val mime = rows.requiredString(DocumentsContract.Document.COLUMN_MIME_TYPE)
                    check(id.isNotEmpty() && mime.isNotEmpty()) { "Metadati locali non validi" }
                    check(documentIds.add(id)) { "Documento locale duplicato" }
                    require(name.isNotEmpty() && name != "." && name != ".." && !name.contains('/') && !name.contains('\\')) { "Nome non valido" }
                    check(names.add(name)) { "Nome duplicato: ${directory.prefix}$name" }
                    val path = directory.prefix + name
                    val flagsIndex = rows.getColumnIndex(DocumentsContract.Document.COLUMN_FLAGS)
                    check(flagsIndex >= 0 && !rows.isNull(flagsIndex)) { "Metadati documento incompleti: $path" }
                    val flags = rows.getInt(flagsIndex)
                    val inspectFile = mime != DocumentsContract.Document.MIME_TYPE_DIR &&
                        (targetFile == null || path == targetFile)
                    if (inspectFile) {
                        entries.add(id, name, mime, contentFlags(flags),
                            rows.requiredLong(DocumentsContract.Document.COLUMN_SIZE),
                            rows.requiredLong(DocumentsContract.Document.COLUMN_LAST_MODIFIED))
                    } else {
                        entries.add(id, name, mime, contentFlags(flags))
                    }
                    if (targetFile != null && path != targetFile && !targetFile.startsWith("$path/")) continue
                    check(flags and DocumentsContract.Document.FLAG_PARTIAL == 0) { "Documento parziale: $path" }
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        check(targetFile == null || path != targetFile) { "Il percorso è una cartella" }
                        if (targetFile == null) result.add(mapOf("type" to "directory", "path" to path))
                        pending.add(Directory(id, "$path/", name))
                        continue
                    }
                    check(targetFile == null || path == targetFile) { "Un componente del percorso non è una cartella" }
                    check(flags and DocumentsContract.Document.FLAG_VIRTUAL_DOCUMENT == 0) { "Documento virtuale non supportato: $path" }
                    val expectedTime = rows.requiredLong(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                    val expectedSize = rows.requiredLong(DocumentsContract.Document.COLUMN_SIZE)
                    check(expectedTime > 0 && expectedSize >= 0) { "Metadati non validi: $path" }
                    val fileUri = DocumentsContract.buildDocumentUriUsingTree(tree, id)
                    val digest = MessageDigest.getInstance("SHA-256")
                    var byteCount = 0L
                    resolver.openInputStream(fileUri)?.use { input ->
                        val buffer = ByteArray(128 * 1024)
                        while (true) {
                            checkInterrupted()
                            val count = input.read(buffer)
                            checkInterrupted()
                            if (count < 0) break
                            if (count > 0) { digest.update(buffer, 0, count); byteCount += count }
                        }
                    } ?: throw IllegalStateException("Impossibile leggere: $path")
                    check(byteCount == expectedSize) { "File modificato durante la lettura: $path" }
                    val verifyColumns = arrayOf(DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                        DocumentsContract.Document.COLUMN_SIZE, DocumentsContract.Document.COLUMN_FLAGS)
                    val verify = resolver.query(fileUri, verifyColumns, null, null, null)
                        ?: throw IllegalStateException("Impossibile rileggere metadati: $path")
                    verify.use { current ->
                        current.requireComplete()
                        check(current.moveToFirst() && current.requiredLong(DocumentsContract.Document.COLUMN_LAST_MODIFIED) == expectedTime && current.requiredLong(DocumentsContract.Document.COLUMN_SIZE) == expectedSize) { "File modificato durante la scansione: $path" }
                        val currentFlagsIndex = current.getColumnIndex(DocumentsContract.Document.COLUMN_FLAGS)
                        check(currentFlagsIndex >= 0 && !current.isNull(currentFlagsIndex)) { "Metadati documento incompleti: $path" }
                        check(current.getInt(currentFlagsIndex) and
                            (DocumentsContract.Document.FLAG_PARTIAL or DocumentsContract.Document.FLAG_VIRTUAL_DOCUMENT) == 0) { "Documento non disponibile completamente: $path" }
                        check(!current.moveToNext()) { "Metadati documento ambigui: $path" }
                        current.requireComplete()
                    }
                    val hash = digest.digest().joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
                    result.add(mapOf("type" to "file", "path" to path, "uri" to fileUri.toString(), "size" to expectedSize, "sha256" to hash, "modifiedMillis" to expectedTime))
                }
                rows.requireComplete()
            }
            listings[directory.id] = entries
            scanned.add(directory)
        }
        for (directory in scanned.asReversed()) {
            checkInterrupted()
            verifyDirectory(tree, directory)
        }
        for (directory in scanned.asReversed()) {
            checkInterrupted()
            verifyListing(tree, directory, listings.getValue(directory.id), targetFile)
        }
        checkInterrupted()
        if (targetFile != null && !allowMissing) check(result.size == 1) { "File locale non trovato" }
        return result
    }

    /** Recheck each parent listing to detect entries added, removed or moved. */
    private fun verifyListing(tree: Uri, directory: Directory, expected: DirectoryListing, targetFile: String?) {
        val actual = DirectoryListing()
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, directory.id)
        val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_FLAGS,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED)
        val cursor = resolver.query(children, columns, null, null, null)
            ?: throw IllegalStateException("Cartella locale non disponibile")
        cursor.use { rows ->
            rows.requireComplete()
            while (rows.moveToNext()) {
                checkInterrupted()
                val name = rows.requiredString(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val id = rows.requiredString(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val mime = rows.requiredString(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val flagsIndex = rows.getColumnIndex(DocumentsContract.Document.COLUMN_FLAGS)
                check(flagsIndex >= 0 && !rows.isNull(flagsIndex)) { "Metadati documento incompleti" }
                val flags = contentFlags(rows.getInt(flagsIndex))
                val path = directory.prefix + name
                if (mime != DocumentsContract.Document.MIME_TYPE_DIR && (targetFile == null || path == targetFile)) {
                    actual.add(id, name, mime, flags,
                        rows.requiredLong(DocumentsContract.Document.COLUMN_SIZE),
                        rows.requiredLong(DocumentsContract.Document.COLUMN_LAST_MODIFIED))
                } else {
                    actual.add(id, name, mime, flags)
                }
            }
            rows.requireComplete()
        }
        check(expected.sameContents(actual)) { "Gerarchia locale modificata" }
    }

    private fun contentFlags(flags: Int): Int = flags and
        (DocumentsContract.Document.FLAG_PARTIAL or DocumentsContract.Document.FLAG_VIRTUAL_DOCUMENT)

    private fun checkInterrupted() {
        if (Thread.currentThread().isInterrupted) throw InterruptedException("Scansione annullata")
    }

    /** A successful empty children query does not prove a directory exists. */
    private fun verifyDirectory(tree: Uri, directory: Directory) {
        val uri = DocumentsContract.buildDocumentUriUsingTree(tree, directory.id)
        val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_FLAGS)
        val cursor = resolver.query(uri, columns, null, null, null)
            ?: throw IllegalStateException("Cartella locale non disponibile")
        cursor.use { rows ->
            rows.requireComplete()
            check(rows.moveToFirst() &&
                rows.requiredString(DocumentsContract.Document.COLUMN_DOCUMENT_ID) == directory.id &&
                rows.requiredString(DocumentsContract.Document.COLUMN_MIME_TYPE) == DocumentsContract.Document.MIME_TYPE_DIR &&
                (directory.expectedName == null || rows.requiredString(DocumentsContract.Document.COLUMN_DISPLAY_NAME) == directory.expectedName)) {
                "Cartella locale non verificabile"
            }
            val flagsIndex = rows.getColumnIndex(DocumentsContract.Document.COLUMN_FLAGS)
            check(flagsIndex >= 0 && !rows.isNull(flagsIndex) &&
                rows.getInt(flagsIndex) and (DocumentsContract.Document.FLAG_PARTIAL or DocumentsContract.Document.FLAG_VIRTUAL_DOCUMENT) == 0) {
                "Cartella locale non disponibile completamente"
            }
            check(!rows.moveToNext()) { "Metadati cartella ambigui" }
            rows.requireComplete()
        }
    }

    private fun Cursor.requiredString(column: String): String {
        val index = getColumnIndex(column)
        check(index >= 0 && !isNull(index)) { "Metadati mancanti: $column" }
        return getString(index)
    }

    private fun Cursor.requireComplete() {
        check(!extras.getBoolean(DocumentsContract.EXTRA_LOADING, false)) { "Scansione cartella incompleta" }
        check(!extras.containsKey(DocumentsContract.EXTRA_ERROR)) { "Errore durante la scansione della cartella" }
    }

    private fun Cursor.requiredLong(column: String): Long {
        val index = getColumnIndex(column)
        check(index >= 0 && !isNull(index)) { "Metadati mancanti: $column" }
        return getLong(index)
    }
}
