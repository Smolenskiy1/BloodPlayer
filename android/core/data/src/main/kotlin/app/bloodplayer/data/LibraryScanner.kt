package app.bloodplayer.data

import android.content.ContentUris
import android.content.Context
import android.net.Uri
import android.provider.MediaStore
import app.bloodplayer.model.Song

/**
 * Сканирование локальной музыки через MediaStore (аналог LocalLibraryScanner.swift).
 * Возвращает треки с `content://` URI — их умеет играть ExoPlayer без файлового пути.
 */
object LibraryScanner {

    private const val CONTENT_URI = "content://media/external/audio/media"
    private const val ALBUM_ART_URI = "content://media/external/audio/albumart"

    fun scan(context: Context): List<Song> {
        val result = mutableListOf<Song>()
        val collection = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.ALBUM_ID,
            MediaStore.Audio.Media.DATE_ADDED,
        )
        val sortOrder = "${MediaStore.Audio.Media.DATE_ADDED} DESC"

        context.contentResolver.query(collection, projection, null, null, sortOrder)?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val titleCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val artistCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val albumCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
            val durationCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            val albumIdCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM_ID)
            val addedCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_ADDED)

            while (cursor.moveToNext()) {
                val mediaId = cursor.getLong(idCol)
                val uri = ContentUris.withAppendedId(Uri.parse(CONTENT_URI), mediaId).toString()
                val albumId = if (cursor.isNull(albumIdCol)) null else cursor.getLong(albumIdCol)
                val coverRef = albumId?.let {
                    ContentUris.withAppendedId(Uri.parse(ALBUM_ART_URI), it).toString()
                }
                result += Song(
                    id = "local:$mediaId",
                    uri = uri,
                    title = cursor.getString(titleCol) ?: "Без названия",
                    artist = cursor.getString(artistCol) ?: "Неизвестный исполнитель",
                    album = cursor.getString(albumCol) ?: "Неизвестный альбом",
                    durationMs = cursor.getLong(durationCol).coerceAtLeast(0),
                    coverRef = coverRef,
                    addedAt = if (cursor.isNull(addedCol)) System.currentTimeMillis()
                    else cursor.getLong(addedCol) * 1000L,
                )
            }
        }
        return result
    }
}
