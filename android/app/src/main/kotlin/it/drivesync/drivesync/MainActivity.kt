package it.drivesync.drivesync

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.view.WindowManager
import java.util.concurrent.Executors
import java.io.File
import java.util.UUID
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    private val channelName = "it.drivesync/folders"
    private val selectFolder = 1001
    private var pending: MethodChannel.Result? = null
    private val scannerExecutor = Executors.newSingleThreadExecutor()
    private var networkMonitor: NetworkMonitor? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(SilentGoogleAuthorizationPlugin())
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
                    "acquire" -> {
                        try {
                            result.success(ProcessFileLock.tryAcquire(File(filesDir, "drivesync_run.lock")))
                        } catch (e: Exception) {
                            result.error("lock_unavailable", "Impossibile coordinare la sincronizzazione", null)
                        }
                    }
                    "release" -> {
                        val token = call.argument<String>("token")
                        try {
                            result.success(token != null && ProcessFileLock.release(token))
                        } catch (e: Exception) {
                            result.error("lock_release_failed", "Impossibile rilasciare il blocco", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        networkMonitor = NetworkMonitor(this).also {
            EventChannel(flutterEngine.dartExecutor.binaryMessenger, "it.drivesync/network").setStreamHandler(it)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "privateJournalDownloadDirectory") {
                    if (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0) {
                        result.success(File(filesDir, "download-staging").absolutePath)
                    } else {
                        result.notImplemented()
                    }
                } else if (call.method == "privateDownloadDirectory") {
                    if (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0) {
                        result.success(File(cacheDir, "download-probe").absolutePath)
                    } else {
                        result.notImplemented()
                    }
                } else if (call.method == "experimentalJournalDirectoryCreate") {
                    val token = call.argument<String>("token")
                    val pairId = call.argument<String>("pairId")
                    val path = call.argument<String>("path")
                    val operationId = call.argument<String>("operationId")
                    if (token.isNullOrEmpty() || pairId.isNullOrEmpty() || path.isNullOrEmpty() || operationId.isNullOrEmpty()) {
                        result.error("invalid_argument", "Operazione non valida", null)
                    } else scannerExecutor.execute {
                        try {
                            val created = SafJournalDirectoryCreate(this).create(token, pairId, path, operationId)
                            runOnUiThread { result.success(created) }
                        } catch (_: Exception) {
                            runOnUiThread { result.error("directory_creation_uncertain", "Creazione non verificata", null) }
                        }
                    }
                } else if (call.method == "experimentalJournalCreate") {
                    val token = call.argument<String>("token")
                    val pairId = call.argument<String>("pairId")
                    val path = call.argument<String>("path")
                    val operationId = call.argument<String>("operationId")
                    val expectedSize = when (val value = call.argument<Any>("expectedSize")) {
                        is Int -> value.toLong()
                        is Long -> value
                        else -> null
                    }
                    if (token.isNullOrEmpty() || pairId.isNullOrEmpty() || path.isNullOrEmpty() ||
                        operationId.isNullOrEmpty() || expectedSize == null || expectedSize < 0) {
                        result.error("invalid_argument", "Operazione non valida", null)
                    } else scannerExecutor.execute {
                        try {
                            val created = SafJournalCreate(this).create(token, pairId, path, operationId, expectedSize)
                            runOnUiThread { result.success(created) }
                        } catch (_: Exception) {
                            // Never expose raw provider errors or retry an uncertain creation.
                            runOnUiThread { result.error("creation_uncertain", "Creazione non verificata", null) }
                        }
                    }
                } else if (call.method == "experimentalJournalAppend") {
                    val token = call.argument<String>("token")
                    val pairId = call.argument<String>("pairId")
                    val path = call.argument<String>("path")
                    val operationId = call.argument<String>("operationId")
                    val offset = when (val value = call.argument<Any>("offset")) {
                        is Int -> value.toLong()
                        is Long -> value
                        else -> null
                    }
                    val expectedSize = when (val value = call.argument<Any>("expectedSize")) {
                        is Int -> value.toLong()
                        is Long -> value
                        else -> null
                    }
                    if (token.isNullOrEmpty() || pairId.isNullOrEmpty() || path.isNullOrEmpty() ||
                        operationId.isNullOrEmpty() || offset == null || expectedSize == null ||
                        offset < 0 || expectedSize < offset) {
                        result.error("invalid_argument", "Operazione non valida", null)
                    } else scannerExecutor.execute {
                        try {
                            val next = SafJournalAppend(this).append(token, pairId, path, operationId, offset, expectedSize)
                            runOnUiThread { result.success(next) }
                        } catch (_: Exception) {
                            runOnUiThread { result.error("append_unavailable", "Scrittura non verificata", null) }
                        }
                    }
                } else if (call.method == "probeDisposableAppend") {
                    val rawUri = call.argument<String>("treeUri")
                    if (rawUri.isNullOrEmpty()) {
                        result.error("invalid_tree", "Cartella non valida", null)
                    } else scannerExecutor.execute {
                        val name = "drivesync-prova-${UUID.randomUUID().toString().replace("-", "")}.bin"
                        var token: String? = null
                        var passed = false
                        var issue = "unknown"
                        try {
                            token = ProcessFileLock.tryAcquire(File(filesDir, "drivesync_run.lock"))
                            if (token == null) {
                                issue = "busy"
                            } else {
                                SafAppendWriteProbe(this).run(Uri.parse(rawUri), name, token)
                                passed = true
                            }
                        } catch (_: ProbeFolderNotEmpty) {
                            issue = "folder_not_empty"
                        } catch (_: SecurityException) {
                            issue = "access"
                        } catch (_: Exception) {
                            // An uncertain file is deliberately left in place.
                        } finally {
                            if (token != null) {
                                try {
                                    if (!ProcessFileLock.release(token)) { passed = false; issue = "lock" }
                                } catch (_: Exception) { passed = false; issue = "lock" }
                            }
                        }
                        runOnUiThread { result.success(mapOf("name" to name, "passed" to passed,
                            "issue" to if (passed) null else issue)) }
                    }
                } else if (call.method == "probeExperimentalAppendAccess") {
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
