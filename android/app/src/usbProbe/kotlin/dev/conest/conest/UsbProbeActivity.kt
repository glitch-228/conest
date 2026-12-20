package dev.conest.conest

import android.content.Intent
import android.os.Bundle
import android.system.Os
import android.system.OsConstants
import java.io.File
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterShellArgs
import io.flutter.plugin.common.MethodChannel

class UsbProbeActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        // Only the private control file can request a probe. No intent extras,
        // routes, engine flags, shared files or plugins from the normal app.
        setIntent(Intent(Intent.ACTION_MAIN))
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {}
    override fun shouldHandleDeeplinking() = false
    override fun getFlutterShellArgs() = FlutterShellArgs(
        arrayOf("--disable-vm-service", "--disable-vm-service-publication")
    )

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "conest/usb-probe")
            .setMethodCallHandler { call, result ->
                when {
                    packageName != "dev.conest.conest.debug.usbprobe" -> result.notImplemented()
                    call.method == "root" -> result.success(filesDir.absolutePath)
                    call.method == "publish" -> result.success(runCatching {
                        val name = call.argument<String>("name")
                        val bytes = checkNotNull(call.argument<ByteArray>("bytes"))
                        check(name in setOf("ready", "armed", "result") && bytes.size in 1..1024)
                        val file = File(filesDir, "usb-probe/$name.json")
                        val flags = OsConstants.O_CREAT or OsConstants.O_EXCL or
                            OsConstants.O_WRONLY or OsConstants.O_NOFOLLOW
                        val fd = Os.open(file.path, flags, 384) // 0600
                        try {
                            check(Os.write(fd, bytes, 0, bytes.size) == bytes.size)
                        } finally {
                            Os.close(fd)
                        }
                    }.isSuccess)
                    else -> result.notImplemented()
                }
            }
    }
}
