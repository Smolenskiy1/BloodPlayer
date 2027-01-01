package app.bloodplayer.data.db

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase

@Database(
    entities = [
        SongEntity::class,
        PlaylistEntity::class,
        PlaylistSongEntity::class,
        RecentEntity::class,
    ],
    version = 1,
    exportSchema = false
)
abstract class BloodPlayerDatabase : RoomDatabase() {

    abstract fun songDao(): SongDao
    abstract fun playlistDao(): PlaylistDao
    abstract fun playlistSongDao(): PlaylistSongDao
    abstract fun recentDao(): RecentDao

    companion object {
        fun build(context: Context): BloodPlayerDatabase =
            Room.databaseBuilder(
                context.applicationContext,
                BloodPlayerDatabase::class.java,
                "bloodplayer.db"
            ).build()
    }
}
