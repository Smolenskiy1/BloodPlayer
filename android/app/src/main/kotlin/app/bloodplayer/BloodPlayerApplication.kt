package app.bloodplayer

import android.app.Application

class BloodPlayerApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        // Точка подключения глобальных сервисов (MediaSessionService, DI, трейты) начиная с Этапа 1.
    }
}
