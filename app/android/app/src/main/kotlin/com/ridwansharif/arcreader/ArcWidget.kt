package com.ridwansharif.arcreader

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import com.ridwansharif.arc_native.WidgetBridge
import com.ryanheise.audioservice.AudioServicePlugin

/**
 * Home-screen player widget (3x1, resizable).
 *
 * Dart pushes the state (book, sentence, progress, playing) through the
 * "arcreader/widget" channel -> arc_native WidgetBridge.save -> prefs +
 * ACTION_REFRESH broadcast -> [refresh] redraws every widget.
 * Buttons broadcast back here; [onReceive] forwards the command to Dart.
 * If the app isn't running, the shared Flutter engine is started headless
 * (no screen) so ▶ can resume the last book without opening the app.
 */
class ArcWidget : AppWidgetProvider() {

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, build(context, manager, id))
    }

    override fun onAppWidgetOptionsChanged(
        context: Context, manager: AppWidgetManager, id: Int, newOptions: Bundle
    ) {
        manager.updateAppWidget(id, build(context, manager, id))
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == WidgetBridge.ACTION_REFRESH) {
            refresh(context)
            return
        }
        if (intent.action == ACTION) {
            val cmd = intent.getStringExtra(EXTRA_CMD) ?: return
            send(context.applicationContext, cmd)
            return
        }
        super.onReceive(context, intent)
    }

    companion object {
        private const val ACTION = "com.ridwansharif.arcreader.WIDGET_CMD"
        private const val EXTRA_CMD = "cmd"
        private const val PREFS = WidgetBridge.PREFS

        private fun send(context: Context, cmd: String) {
            val ch = WidgetBridge.channel
            if (ch != null) {
                ch.invokeMethod("command", cmd)
            } else {
                // Cold start: boot the shared engine without UI (the arc_native
                // plugin attaches to it); Dart asks for the command when ready.
                WidgetBridge.pending = cmd
                AudioServicePlugin.getFlutterEngine(context)
            }
        }

        fun refresh(context: Context) {
            val m = AppWidgetManager.getInstance(context)
            val ids = m.getAppWidgetIds(ComponentName(context, ArcWidget::class.java))
            for (id in ids) m.updateAppWidget(id, build(context, m, id))
        }

        private var coverCache: Pair<String, Bitmap?>? = null

        private fun cover(path: String?): Bitmap? {
            if (path.isNullOrEmpty()) return null
            coverCache?.let { if (it.first == path) return it.second }
            val bmp = try {
                val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(path, opts)
                var sample = 1
                while (opts.outHeight / sample > 300) sample *= 2
                BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
            } catch (_: Exception) { null }
            coverCache = path to bmp
            return bmp
        }

        private fun build(context: Context, m: AppWidgetManager, id: Int): RemoteViews {
            val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val v = RemoteViews(context.packageName, R.layout.widget_player)
            val hasBook = p.getBoolean("hasBook", false)
            val playing = isPlaying(context)
            v.setTextViewText(R.id.widget_title, p.getString("title", null) ?: "ArcReader")
            v.setTextViewText(
                R.id.widget_line,
                p.getString("line", null)?.takeIf { it.isNotBlank() }
                    ?: if (hasBook) "Paused" else "Tap ▶ to keep reading"
            )
            v.setProgressBar(R.id.widget_progress, 1000, p.getInt("progress", 0), false)
            v.setImageViewResource(
                R.id.widget_play,
                if (playing) R.drawable.widget_ic_pause else R.drawable.widget_ic_play
            )
            v.setContentDescription(R.id.widget_play, if (playing) "Pause" else "Play")

            // Narrow widget (3 cells on small phones): drop the cover.
            // Short (1 row on phones with small cells): drop the sentence line.
            val opts = m.getAppWidgetOptions(id)
            val minW = opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 250)
            // Portrait size = min width x max height.
            val maxH = opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 100)
            v.setViewVisibility(R.id.widget_line, if (maxH < 78) View.GONE else View.VISIBLE)
            val bmp = cover(p.getString("cover", null))
            if (minW < 200) {
                v.setViewVisibility(R.id.widget_cover, View.GONE)
            } else {
                v.setViewVisibility(R.id.widget_cover, View.VISIBLE)
                if (bmp != null) v.setImageViewBitmap(R.id.widget_cover, bmp)
                else v.setImageViewResource(R.id.widget_cover, R.mipmap.ic_launcher_round)
            }

            v.setOnClickPendingIntent(R.id.widget_prev, cmdIntent(context, "prev", 1))
            v.setOnClickPendingIntent(R.id.widget_play, cmdIntent(context, "playpause", 2))
            v.setOnClickPendingIntent(R.id.widget_next, cmdIntent(context, "next", 3))
            v.setOnClickPendingIntent(R.id.widget_stop, cmdIntent(context, "stop", 4))
            // Tap anywhere else: open the app (reader if a book is loaded).
            val open = Intent(context, MainActivity::class.java)
                .putExtra("widget_open", true)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            val openPi = PendingIntent.getActivity(
                context, 10, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            v.setOnClickPendingIntent(R.id.widget_root, openPi)
            v.setOnClickPendingIntent(R.id.widget_cover, openPi)
            return v
        }

        private fun isPlaying(context: Context): Boolean {
            // Saved "playing" is stale if the app was killed (update, crash,
            // low memory): only trust it while Dart is attached.
            return WidgetBridge.channel != null && context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getBoolean("playing", false)
        }

        private fun openIntent(context: Context): PendingIntent {
            val open = Intent(context, MainActivity::class.java)
                .putExtra("widget_open", true)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            return PendingIntent.getActivity(
                context, 10, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        /** Large "Continue" card (4x2). */
        fun buildLarge(context: Context, m: AppWidgetManager, id: Int): RemoteViews {
            val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val v = RemoteViews(context.packageName, R.layout.widget_continue)
            val hasBook = p.getBoolean("hasBook", false)
            val playing = isPlaying(context)
            v.setTextViewText(R.id.widget_eyebrow, if (playing) "READING ALOUD" else "CONTINUE READING")
            v.setTextViewText(R.id.widget_title, p.getString("title", null) ?: "ArcReader")
            v.setTextViewText(R.id.widget_chapter, p.getString("chapter", null) ?: "")
            v.setProgressBar(R.id.widget_ch_progress, 1000, p.getInt("chProgress", 0), false)
            v.setTextViewText(R.id.widget_ch_left, p.getString("chLeft", null) ?: "")
            v.setProgressBar(R.id.widget_progress, 1000, p.getInt("progress", 0), false)
            v.setTextViewText(R.id.widget_book_left, p.getString("bookLeft", null) ?: "")
            v.setTextViewText(
                R.id.widget_line,
                p.getString("sentence", null)?.takeIf { it.isNotBlank() }
                    ?: if (hasBook) "Paused" else "Tap ▶ to keep reading"
            )
            v.setImageViewResource(
                R.id.widget_play,
                if (playing) R.drawable.widget_ic_pause else R.drawable.widget_ic_play
            )
            v.setContentDescription(R.id.widget_play, if (playing) "Pause" else "Play")
            // Short card (2 small rows): drop the sentence.
            val maxH = m.getAppWidgetOptions(id).getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 200)
            v.setViewVisibility(R.id.widget_line, if (maxH < 190) View.GONE else View.VISIBLE)
            val bmp = cover(p.getString("cover", null))
            if (bmp != null) v.setImageViewBitmap(R.id.widget_cover, bmp)
            else v.setImageViewResource(R.id.widget_cover, R.mipmap.ic_launcher_round)

            v.setOnClickPendingIntent(R.id.widget_prevch, cmdIntent(context, "prevch", 5))
            v.setOnClickPendingIntent(R.id.widget_prev, cmdIntent(context, "prev", 1))
            v.setOnClickPendingIntent(R.id.widget_play, cmdIntent(context, "playpause", 2))
            v.setOnClickPendingIntent(R.id.widget_next, cmdIntent(context, "next", 3))
            v.setOnClickPendingIntent(R.id.widget_nextch, cmdIntent(context, "nextch", 6))
            val openPi = openIntent(context)
            v.setOnClickPendingIntent(R.id.widget_root, openPi)
            v.setOnClickPendingIntent(R.id.widget_cover, openPi)
            return v
        }

        private fun cmdIntent(context: Context, cmd: String, code: Int): PendingIntent {
            val i = Intent(context, ArcWidget::class.java).setAction(ACTION).putExtra(EXTRA_CMD, cmd)
            return PendingIntent.getBroadcast(
                context, code, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }
    }
}

/** Big "Continue" card; shares state and buttons with [ArcWidget]. */
class ArcContinueWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        for (id in ids) manager.updateAppWidget(id, ArcWidget.buildLarge(context, manager, id))
    }

    override fun onAppWidgetOptionsChanged(
        context: Context, manager: AppWidgetManager, id: Int, newOptions: Bundle
    ) {
        manager.updateAppWidget(id, ArcWidget.buildLarge(context, manager, id))
    }
}