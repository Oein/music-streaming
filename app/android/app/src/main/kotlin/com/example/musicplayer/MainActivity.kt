package com.example.musicplayer

import android.content.Intent
import androidx.core.content.FileProvider
// audio_service (used by just_audio_background) requires the host Activity to
// extend AudioServiceActivity so it exposes the correct FlutterEngine to the
// background playback service. Using the default FlutterActivity makes
// JustAudioBackground.init() fail and all playback breaks.
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "musicplayer/updater")
            .setMethodCallHandler { call, result ->
                if (call.method != "install") return@setMethodCallHandler result.notImplemented()
                try {
                    openInstaller(File(call.argument<String>("path")!!))
                    result.success(null)
                } catch (e: Exception) {
                    result.error("install_failed", e.message, null)
                }
            }
    }

    // The system installer asks for the "install unknown apps" permission
    // itself when it is missing.
    private fun openInstaller(apk: File) {
        val uri = FileProvider.getUriForFile(this, "$packageName.updates", apk)
        startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }
}

// Its own class so the manifest entry can't clash with a plugin's FileProvider.
class UpdateFileProvider : FileProvider()
