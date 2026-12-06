package it.drivesync.drivesync

import android.content.Context
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.provider.DocumentsContract

/**
 * Debug-only creation probe for the system external-storage provider.
 * This is not a general SAF no-replace guarantee and is not wired to the UI.
 * If creation succeeds but verification fails, the document is left untouched:
 * the caller must retain its durable "creating" state and never blindly retry.
 */
class SafExperimentalCreate(private val context: Context) {
    fun create(tree: Uri, path: String): Map<String, Any> {
        check(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            "Funzione disponibile solo per prove"
        }
        require(tree.scheme == "content" && tree.authority == "com.android.externalstorage.documents" &&
            DocumentsContract.isTreeUri(tree)) { "Provider non supportato" }
        val provider = context.packageManager.resolveContentProvider(tree.authority!!, 0)
            ?: throw IllegalStateException("Provider non disponibile")
        check(provider.applicationInfo.flags and
            (ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0) {
            "Provider non verificato"
        }
        val grant = context.contentResolver.persistedUriPermissions.firstOrNull { it.uri == tree }
        check(grant != null && grant.isReadPermission && grant.isWritePermission) { "Permesso non disponibile" }

        val target = SafTargetResolver(context.contentResolver).inspect(tree, path)
        check(target["exists"] == false) { "Elemento già presente" }
        val parent = Uri.parse(target["parentUri"] as String)
        val name = target["name"] as String
        val created = DocumentsContract.createDocument(context.contentResolver, parent,
            "application/octet-stream", name)
            ?: throw IllegalStateException("Risposta creazione non disponibile")
        check(created.scheme == "content" && created.authority == tree.authority &&
            DocumentsContract.isDocumentUri(context, created)) { "Documento creato non verificabile" }
        // Re-scan through the original tree grant and require the precise URI,
        // exact name and empty content. Renamed or ambiguous results stay on
        // disk for manual investigation; they are never deleted automatically.
        val entries = SafScanner(context.contentResolver).scan(tree, path)
        check(entries.size == 1 && entries.single()["uri"] == created.toString() &&
            entries.single()["size"] == 0L) { "Documento creato non verificabile" }
        return entries.single()
    }
}
