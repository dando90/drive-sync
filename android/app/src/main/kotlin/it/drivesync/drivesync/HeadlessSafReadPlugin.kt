package it.drivesync.drivesync

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/** Read-only SAF access for an explicitly registered headless engine. */
class HeadlessSafReadPlugin : FlutterPlugin {
    private var executor: ExecutorService? = null
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val worker = Executors.newSingleThreadExecutor()
        executor = worker
        val handler = SafReadChannelHandler(binding.applicationContext.contentResolver, worker)
        channel = MethodChannel(binding.binaryMessenger, "it.drivesync/background_folders").also {
            it.setMethodCallHandler { call, result ->
                if (!handler.handle(call, result)) result.notImplemented()
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        executor?.shutdownNow()
        executor = null
    }
}
