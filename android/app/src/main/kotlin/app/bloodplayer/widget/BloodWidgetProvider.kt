package app.bloodplayer.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.widget.RemoteViews
import app.bloodplayer.MainActivity
import app.bloodplayer.R
import app.bloodplayer.audio.BloodPlayerService

/**
 * Виджет рабочего стола, синхронизированный с MediaSessionService (Этап 6).
 */
class BloodWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val title = prefs.getString(KEY_TITLE, "bloodPlayer").orEmpty()
        val artist = prefs.getString(KEY_ARTIST, "Ничего не играет").orEmpty()
        val isPlaying = prefs.getBoolean(KEY_PLAYING, false)
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, buildViews(context, title, artist, isPlaying))
        }
    }

    companion object {
        const val ACTION_PLAY_PAUSE = "app.bloodplayer.widget.PLAY_PAUSE"
        const val ACTION_PREV = "app.bloodplayer.widget.PREV"
        const val ACTION_NEXT = "app.bloodplayer.widget.NEXT"

        private const val PREFS_NAME = "blood_widget_state"
        private const val KEY_TITLE = "title"
        private const val KEY_ARTIST = "artist"
        private const val KEY_PLAYING = "is_playing"

        fun updateAll(context: Context, title: String, artist: String, isPlaying: Boolean) {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_TITLE, title.ifBlank { "bloodPlayer" })
                .putString(KEY_ARTIST, artist.ifBlank { if (isPlaying) "" else "Ничего не играет" })
                .putBoolean(KEY_PLAYING, isPlaying)
                .apply()

            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, BloodWidgetProvider::class.java))
            if (ids.isEmpty()) return
            val views = buildViews(context, title, artist, isPlaying)
            for (id in ids) {
                manager.updateAppWidget(id, views)
            }
        }

        private fun buildViews(
            context: Context,
            title: String,
            artist: String,
            isPlaying: Boolean,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_blood_player)
            views.setTextViewText(R.id.widget_title, title.ifBlank { "bloodPlayer" })
            views.setTextViewText(R.id.widget_artist, artist.ifBlank { "Ничего не играет" })
            views.setImageViewResource(
                R.id.widget_play_pause,
                if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
            )

            val openIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val openPending = PendingIntent.getActivity(
                context,
                0,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(R.id.widget_root, openPending)
            views.setOnClickPendingIntent(R.id.widget_prev, servicePending(context, ACTION_PREV, 1))
            views.setOnClickPendingIntent(R.id.widget_play_pause, servicePending(context, ACTION_PLAY_PAUSE, 2))
            views.setOnClickPendingIntent(R.id.widget_next, servicePending(context, ACTION_NEXT, 3))
            return views
        }

        private fun servicePending(context: Context, action: String, reqCode: Int): PendingIntent {
            val intent = Intent(context, BloodPlayerService::class.java).apply {
                this.action = action
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                PendingIntent.getForegroundService(context, reqCode, intent, flags)
            } else {
                PendingIntent.getService(context, reqCode, intent, flags)
            }
        }
    }
}
