package it.drivesync.drivesync

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.view.WindowManager
import java.util.concurrent.Executors
import java.util.UUID
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    companion object {
        // Foreground-only prototype: all app components currently run in this
        // process. Process death releases the lock, without a stale DB lease.
        private var uploadOwner: String? = null
        @Synchronized private fun acquireUpload(): String? {
            if (uploadOwner != null) return null
            return UUID.randomUUID().toString().also { uploadOwner = it }
        }
        @Synchronized private fun releaseUpload(token: String): Boolean {
            if (uploadOwner != token) return false
            uploadOwner = null
            return true
        }
    }
    private val channelName = "it.drivesync/folders"
    private val selectFolder = 1001
    private var pending: MethodChannel.Result? = null
    private val scannerExecutor = Executors.newSingleThreadExecutor()
    private var networkMonitor: NetworkMonitor? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "it.drivesync/display")
            .setMethodCallHandler { call, result ->
                if (call.method != "setAwake") {
                    result.notImplemented()
                } else {
                    val enabled = call.argument<Boolean>("enabled")
                    if (enabled == null) result.error("invalid_argument", "Impostazione display non valida", null)
                    else {
                        if (enabled) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(null)
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "it.drivesync/run_guard")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquire" -> result.success(acquireUpload())
                    "release" -> {
                        val token = call.argument<String>("token")
                        result.success(token != null && releaseUpload(token))
                    }
                    else -> result.notImplemented()
                }
            }
        networkMonitor = NetworkMonitor(this).also {
            EventChannel(flutterEngine.dartExecutor.binaryMessenger, "it.drivesync/network").setStreamHandler(it)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "probeExperimentalAppendAccess") {
                    val rawUri = call.argument<String>("treeUri")
                    val relativePath = call.argument<String>("path")
                    if (rawUri.isNullOrEmpty() || relativePath.isNullOrEmpty()) {
                        result.error("invalid_tree", "Cartella non valida", null)
                    } else scannerExecutor.execute {
                        try {
                            val canAppend = SafAppendAccessProbe(this).probe(Uri.parse(rawUri), relativePath)
                            runOnUiThread { result.success(canAppend) }
                        } catch (e: SecurityException) {
                            runOnUiThread { result.error("local_access_lost", "Accesso locale non disponibile", null) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("probe_failed", "Verifica non disponibile", null) }
                        }
                    }
                } else if (call.method == "createExperimentalDownloadFile") {
                    val rawUri = call.argument<String>("treeUri")
                    val relativePath = call.argument<String>("path")
                    if (rawUri.isNullOrEmpty() || relativePath.isNullOrEmpty()) {
                        result.error("invalid_tree", "Cartella non valida", null)
                    } else scannerExecutor.execute {
                        try {
                            val created = SafExperimentalCreate(this).create(Uri.parse(rawUri), relativePath)
                            runOnUiThread { result.success(created) }
                        } catch (e: SecurityException) {
                            runOnUiThread { result.error("local_access_lost", "Accesso locale non disponibile", null) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("local_creation_uncertain", "Creazione locale non verificata", null) }
                        }
                    }
                } else if (call.method == "inspectDownloadTarget") {
                    val rawUri = call.argument<String>("treeUri")
                    val relativePath = call.argument<String>("path")
                    if (rawUri.isNullOrEmpty() || relativePath.isNullOrEmpty()) {
                        result.error("invalid_tree", "Cartella non valida", null)
                    } else scannerExecutor.execute {
                        try {
                            val target = SafTargetResolver(contentResolver).inspect(Uri.parse(rawUri), relativePath)
                            runOnUiThread { result.success(target) }
                        } catch (e: SecurityException) {
                            runOnUiThread { result.error("local_access_lost", "Accesso locale non disponibile", null) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("target_unavailable", "Destinazione non disponibile", null) }
                        }
                    }
                } else if (call.method == "scanTree" || call.method == "scanRootFile" || call.method == "scanRelativeFile" || call.method == "inspectRelativeFile") {
                    val rawUri = call.argument<String>("treeUri")
                    val name = call.argument<String>("name")
                    if (rawUri.isNullOrEmpty() || (call.method != "scanTree" && name.isNullOrEmpty()) || (call.method == "scanRootFile" && name?.contains('/') == true)) {
                        result.error("invalid_tree", "Cartella non valida", null)
                    } else {
                        scannerExecutor.execute {
                            try {
                                val files = SafScanner(contentResolver).scan(Uri.parse(rawUri), if (call.method == "scanTree") null else name, call.method == "inspectRelativeFile")
                                runOnUiThread { result.success(files) }
                            } catch (e: SecurityException) {
                                runOnUiThread { result.error("local_access_lost", "Accesso locale non disponibile", null) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("scan_failed", e.message, null) }
                            }
                        }
                    }
                } else if (call.method == "readChunk") {
                    val rawUri = call.argument<String>("uri")
                    val offset = call.argument<Number>("offset")?.toLong()
                    val count = call.argument<Number>("count")?.toInt()
                    val size = call.argument<Number>("size")?.toLong()
                    val modified = call.argument<Number>("modifiedMillis")?.toLong()
                    if (rawUri == null || offset == null || count == null || size == null || modified == null) {
                        result.error("invalid_read", "Parametri lettura non validi", null)
                    } else {
                        scannerExecutor.execute {
                            try {
                                val bytes = SafReader(contentResolver).read(Uri.parse(rawUri), offset, count, size, modified)
                                runOnUiThread { result.success(bytes) }
                            } catch (e: SecurityException) {
                                runOnUiThread { result.error("local_access_lost", "Accesso locale non disponibile", null) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("read_failed", e.message, null) }
                            }
                        }
                    }
                } else if (call.method != "pickFolder") {
                    result.notImplemented()
                } else if (pending != null) {
                    result.error("busy", "Selezione già in corso", null)
                } else {
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    try {
                        pending = result
                        startActivityForResult(intent, selectFolder)
                    } catch (e: Exception) {
                        pending = null
                        result.error("picker_unavailable", e.message, null)
                    }
                }
            }
    }

    override fun onDestroy() {
        networkMonitor?.close()
        scannerExecutor.shutdownNow()
        super.onDestroy()
    }

    @Deprecated("Android activity result API")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != selectFolder) return
        val callback = pending ?: return
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            callback.success(null)
            return
        }
        val flags = data.flags and
            (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        if (flags != (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)) {
            callback.error("permission_denied", "Servono accesso in lettura e scrittura", null)
            return
        }
        try {
            contentResolver.takePersistableUriPermission(uri, flags)
            callback.success(uri.toString())
        } catch (e: SecurityException) {
            callback.error("permission_denied", e.message, null)
        }
    }
}
