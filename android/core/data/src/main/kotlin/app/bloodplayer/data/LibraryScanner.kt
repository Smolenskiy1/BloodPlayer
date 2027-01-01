package app.bloodplayer.data

import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import app.bloodplayer.model.Song

/**
 * Сканирование локальной музыки через MediaStore (аналог LocalLibraryScanner.swift)
 * и импорт выбранных файлов / папок через Storage Access Framework (SAF).
 * Возвращает треки с `content://` URI — их умеет играть ExoPlayer без файлового пути.
 */
object LibraryScanner {

    private const val CONTENT_URI = "content://media/external/audio/media"
    private const val ALBUM_ART_URI = "content://media/external/audio/albumart"
    private val AUDIO_EXTENSIONS = setOf("mp3", "flac", "m4a", "aac", "wav", "ogg", "opus", "alac")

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
            MediaStore.Audio.Media.MIME_TYPE,
            MediaStore.Audio.Media.DISPLAY_NAME,
        )
        val sortOrder = "${MediaStore.Audio.Media.DATE_ADDED} DESC"
        val losslessExts = setOf("flac", "alac", "wav", "aiff", "aif")

        runCatching {
            context.contentResolver.query(collection, projection, null, null, sortOrder)?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
                val titleCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
                val artistCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
                val albumCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
                val durationCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
                val albumIdCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM_ID)
                val addedCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_ADDED)
                val mimeCol = cursor.getColumnIndex(MediaStore.Audio.Media.MIME_TYPE)
                val displayNameCol = cursor.getColumnIndex(MediaStore.Audio.Media.DISPLAY_NAME)

                while (cursor.moveToNext()) {
                    val mediaId = cursor.getLong(idCol)
                    val uri = ContentUris.withAppendedId(Uri.parse(CONTENT_URI), mediaId).toString()
                    val albumId = if (cursor.isNull(albumIdCol)) null else cursor.getLong(albumIdCol)
                    val coverRef = albumId?.let {
                        ContentUris.withAppendedId(Uri.parse(ALBUM_ART_URI), it).toString()
                    }
                    val mime = if (mimeCol >= 0 && !cursor.isNull(mimeCol)) cursor.getString(mimeCol).orEmpty() else ""
                    val displayName = if (displayNameCol >= 0 && !cursor.isNull(displayNameCol)) cursor.getString(displayNameCol).orEmpty() else ""
                    val ext = displayName.substringAfterLast('.', "").lowercase()
                    val isLossless = mime.contains("flac", true) ||
                        mime.contains("alac", true) ||
                        mime.contains("wav", true) ||
                        ext in losslessExts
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
                        isLossless = isLossless,
                    )
                }
            }
        }
        return result
    }

    /** Импорт выбранных пользователем аудиофайлов (OpenMultipleDocuments). */
    fun importAudioUris(context: Context, uris: List<Uri>): List<Song> {
        val result = mutableListOf<Song>()
        for (uri in uris) {
            runCatching {
                context.contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            }
            val displayName = queryDisplayName(context, uri)
            val mime = runCatching { context.contentResolver.getType(uri) }.getOrNull().orEmpty()
            buildSongFromUri(context, uri, displayName, mime)?.let { result += it }
        }
        return result
    }

    /** Рекурсивное сканирование выбранной папки (OpenDocumentTree) глубиной до 8. */
    fun scanFolderTree(context: Context, treeUri: Uri): List<Song> {
        runCatching {
            context.contentResolver.takePersistableUriPermission(
                treeUri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        }
        val rootDocId = runCatching { DocumentsContract.getTreeDocumentId(treeUri) }.getOrNull()
            ?: return emptyList()
        val result = mutableListOf<Song>()
        traverseFolder(context, treeUri, rootDocId, depth = 0, out = result)
        return result
    }

    private fun traverseFolder(
        context: Context,
        treeUri: Uri,
        parentDocId: String,
        depth: Int,
        out: MutableList<Song>,
    ) {
        if (depth > 8) return
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
        )
        runCatching {
            context.contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val mimeCol = cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val nameCol = cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                while (cursor.moveToNext()) {
                    val docId = cursor.getString(idCol) ?: continue
                    val mime = cursor.getString(mimeCol).orEmpty()
                    val name = cursor.getString(nameCol)
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        traverseFolder(context, treeUri, docId, depth + 1, out)
                    } else if (isAudioFile(name, mime)) {
                        val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                        buildSongFromUri(context, docUri, name, mime)?.let { out += it }
                    }
                }
            }
        }
    }

    private fun isAudioFile(displayName: String?, mime: String): Boolean {
        if (mime.startsWith("audio/", ignoreCase = true)) return true
        val ext = displayName?.substringAfterLast('.', "")?.lowercase().orEmpty()
        return ext in AUDIO_EXTENSIONS
    }

    private fun queryDisplayName(context: Context, uri: Uri): String? = runCatching {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    }.getOrNull()

    private fun buildSongFromUri(
        context: Context,
        uri: Uri,
        displayName: String?,
        mime: String,
    ): Song? {
        val fallbackTitle = displayName
            ?.substringBeforeLast('.')
            ?.takeIf { it.isNotBlank() }
            ?: "Без названия"
        var title = fallbackTitle
        var artist = "Неизвестный исполнитель"
        var album = "Локальные файлы"
        var durationMs = 0L

        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(context, uri)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)
                ?.takeIf { it.isNotBlank() }
                ?.let { title = it }
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST)
                ?.takeIf { it.isNotBlank() }
                ?.let { artist = it }
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM)
                ?.takeIf { it.isNotBlank() }
                ?.let { album = it }
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull()
                ?.coerceAtLeast(0L)
                ?.let { durationMs = it }
        } catch (_: Exception) {
            // Используем fallback-метаданные из имени файла
        } finally {
            runCatching { retriever.release() }
        }

        val isLossless = (displayName?.endsWith(".flac", ignoreCase = true) == true) ||
            mime.contains("flac", ignoreCase = true)
        val stableId = "saf:${uri.toString().hashCode().toUInt().toString(16)}"
        return Song(
            id = stableId,
            uri = uri.toString(),
            title = title,
            artist = artist,
            album = album,
            durationMs = durationMs,
            coverRef = null,
            addedAt = System.currentTimeMillis(),
            isLossless = isLossless,
        )
    }
}
