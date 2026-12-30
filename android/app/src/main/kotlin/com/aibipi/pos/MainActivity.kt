package com.aibipi.pos

import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val DEVICE_CHANNEL = "com.aibipi.pos/device"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DEVICE_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceIdentity" -> {
                    val androidId = readAndroidId()
                    val manufacturer = (Build.MANUFACTURER ?: "").trim()
                    val model = (Build.MODEL ?: "").trim()
                    val deviceName = buildDeviceName(manufacturer, model)

                    result.success(
                        mapOf(
                            "android_id" to androidId,
                            "device_name" to deviceName,
                            "manufacturer" to manufacturer,
                            "model" to model,
                            "sdk_int" to Build.VERSION.SDK_INT
                        )
                    )
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun readAndroidId(): String? {
        return try {
            val raw = Settings.Secure.getString(
                applicationContext.contentResolver,
                Settings.Secure.ANDROID_ID
            )
            val cleaned = raw?.trim()
            if (cleaned.isNullOrEmpty()) null else cleaned
        } catch (_: Throwable) {
            null
        }
    }

    private fun buildDeviceName(manufacturer: String, model: String): String {
        val combined = when {
            manufacturer.isEmpty() -> model
            model.isEmpty() -> manufacturer
            model.lowercase().startsWith(manufacturer.lowercase()) -> model
            else -> "$manufacturer $model"
        }.trim()
        return if (combined.length > 100) combined.substring(0, 100) else combined
    }
}
