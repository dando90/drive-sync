package it.drivesync.drivesync

import android.app.job.JobParameters
import android.app.job.JobService
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/** Host for one headless Flutter engine per scheduled job. No job is scheduled here. */
class DriveSyncJobService : JobService() {
    private val main = Handler(Looper.getMainLooper())
    private val sessions = mutableMapOf<Int, Session>()

    private inner class Session(val params: JobParameters, val pairId: String, val experimentalDownload: Boolean, val experimentalEmptyDirectories: Boolean) {
        var engine: FlutterEngine? = null
        var channel: MethodChannel? = null
        var running = false
        var stopped = false
        var finished = false
        val timeout = Runnable { if (!running && !finished) finish(this, retry = true) }
    }

    override fun onStartJob(params: JobParameters): Boolean {
        val pairId = params.extras.getString("pairId") ?: return false
        if (pairId.isEmpty() || pairId.length > 128) return false
        if (sessions.containsKey(params.jobId)) {
            // A stopped write can still be settling. Ask Android to retry
            // without releasing the original engine's cross-process lease.
            main.post { jobFinished(params, true) }
            return true
        }
        val session = Session(params, pairId, params.extras.getBoolean("experimentalDownload", false), params.extras.getBoolean("experimentalEmptyDirectories", false))
        sessions[params.jobId] = session
        main.postDelayed(session.timeout, 30_000)
        try {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(applicationContext)
            loader.ensureInitializationCompleteAsync(applicationContext, null, main) {
                if (session.finished || session.stopped) return@ensureInitializationCompleteAsync
                try {
                    val engine = FlutterEngine(applicationContext)
                    session.engine = engine
                    BackgroundEnginePlugins.register(engine)
                    val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "it.drivesync/background_worker")
                    session.channel = channel
                    channel.setMethodCallHandler { call, result ->
                        if (call.method != "ready" || session.finished || session.running) {
                            result.notImplemented()
                        } else {
                            result.success(null)
                            main.removeCallbacks(session.timeout)
                            session.running = true
                            channel.invokeMethod("run", mapOf("pairId" to session.pairId, "experimentalDownload" to session.experimentalDownload, "experimentalEmptyDirectories" to session.experimentalEmptyDirectories), object : MethodChannel.Result {
                                override fun success(value: Any?) {
                                    val retry = value !in setOf("completed", "incomplete", "pairMissing", "authorizationRequired", "configurationChanged")
                                    finish(session, retry)
                                }
                                override fun error(code: String, message: String?, details: Any?) = finish(session, true)
                                override fun notImplemented() = finish(session, true)
                            })
                        }
                    }
                    engine.dartExecutor.executeDartEntrypoint(
                        DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "drivesyncWorkerMain")
                    )
                } catch (_: Exception) {
                    finish(session, retry = true)
                }
            }
        } catch (_: Exception) {
            main.post { finish(session, retry = true) }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        val session = sessions[params.jobId] ?: return true
        session.stopped = true
        if (session.running) {
            session.channel?.invokeMethod("stop", null)
        } else {
            finish(session, retry = false)
        }
        return true
    }

    private fun finish(session: Session, retry: Boolean) {
        if (session.finished) return
        session.finished = true
        main.removeCallbacks(session.timeout)
        sessions.remove(session.params.jobId, session)
        session.channel?.setMethodCallHandler(null)
        session.engine?.destroy()
        if (!session.stopped) jobFinished(session.params, retry)
    }

    override fun onDestroy() {
        for (session in sessions.values.toList()) {
            session.stopped = true
            if (session.running) session.channel?.invokeMethod("stop", null)
            else finish(session, retry = false)
        }
        super.onDestroy()
    }
}
