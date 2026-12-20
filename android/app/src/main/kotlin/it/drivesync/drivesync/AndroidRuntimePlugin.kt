package it.drivesync.drivesync

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Application-context channels usable by foreground and headless engines. */
class AndroidRuntimePlugin : FlutterPlugin {
    private var guardChannel: MethodChannel? = null
    private var networkChannel: EventChannel? = null
    private var networkMonitor: NetworkMonitor? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context = binding.applicationContext
        guardChannel = MethodChannel(binding.binaryMessenger, "it.drivesync/run_guard").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquire" -> try {
                        result.success(ProcessFileLock.tryAcquire(File(context.filesDir, "drivesync_run.lock")))
                    } catch (_: Exception) {
                        result.error("lock_unavailable", "Impossibile coordinare la sincronizzazione", null)
                    }
                    "release" -> {
                        val token = call.argument<String>("token")
                        try {
                            result.success(token != null && ProcessFileLock.release(token))
                        } catch (_: Exception) {
                            result.error("lock_release_failed", "Impossibile rilasciare il blocco", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        networkMonitor = NetworkMonitor(context)
        networkChannel = EventChannel(binding.binaryMessenger, "it.drivesync/network").also {
            it.setStreamHandler(networkMonitor)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        guardChannel?.setMethodCallHandler(null)
        networkChannel?.setStreamHandler(null)
        networkMonitor?.close()
        guardChannel = null
        networkChannel = null
        networkMonitor = null
        // A detached engine must not release an outstanding file lock. The
        // process or the current lease owner is responsible for doing so.
    }
}
