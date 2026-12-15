package com.ridwansharif.arc_native

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.PowerManager
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import io.flutter.plugin.common.MethodChannel

/**
 * ArcReader's native helpers. A plugin (not code in MainActivity) so Flutter
 * attaches it to the engine however the process started: the app icon, the
 * home-screen widget, or Android binding the media service on its own.
 *
 * Channels:
 * - `arcreader/background`: start/stop (wake lock + silent track), and
 *   native -> Dart "volume" events (media volume hit 0 / came back).
 * - `arcreader/widget`: Dart -> "update" (widget state), "takePending";
 *   native -> Dart "command" (widget button).
 * - `arcreader/open`: "Open with" from a file manager. Dart -> "takeOpen"
 *   (file the app was launched with); native -> Dart "open" (new intent).
 *   Both give {path, name}: a private cache copy of the content:// file.
 */
class ArcNativePlugin : FlutterPlugin, ActivityAware, PluginRegistry.NewIntentListener {
    private var openChannel: MethodChannel? = null
    private var activityBinding: ActivityPluginBinding? = null

    /** Opened file waiting for Dart to ask (cold start). */
    @Volatile private var pendingOpen: Map<String, String>? = null

    private var context: Context? = null
    private var background: MethodChannel? = null
    private var volumeReceiver: BroadcastReceiver? = null
    private var volumeObserver: android.database.ContentObserver? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val ctx = binding.applicationContext
        context = ctx
        val bg = MethodChannel(binding.binaryMessenger, "arcreader/background")
        bg.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    CpuWakeLock.acquire(ctx)
                    SilentPlayer.start()
                    result.success(null)
                }
                "stop" -> {
                    CpuWakeLock.release()
                    SilentPlayer.stop()
                    result.success(null)
                }
                "inCall" -> {
                    // Ringing / in a call / VoIP: the one interruption that
                    // still pauses with "keep reading over other sounds".
                    val am = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    result.success(am.mode != AudioManager.MODE_NORMAL)
                }
                "mediaVolume" -> {
                    val am = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    result.success(am.getStreamVolume(AudioManager.STREAM_MUSIC))
                }
                else -> result.notImplemented()
            }
        }
        background = bg

        val widget = MethodChannel(binding.binaryMessenger, "arcreader/widget")
        widget.setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    @Suppress("UNCHECKED_CAST")
                    WidgetBridge.save(ctx, call.arguments as Map<String, Any?>)
                    result.success(null)
                }
                "takePending" -> {
                    val p = WidgetBridge.pending
                    WidgetBridge.pending = null
                    result.success(p)
                }
                else -> result.notImplemented()
            }
        }
        WidgetBridge.channel = widget
        watchVolume(ctx, bg)

        val open = MethodChannel(binding.binaryMessenger, "arcreader/open")
        open.setMethodCallHandler { call, result ->
            when (call.method) {
                "takeOpen" -> {
                    val p = pendingOpen
                    pendingOpen = null
                    result.success(p)
                }
                else -> result.notImplemented()
            }
        }
        openChannel = open
    }

    // ------------------------------------------------ "Open with"

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addOnNewIntentListener(this)
        val intent = binding.activity.intent
        if (intent != null && handleView(intent, cold = true)) {
            // Don't re-open the same file after rotation / recreation.
            intent.action = Intent.ACTION_MAIN
            intent.data = null
        }
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addOnNewIntentListener(this)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeOnNewIntentListener(this)
        activityBinding = null
    }

    override fun onNewIntent(intent: Intent): Boolean = handleView(intent, cold = false)

    /** Copies the viewed file to cache (off the main thread), then hands it to Dart. */
    private fun handleView(intent: Intent, cold: Boolean): Boolean {
        if (intent.action != Intent.ACTION_VIEW) return false
        val uri = intent.data ?: return false
        val ctx = context ?: return false
        Thread {
            val file = try { copyToCache(ctx, uri) } catch (e: Exception) {
                android.util.Log.w("ArcReader", "open-with copy failed", e); null
            } ?: return@Thread
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                val ch = openChannel
                if (cold || ch == null) pendingOpen = file
                // Warm app: push now. Cold start: Dart also asks via takeOpen.
                ch?.invokeMethod("open", file)
            }
        }.start()
        return true
    }

    private fun copyToCache(ctx: Context, uri: Uri): Map<String, String> {
        var name: String? = null
        if (uri.scheme == "content") {
            ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) name = c.getString(0)
            }
        }
        val display = name ?: uri.lastPathSegment?.substringAfterLast('/') ?: "book"
        val dir = File(ctx.cacheDir, "opened").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() } // keep only the latest
        val safe = display.replace(Regex("[^A-Za-z0-9._ -]"), "_").take(120)
        val out = File(dir, safe.ifBlank { "book" })
        val input = ctx.contentResolver.openInputStream(uri) ?: throw IllegalStateException("no stream")
        input.use { i -> out.outputStream().use { o -> i.copyTo(o) } }
        return mapOf("path" to out.absolutePath, "name" to display, "mime" to (ctx.contentResolver.getType(uri) ?: ""))
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        background?.setMethodCallHandler(null)
        background = null
        openChannel?.setMethodCallHandler(null)
        openChannel = null
        WidgetBridge.channel?.setMethodCallHandler(null)
        WidgetBridge.channel = null
        volumeReceiver?.let { r -> try { context?.unregisterReceiver(r) } catch (_: Exception) {} }
        volumeReceiver = null
        volumeObserver?.let { o -> context?.contentResolver?.unregisterContentObserver(o) }
        volumeObserver = null
        context = null
    }

    /** Tells Dart when the media volume reaches 0 or comes back up. */
    private fun watchVolume(ctx: Context, ch: MethodChannel) {
        val am = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        var last = am.getStreamVolume(AudioManager.STREAM_MUSIC)
        val check = {
            val v = am.getStreamVolume(AudioManager.STREAM_MUSIC)
            if ((v == 0) != (last == 0)) {
                ch.invokeMethod("volume", v)
            }
            last = v
        }
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) = check()
        }
        // Not every device/ROM sends VOLUME_CHANGED_ACTION reliably; the
        // persisted volume setting changing is a second trigger.
        val obs = object : android.database.ContentObserver(android.os.Handler(android.os.Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) = check()
        }
        ctx.contentResolver.registerContentObserver(android.provider.Settings.System.CONTENT_URI, true, obs)
        volumeObserver = obs
        val filter = IntentFilter("android.media.VOLUME_CHANGED_ACTION")
        if (Build.VERSION.SDK_INT >= 33) {
            // EXPORTED: VOLUME_CHANGED_ACTION isn't a protected broadcast, so a
            // NOT_EXPORTED receiver may not get it. We re-read the real volume
            // anyway, so a spoofed intent can't do anything.
            ctx.registerReceiver(r, filter, Context.RECEIVER_EXPORTED)
        } else {
            ctx.registerReceiver(r, filter)
        }
        volumeReceiver = r
    }
}

/** Widget state store + link to Dart; the app's widget providers read it. */
object WidgetBridge {
    const val PREFS = "arc_widget"
    const val ACTION_REFRESH = "com.ridwansharif.arcreader.WIDGET_REFRESH"

    /** Set while an engine with Dart is attached. */
    @Volatile var channel: MethodChannel? = null

    /** Widget command waiting for Dart to come up (cold start). */
    @Volatile var pending: String? = null

    fun save(context: Context, state: Map<String, Any?>) {
        val e = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        for ((k, v) in state) {
            when (v) {
                is Boolean -> e.putBoolean(k, v)
                is Number -> e.putInt(k, v.toInt())
                is String -> e.putString(k, v)
                null -> e.remove(k)
            }
        }
        e.apply()
        // Redraw: the providers live in the app module.
        for (cls in listOf("ArcWidget")) { // ArcWidget.refresh redraws both sizes
            context.sendBroadcast(
                Intent(ACTION_REFRESH).setComponent(
                    ComponentName(context.packageName, "com.ridwansharif.arcreader.$cls")
                )
            )
        }
    }
}

/**
 * Partial wake lock: keeps the CPU (not the screen) awake while reading so
 * Dart timers for sentence/paragraph pauses fire on time with the screen off.
 */
object CpuWakeLock {
    private const val TIMEOUT_MS = 4L * 60 * 60 * 1000 // safety cap; refreshed each chapter
    private var lock: PowerManager.WakeLock? = null

    @Synchronized
    fun acquire(context: Context) {
        val l = lock ?: (context.getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ArcReader:read-aloud")
            .also { it.setReferenceCounted(false); lock = it }
        l.acquire(TIMEOUT_MS) // re-acquire resets the timeout
    }

    @Synchronized
    fun release() {
        lock?.let { if (it.isHeld) it.release() }
    }
}

/**
 * The system TTS engine plays speech from ITS process, so Android doesn't see
 * ArcReader as the app playing audio and sends headset / Bluetooth media
 * buttons nowhere. A looping all-zero AudioTrack from our own process while
 * reading makes our media session the media-button target. Static buffer,
 * no thread: ~0 CPU.
 */
object SilentPlayer {
    private const val RATE = 22050
    private var track: AudioTrack? = null

    @Synchronized
    fun start() {
        if (track != null) return
        try {
            val frames = RATE / 2 // 0.5 s of silence, looped forever
            val t = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(RATE)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setTransferMode(AudioTrack.MODE_STATIC)
                .setBufferSizeInBytes(frames * 2)
                .build()
            t.write(ShortArray(frames), 0, frames)
            t.setLoopPoints(0, frames, -1)
            t.play()
            track = t
        } catch (e: Exception) {
            android.util.Log.w("ArcReader", "silent track failed", e)
        }
    }

    @Synchronized
    fun stop() {
        track?.let {
            try { it.stop() } catch (_: Exception) {}
            it.release()
        }
        track = null
    }
}
