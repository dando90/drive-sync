package it.drivesync.drivesync

import android.content.Context
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.provider.DocumentsContract

/** Fail-closed gate for unconnected, debug-only external storage experiments. */
object SafExperimentalAccess {
    fun requireAllowed(context: Context, tree: Uri) {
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
        if (grant == null || !grant.isReadPermission || !grant.isWritePermission) {
            throw SecurityException("Permesso non disponibile")
        }
    }
}
