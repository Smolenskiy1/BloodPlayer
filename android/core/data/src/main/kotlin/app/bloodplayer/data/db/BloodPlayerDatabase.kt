package app.bloodplayer.data.db

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

@Database(
    entities = [
        SongEntity::class,
        PlaylistEntity::class,
        PlaylistSongEntity::class,
        RecentEntity::class,
    ],
    version = 2,
    exportSchema = false
)
abstract class BloodPlayerDatabase : RoomDatabase() {

    abstract fun songDao(): SongDao
    abstract fun playlistDao(): PlaylistDao
    abstract fun playlistSongDao(): PlaylistSongDao
    abstract fun recentDao(): RecentDao

    companion object {
        /** v1 → v2: добавлены version и ymArtistId (Этап 3, ЯМ). */
        private val MIGRATION_1_2 = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE songs ADD COLUMN version TEXT DEFAULT NULL")
                db.execSQL("ALTER TABLE songs ADD COLUMN ymArtistId TEXT DEFAULT NULL")
            }
        }

        fun build(context: Context): BloodPlayerDatabase =
            Room.databaseBuilder(
                context.applicationContext,
                BloodPlayerDatabase::class.java,
                "bloodplayer.db"
            )
                .addMigrations(MIGRATION_1_2)
                .build()
    }
}
