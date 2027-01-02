# Правила ProGuard/R8 для bloodPlayer Android.

# Android-компоненты из манифеста
-keep class app.bloodplayer.BloodPlayerApplication { *; }
-keep class app.bloodplayer.MainActivity { *; }
-keep class app.bloodplayer.audio.BloodPlayerService { *; }
-keep class app.bloodplayer.widget.BloodWidgetProvider { *; }

# Room (сущности, DAO, база данных, миграции)
-keep class app.bloodplayer.data.db.** { *; }
-keep class * extends androidx.room.RoomDatabase { *; }

# kotlinx.serialization
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt
-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class app.bloodplayer.**$$serializer { *; }
-keepclassmembers class app.bloodplayer.** {
    *** Companion;
}
-keepclasseswithmembers class app.bloodplayer.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep class app.bloodplayer.network.LyricsLine { *; }
-keep class app.bloodplayer.network.LyricsResult { *; }

# EncryptedSharedPreferences / Tink
-keep class com.google.crypto.tink.** { *; }
-dontwarn com.google.crypto.tink.**
-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**

# OkHttp / опциональные TLS-провайдеры
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
