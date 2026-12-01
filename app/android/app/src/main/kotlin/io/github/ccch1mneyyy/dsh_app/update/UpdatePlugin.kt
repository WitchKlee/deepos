package io.github.ccch1mneyyy.dsh_app.update

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/** Flutter bridge for in-app updates: MethodChannel `dsh/update` (standard PackageInstaller only). */
class UpdatePlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {

    private lateinit var channel: MethodChannel
    private lateinit var appContext: Context
    private lateinit var installer: ApkInstaller
    @Volatile private var activity: Activity? = null
    private val main = Handler(Looper.getMainLooper())
    private var worker = Executors.newFixedThreadPool(2)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        installer = ApkInstaller(appContext)
        if (worker.isShutdown) worker = Executors.newFixedThreadPool(2)
        channel = MethodChannel(binding.binaryMessenger, "dsh/update").also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "privilegedInstallStatus" -> result.success(mapOf("available" to false))
            "reconcileSelfUpdate" -> result.success(mapOf("state" to "idle"))
            "requestUpdateShizukuPermission" -> result.success(false)
            "installPrivileged" -> result.success(mapOf(
                "status" to "failure",
                "errorCode" to "unavailable",
                "submitted" to false,
                "outcomeUnknown" to false,
            ))
            "acknowledgeUnknownSelfUpdate" -> result.success(mapOf("state" to "idle"))
            "info" -> result.success(installer.info())
            "canRequestInstalls" -> result.success(installer.canRequestInstalls())
            "openInstallPermission" -> result.success(installer.openInstallPermission(activity))
            "inspect" -> {
                val apk = apkArgument(call, result) ?: return
                worker.execute {
                    val info = runCatching { installer.inspect(apk) }.getOrElse { mapOf("valid" to false) }
                    main.post { result.success(info) }
                }
            }
            "install" -> {
                val apk = apkArgument(call, result) ?: return
                var replied = false
                worker.execute {
                    installer.install(
                        apk,
                        confirm = ::showConfirm,
                        onResult = { outcome ->
                            main.post {
                                if (!replied) {
                                    replied = true
                                    result.success(outcome)
                                }
                            }
                        },
                    )
                }
            }
            "openWithSystem" -> {
                val apk = apkArgument(call, result) ?: return
                result.success(openWithSystem(apk))
            }
            else -> result.notImplemented()
        }
    }

    private fun openWithSystem(apk: File): Boolean = runCatching {
        val uri = FileProvider.getUriForFile(appContext, "${appContext.packageName}.files", apk)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val host = activity
        if (host != null) host.startActivity(intent) else appContext.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }.isSuccess

    private fun apkArgument(call: MethodCall, result: MethodChannel.Result): File? {
        val path = call.argument<String>("path")
        val file = path?.let(::File)
        if (file == null || !file.isFile) {
            result.error("no_file", "APK not found: $path", null)
            return null
        }
        return file
    }

    private fun showConfirm(intent: Intent): Boolean {
        val host = activity
        return runCatching {
            if (host != null) host.startActivity(intent) else appContext.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }.isSuccess
    }
}
