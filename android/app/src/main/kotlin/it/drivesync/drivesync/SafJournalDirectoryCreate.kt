package it.drivesync.drivesync

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.provider.DocumentsContract

/** Debug-only, one registered attempt. SAF does not guarantee atomic names. */
class SafJournalDirectoryCreate(private val context: Context) {
    fun create(token: String, pairId: String, path: String, operationId: String): Map<String, Any> {
        require(pairId.isNotEmpty() && operationId.matches(Regex("^[a-f0-9]{32}$")))
        return ProcessFileLock.runWithLease(token) {
            val database = context.getDatabasePath("drivesync_history.sqlite").canonicalFile
            check(database.isFile) { "Registro non disponibile" }
            fun root(): String = SQLiteDatabase.openDatabase(database.path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
                db.rawQuery("""SELECT root_id FROM local_directory_creations
                    WHERE pair_id = ? AND path = ? AND operation_id = ?
                      AND phase = 'creating' AND document_id IS NULL""".trimIndent(),
                    arrayOf(pairId, path, operationId)).use { rows ->
                    check(rows.moveToFirst() && !rows.isNull(0)) { "Operazione non disponibile" }
                    val result = rows.getString(0)
                    check(result.isNotEmpty() && !rows.moveToNext()) { "Registro non valido" }
                    result
                }
            }
            val expectedRoot = root()
            val tree = Uri.parse(expectedRoot)
            SafExperimentalAccess.requireAllowed(context, tree)
            val resolver = SafTargetResolver(context.contentResolver)
            val before = resolver.inspect(tree, path)
            check(before["exists"] == false) { "Elemento già presente" }
            val parent = Uri.parse(before["parentUri"] as String)
            val name = before["name"] as String
            SQLiteDatabase.openDatabase(database.path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
                db.beginTransaction()
                try {
                    db.execSQL("""INSERT INTO local_directory_attempts (operation_id)
                        SELECT operation_id FROM local_directory_creations
                        WHERE pair_id = ? AND path = ? AND root_id = ? AND operation_id = ?
                          AND phase = 'creating' AND document_id IS NULL""".trimIndent(),
                        arrayOf(pairId, path, expectedRoot, operationId))
                    check(db.compileStatement("SELECT changes()").use { it.simpleQueryForLong() } == 1L)
                    db.setTransactionSuccessful()
                } finally { db.endTransaction() }
            }
            // Once claimed, even a lost reply must never trigger automatic retry.
            val created = DocumentsContract.createDocument(context.contentResolver, parent,
                DocumentsContract.Document.MIME_TYPE_DIR, name)
                ?: error("Creazione non verificabile")
            check(created.scheme == "content" && created.authority == tree.authority &&
                DocumentsContract.isDocumentUri(context, created)) { "Cartella non verificabile" }
            val after = resolver.inspect(tree, path)
            check(root() == expectedRoot && after["exists"] == true &&
                after["isDirectory"] == true && after["documentUri"] == created.toString() &&
                after["parentUri"] == parent.toString()) { "Cartella non verificabile" }
            mapOf("rootUri" to expectedRoot, "path" to path, "uri" to created.toString())
        }
    }
}
