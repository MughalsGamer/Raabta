package com.example.raabta

import android.content.Context
import android.content.Intent
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pickResult: MethodChannel.Result? = null
    private val pickRequest = 4711

    // Re-use one engine for the whole process (see RaabtaNative): closing the
    // screen keeps Dart running, reopening is instant and keeps your place.
    override fun provideFlutterEngine(context: Context): FlutterEngine = RaabtaNative.engine(context)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "raabta/native-ui")
            .setMethodCallHandler { call, result ->
                if (call.method == "pickTone") {
                    val type = call.argument<String>("type") ?: "message"
                    val i = Intent(RingtoneManager.ACTION_RINGTONE_PICKER)
                    i.putExtra(
                        RingtoneManager.EXTRA_RINGTONE_TYPE,
                        if (type == "call") RingtoneManager.TYPE_RINGTONE else RingtoneManager.TYPE_NOTIFICATION
                    )
                    i.putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_DEFAULT, true)
                    i.putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, true)
                    i.putExtra(RingtoneManager.EXTRA_RINGTONE_EXISTING_URI, RaabtaNative.toneUri(this, type))
                    i.putExtra(RingtoneManager.EXTRA_RINGTONE_TITLE, if (type == "call") "Call ringtone" else "Message tone")
                    pickResult?.success(null)
                    pickResult = result
                    try {
                        @Suppress("DEPRECATION")
                        startActivityForResult(i, pickRequest)
                    } catch (e: Exception) {
                        pickResult = null
                        result.error("picker", e.message, null)
                    }
                } else {
                    result.notImplemented()
                }
            }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(i: Intent?) {
        if (i == null) return
        val action = i.getStringExtra("raabta_action") ?: return
        if (action == "show_call" || action == "answer_call") {
            if (Build.VERSION.SDK_INT >= 27) {
                setShowWhenLocked(true)
                setTurnScreenOn(true)
            }
        }
        if (action == "answer_call") RaabtaNative.cancelCall(this)
        val data = mapOf(
            "action" to action,
            "chatId" to i.getStringExtra("chat_id"),
            "callId" to i.getStringExtra("call_id")
        )
        i.removeExtra("raabta_action")
        RaabtaNative.deliverLaunch(data)
    }

    override fun onResume() {
        super.onResume()
        RaabtaNative.uiVisible = true
    }

    override fun onPause() {
        RaabtaNative.uiVisible = false
        super.onPause()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != pickRequest) return
        val r = pickResult ?: return
        pickResult = null
        if (resultCode != RESULT_OK) {
            r.success(null)
            return
        }
        val uri: Uri? = if (Build.VERSION.SDK_INT >= 33) {
            data?.getParcelableExtra(RingtoneManager.EXTRA_RINGTONE_PICKED_URI, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            data?.getParcelableExtra(RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
        }
        // uri == null means the user picked "Silent".
        r.success(mapOf("uri" to (uri?.toString() ?: "silent")))
    }
}
