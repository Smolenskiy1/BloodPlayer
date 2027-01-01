package app.bloodplayer.network

import java.io.File
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.OkHttpClient
import okhttp3.Request

data class AppUpdateInfo(
    val version: String,
    val downloadUrl: String,
    val releaseNotes: String,
    val isSameVersionRebuild: Boolean = false,
    val assetUpdatedAtMs: Long = 0L,
    val isNewer: Boolean = true,
)

/**
 * Проверка и скачивание обновлений APK через GitHub Releases API (Этап 6).
 * Поддерживает обнаружение новых сборок даже с тем же номером версии (по `updated_at` ассета).
 */
class UpdateChecker(
    private val repo: String = "Smolenskiy1/BloodPlayer",
) {
    private val json = Json {
        ignoreUnknownKeys = true
        isLenient = true
    }

    private val client = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    suspend fun checkLatest(
        currentVersion: String,
        currentBuildTimeMs: Long = 0L,
    ): Result<AppUpdateInfo?> = withContext(Dispatchers.IO) {
        runCatching {
            val req = Request.Builder()
                .url("https://api.github.com/repos/$repo/releases/latest")
                .header("Accept", "application/vnd.github+json")
                .header("User-Agent", "bloodPlayer-android/$currentVersion")
                .build()

            client.newCall(req).execute().use { resp ->
                check(resp.isSuccessful) { "GitHub API вернул ${resp.code}" }
                val body = resp.body?.string() ?: error("Пустой ответ GitHub API")
                val obj = json.parseToJsonElement(body).jsonObject
                val tag = obj["tag_name"]?.jsonPrimitive?.content.orEmpty().removePrefix("v")
                if (tag.isBlank()) {
                    return@runCatching null
                }
                val notes = obj["body"]?.jsonPrimitive?.content.orEmpty()
                val assets = obj["assets"]?.jsonArray.orEmpty()
                val apkAsset = assets
                    .mapNotNull { it.jsonObject }
                    .firstOrNull { it["name"]?.jsonPrimitive?.content.orEmpty().endsWith(".apk") }
                    ?: return@runCatching null
                val apkUrl = apkAsset["browser_download_url"]?.jsonPrimitive?.content
                    ?: return@runCatching null
                val updatedAtStr = apkAsset["updated_at"]?.jsonPrimitive?.content.orEmpty()
                val assetUpdatedAtMs = runCatching {
                    if (updatedAtStr.isBlank()) 0L else java.time.Instant.parse(updatedAtStr).toEpochMilli()
                }.getOrDefault(0L)

                val cmp = compareSemver(tag, currentVersion)
                val isNewerVersion = cmp > 0
                val isNewerBuild = cmp == 0 && assetUpdatedAtMs > 0L &&
                    (currentBuildTimeMs <= 0L || assetUpdatedAtMs > currentBuildTimeMs + 120_000L)

                AppUpdateInfo(
                    version = tag,
                    downloadUrl = apkUrl,
                    releaseNotes = notes,
                    isSameVersionRebuild = !isNewerVersion && isNewerBuild,
                    assetUpdatedAtMs = assetUpdatedAtMs,
                    isNewer = isNewerVersion || isNewerBuild,
                )
            }
        }
    }

    suspend fun downloadApk(url: String, destFile: File): Result<File> = withContext(Dispatchers.IO) {
        runCatching {
            destFile.parentFile?.mkdirs()
            val tmp = File(destFile.parentFile, "${destFile.name}.tmp")
            val req = Request.Builder()
                .url(url)
                .header("User-Agent", "bloodPlayer-android")
                .build()
            client.newCall(req).execute().use { resp ->
                check(resp.isSuccessful) { "Ошибка скачивания: ${resp.code}" }
                val body = resp.body ?: error("Пустое тело ответа")
                tmp.outputStream().use { out -> body.byteStream().copyTo(out) }
            }
            check(tmp.length() > 0L) { "Скачанный файл пуст" }
            if (destFile.exists()) destFile.delete()
            check(tmp.renameTo(destFile)) { "Не удалось сохранить APK" }
            destFile
        }
    }

    private fun compareSemver(a: String, b: String): Int {
        val pa = a.substringBefore('-').split('.').map { it.toIntOrNull() ?: 0 }
        val pb = b.substringBefore('-').split('.').map { it.toIntOrNull() ?: 0 }
        val maxLen = maxOf(pa.size, pb.size, 3)
        for (i in 0 until maxLen) {
            val va = pa.getOrElse(i) { 0 }
            val vb = pb.getOrElse(i) { 0 }
            if (va != vb) return va.compareTo(vb)
        }
        return 0
    }
}
