package io.github.ccch1mneyyy.dsh_app.mlkit

import android.content.Context

/** Called only when opening the pairing scanner, never at app startup. */
internal object MlKitRuntime {
    private val initialization = MlKitInitialization()

    fun initialize(context: Context) {
        initialization.ensureInitialized {
            val clazz = Class.forName("com.google.mlkit.common.MlKit")
            clazz.getMethod("initialize", Context::class.java).invoke(null, context.applicationContext)
        }
    }
}
