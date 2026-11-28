package com.rahbdev.goaladmin

import android.app.NotificationChannel
import android.app.NotificationManager
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    /**
     * Back on the home screen closes the app with finish(), which destroys the Flutter engine and with it a running
     * «كابتن أيوب» call (the Dart side holds the socket). During a call the app only goes to the background instead,
     * like a phone app (VOICE-CALLS-HOWTO pitfall 7).
     */
    override fun finish() {
        if (CallAudio.isActive) {
            moveTaskToBack(true)
            return
        }
        super.finish()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Captain Ayoub's rings (FCM `android.notification.channel_id: voice_calls`): loud, with the ringtone.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel("voice_calls", "مكالمات كابتن أيوب", NotificationManager.IMPORTANCE_HIGH)
            channel.description = "كابتن أيوب يتصل بيك"
            channel.setSound(
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE).build(),
            )
            getSystemService(NotificationManager::class.java)?.createNotificationChannel(channel)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // «كابتن أيوب على الخط»: live call audio + its foreground service. See CallAudio.kt.
        CallAudio.register(flutterEngine.dartExecutor.binaryMessenger, applicationContext)
    }
}
