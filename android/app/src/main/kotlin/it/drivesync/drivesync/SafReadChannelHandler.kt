package it.drivesync.drivesync

import android.content.ContentResolver
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService

/** Shared read-only SAF bridge. It requires persisted permissions and no Activity. */
class SafReadChannelHandler(
    private val resolver: ContentResolver,
    private val executor: ExecutorService,
) {
    private val main = Handler(Looper.getMainLooper())

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        val scanning = call.method in setOf("scanTree", "scanRootFile", "scanRelativeFile", "inspectRelativeFile")
        if (scanning) {
            val rawUri = call.argument<String>("treeUri")
            val name = call.argument<String>("name")
            if (rawUri.isNullOrEmpty() || (call.method != "scanTree" && name.isNullOrEmpty()) ||
                (call.method == "scanRootFile" && name?.contains('/') == true)) {
                result.error("invalid_tree", "Cartella non valida", null)
            } else executor.execute {
                try {
                    val files = SafScanner(resolver).scan(Uri.parse(rawUri),
                        if (call.method == "scanTree") null else name,
                        call.method == "inspectRelativeFile")
                    main.post { result.success(files) }
                } catch (_: SecurityException) {
                    main.post { result.error("local_access_lost", "Accesso locale non disponibile", null) }
                } catch (_: Exception) {
                    main.post { result.error("scan_failed", "Scansione locale non disponibile", null) }
                }
            }
            return true
        }
        if (call.method == "readChunk") {
            val rawUri = call.argument<String>("uri")
            val offset = call.argument<Number>("offset")?.toLong()
            val count = call.argument<Number>("count")?.toInt()
            val size = call.argument<Number>("size")?.toLong()
            val modified = call.argument<Number>("modifiedMillis")?.toLong()
            if (rawUri == null || offset == null || count == null || size == null || modified == null) {
                result.error("invalid_read", "Parametri lettura non validi", null)
            } else executor.execute {
                try {
                    val bytes = SafReader(resolver).read(Uri.parse(rawUri), offset, count, size, modified)
                    main.post { result.success(bytes) }
                } catch (_: SecurityException) {
                    main.post { result.error("local_access_lost", "Accesso locale non disponibile", null) }
                } catch (_: Exception) {
                    main.post { result.error("read_failed", "Lettura locale non disponibile", null) }
                }
            }
            return true
        }
        return false
    }
}
