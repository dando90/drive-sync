package it.drivesync.drivesync

import android.accounts.Account
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.ClearTokenRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.Scope
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** No activity, account picker, consent UI, token persistence, or logging. */
class SilentGoogleAuthorizationPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var binding: FlutterPlugin.FlutterPluginBinding
    private var channel: MethodChannel? = null
    @Volatile private var attached = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        this.binding = binding
        attached = true
        channel = MethodChannel(binding.binaryMessenger, "it.drivesync/silent_google").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attached = false
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "clear") {
            val token = try { call.argument<String>("token") } catch (_: Exception) { null }
            if (token.isNullOrEmpty()) { result.success(null); return }
            try {
                val request = ClearTokenRequest.builder().setToken(token).build()
                Identity.getAuthorizationClient(binding.applicationContext).clearToken(request)
                    .addOnCompleteListener { if (attached) result.success(null) }
            } catch (_: Exception) {
                if (attached) result.success(null)
            }
            return
        }
        if (call.method != "acquire") {
            result.notImplemented()
            return
        }
        val email = try { call.argument<String>("email") } catch (_: Exception) { null }
        if (email.isNullOrBlank() || email.length > 320 || email != email.trim() ||
            email.any { it <= ' ' || it == '\u007f' } || !email.contains('@')) {
            result.success(null)
            return
        }
        try {
            val requested = listOf("openid", "https://www.googleapis.com/auth/drive")
            val request = AuthorizationRequest.builder()
                .setAccount(Account(email, "com.google"))
                .setRequestedScopes(requested.map(::Scope))
                .build()
            Identity.getAuthorizationClient(binding.applicationContext).authorize(request)
                .addOnSuccessListener { authorization ->
                    if (attached) {
                        val token = authorization.accessToken
                        val granted = authorization.grantedScopes ?: emptyList()
                        if (authorization.hasResolution() || token.isNullOrEmpty() ||
                            !granted.containsAll(requested)) result.success(null)
                        else result.success(token)
                    }
                }
                .addOnFailureListener { if (attached) result.success(null) }
        } catch (_: Exception) {
            if (attached) result.success(null)
        }
    }
}
