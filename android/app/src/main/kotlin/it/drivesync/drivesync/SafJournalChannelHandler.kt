package it.drivesync.drivesync

import android.content.Context
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ExecutorService

/** Shared journaled SAF operations. Writes remain experimental and debug-only. */
class SafJournalChannelHandler(private val context: Context, private val executor: ExecutorService) {
    private val main = Handler(Looper.getMainLooper())
    private fun number(call: MethodCall, key: String): Long? = when (val value = call.argument<Any>(key)) {
        is Int -> value.toLong()
        is Long -> value
        else -> null
    }

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "privateJournalDownloadDirectory" -> {
                if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
                    result.success(File(context.filesDir, "download-staging").absolutePath)
                } else result.notImplemented()
            }
            "experimentalJournalDirectoryCreate", "experimentalJournalCreate", "experimentalJournalAppend" -> {
                val token = call.argument<String>("token")
                val pairId = call.argument<String>("pairId")
                val path = call.argument<String>("path")
                val operationId = call.argument<String>("operationId")
                val size = number(call, "expectedSize")
                val offset = number(call, "offset")
                if (token.isNullOrEmpty() || pairId.isNullOrEmpty() || path.isNullOrEmpty() || operationId.isNullOrEmpty() ||
                    (call.method != "experimentalJournalDirectoryCreate" && (size == null || size < 0)) ||
                    (call.method == "experimentalJournalAppend" && (offset == null || offset < 0 || size == null || offset > size))) {
                    result.error("invalid_argument", "Operazione non valida", null)
                } else executor.execute {
                    try {
                        val value: Any = when (call.method) {
                            "experimentalJournalDirectoryCreate" -> SafJournalDirectoryCreate(context).create(token, pairId, path, operationId)
                            "experimentalJournalCreate" -> SafJournalCreate(context).create(token, pairId, path, operationId, size!!)
                            else -> SafJournalAppend(context).append(token, pairId, path, operationId, offset!!, size!!)
                        }
                        main.post { result.success(value) }
                    } catch (_: Exception) {
                        val code = when (call.method) {
                            "experimentalJournalDirectoryCreate" -> "directory_creation_uncertain"
                            "experimentalJournalCreate" -> "creation_uncertain"
                            else -> "append_unavailable"
                        }
                        main.post { result.error(code, "Operazione non verificata", null) }
                    }
                }
            }
            "inspectDownloadTarget" -> {
                val tree = call.argument<String>("treeUri")
                val path = call.argument<String>("path")
                if (tree.isNullOrEmpty() || path.isNullOrEmpty()) {
                    result.error("invalid_tree", "Cartella non valida", null)
                } else executor.execute {
                    try {
                        val target = SafTargetResolver(context.contentResolver).inspect(Uri.parse(tree), path)
                        main.post { result.success(target) }
                    } catch (_: SecurityException) {
                        main.post { result.error("local_access_lost", "Accesso locale non disponibile", null) }
                    } catch (_: Exception) {
                        main.post { result.error("target_unavailable", "Destinazione non disponibile", null) }
                    }
                }
            }
            else -> return false
        }
        return true
    }
}
