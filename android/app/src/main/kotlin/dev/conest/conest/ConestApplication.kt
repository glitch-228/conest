package dev.conest.conest

import android.app.Application
import android.content.Context
import android.util.Log

/// Every process entry (activity, receiver or headless service) gets the
/// application context before a Flutter engine can start native networking.
class ConestApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        try {
            System.loadLibrary("conest_native")
            check(nativeInitialize(applicationContext))
            Log.i("ConestNative", "Android application context installed")
        } catch (error: LinkageError) {
            // Native transport is optional; the Dart loader retains the
            // existing Conest-relay fallback on unsupported installations.
            Log.w("ConestNative", "Native Android bootstrap unavailable", error)
        }
    }

    private external fun nativeInitialize(context: Context): Boolean
}
