package com.careconnect.patient_app

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.speech.RecognizerIntent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Voice search hands over to the phone's speech prompt, which records the audio itself, so the app needs no
 * microphone permission and only ever receives the words.
 */
class MainActivity : FlutterActivity() {
    private var pendingVoice: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "healthhub/voice").setMethodCallHandler { call, result ->
            when {
                call.method != "listen" -> result.notImplemented()
                pendingVoice != null -> result.success(null) // already listening
                else -> {
                    pendingVoice = result
                    val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                        .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                        .putExtra(RecognizerIntent.EXTRA_PROMPT, "Say a doctor or speciality")
                    try {
                        startActivityForResult(intent, VOICE_REQUEST)
                    } catch (e: ActivityNotFoundException) {
                        pendingVoice = null
                        result.error("unavailable", "No speech recogniser on this phone", null)
                    }
                }
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != VOICE_REQUEST) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val words = if (resultCode == Activity.RESULT_OK) data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull() else null
        pendingVoice?.success(words)
        pendingVoice = null
    }

    private companion object {
        const val VOICE_REQUEST = 4201
    }
}
