package it.drivesync.drivesync

import io.flutter.embedding.engine.FlutterEngine

/** Registers only application-context bridges on an explicitly created engine. */
object BackgroundEnginePlugins {
    fun register(engine: FlutterEngine) {
        engine.plugins.add(AndroidRuntimePlugin())
        engine.plugins.add(HeadlessSafReadPlugin())
        engine.plugins.add(HeadlessSafJournalPlugin())
        engine.plugins.add(SilentGoogleAuthorizationPlugin())
    }
}
