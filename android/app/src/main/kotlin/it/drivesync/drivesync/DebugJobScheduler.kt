package it.drivesync.drivesync

import android.app.job.JobInfo
import android.app.job.JobScheduler
import android.content.ComponentName
import android.content.Context
import android.content.pm.ApplicationInfo
import android.os.PersistableBundle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** An explicit one-shot diagnostic, available only to debuggable builds. */
object DebugJobScheduler {
    private const val JOB_ID = 28473109

    fun register(context: Context, messenger: BinaryMessenger) {
        if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) return
        val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
        MethodChannel(messenger, "it.drivesync/debug_job").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "schedule" -> {
                        val args = call.arguments
                        val pairId = when (args) {
                            is String -> args
                            is Map<*, *> -> args["pairId"] as? String
                            else -> null
                        }
                        val includeDownloads = (args as? Map<*, *>)?.get("experimentalDownload") == true
                        val includeEmptyDirectories = (args as? Map<*, *>)?.get("experimentalEmptyDirectories") == true
                        if (pairId.isNullOrEmpty() || pairId.length > 128) {
                            result.error("invalid_pair", "Coppia non valida", null)
                        } else if (scheduler.allPendingJobs.any { it.id == JOB_ID }) {
                            // Scheduling the same ID would stop an existing job.
                            result.success(false)
                        } else {
                            val extras = PersistableBundle().apply {
                                putString("pairId", pairId)
                                putBoolean("experimentalDownload", includeDownloads)
                                putBoolean("experimentalEmptyDirectories", includeEmptyDirectories)
                            }
                            val job = JobInfo.Builder(JOB_ID, ComponentName(context, DriveSyncJobService::class.java))
                                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                                .setExtras(extras)
                                .build()
                            result.success(scheduler.schedule(job) == JobScheduler.RESULT_SUCCESS)
                        }
                    }
                    "cancel" -> {
                        scheduler.cancel(JOB_ID)
                        result.success(null)
                    }
                    "pending" -> {
                        val pairId = call.arguments as? String
                        if (pairId.isNullOrEmpty() || pairId.length > 128) {
                            result.error("invalid_pair", "Coppia non valida", null)
                        } else {
                            result.success(scheduler.allPendingJobs.any {
                                it.id == JOB_ID && it.extras.getString("pairId") == pairId
                            })
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("scheduler_unavailable", "Pianificazione di prova non disponibile", null)
            }
        }
    }
}
