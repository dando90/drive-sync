package it.drivesync.drivesync

import android.content.pm.ApplicationInfo
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/** Experimental SAF bridge for an explicitly created debug background engine. */
class HeadlessSafJournalPlugin : FlutterPlugin {
    private var executor: ExecutorService? = null
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context = binding.applicationContext
        if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) return
        val worker = Executors.newSingleThreadExecutor()
        executor = worker
        val read = SafReadChannelHandler(context.contentResolver, worker)
        val journal = SafJournalChannelHandler(context, worker)
        channel = MethodChannel(binding.binaryMessenger, "it.drivesync/folders").also {
            it.setMethodCallHandler { call, result ->
                if (!read.handle(call, result) && !journal.handle(call, result)) result.notImplemented()
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        // A dispatched native write must settle; its journal may need recovery.
        executor?.shutdown()
        executor = null
    }
}
