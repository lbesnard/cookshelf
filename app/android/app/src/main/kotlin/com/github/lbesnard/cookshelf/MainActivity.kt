package com.github.lbesnard.cookshelf

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var track: AudioTrack? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cookshelf/metronome")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "play" -> {
                        val pcm = call.argument<ByteArray>("pcm")!!
                        val rate = call.argument<Int>("rate")!!
                        val volume = call.argument<Double>("volume")!!
                        play(pcm, rate, volume.toFloat())
                        result.success(null)
                    }
                    "volume" -> {
                        track?.setVolume(call.argument<Double>("volume")!!.toFloat())
                        result.success(null)
                    }
                    "stop" -> {
                        stopTrack()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // One bar of 16-bit mono sound, looped by the audio hardware's own
    // buffer: no gap where it wraps, however short the bar. No audio focus is
    // requested, so a video carries on playing underneath.
    private fun play(pcm: ByteArray, rate: Int, volume: Float) {
        stopTrack()
        val t = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(rate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build()
            )
            .setTransferMode(AudioTrack.MODE_STATIC)
            .setBufferSizeInBytes(pcm.size)
            .build()
        t.write(pcm, 0, pcm.size)
        t.setLoopPoints(0, pcm.size / 2, -1)
        t.setVolume(volume)
        t.play()
        track = t
    }

    private fun stopTrack() {
        track?.let {
            try { it.stop() } catch (_: IllegalStateException) {}
            it.release()
        }
        track = null
    }

    override fun onDestroy() {
        stopTrack()
        super.onDestroy()
    }
}
