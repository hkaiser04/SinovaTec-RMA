package __PKG__

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Point
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        const val CHANNEL = "app.fernwartung/native"

        /** Wird vom Vordergrunddienst genutzt, um "Beenden" aus der Benachrichtigung an Dart zu melden. */
        @Volatile
        var channel: MethodChannel? = null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel = ch
        ch.setMethodCallHandler { call, result -> handle(call, result) }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun displaySize(): List<Int> {
        val wm = getSystemService(WINDOW_SERVICE) as WindowManager
        return if (Build.VERSION.SDK_INT >= 30) {
            val b = wm.currentWindowMetrics.bounds
            listOf(b.width(), b.height())
        } else {
            val p = Point()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealSize(p)
            listOf(p.x, p.y)
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startCaptureService" -> {
                if (Build.VERSION.SDK_INT >= 33 &&
                    ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                    != PackageManager.PERMISSION_GRANTED
                ) {
                    ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
                }
                ContextCompat.startForegroundService(this, Intent(this, CaptureService::class.java))
                result.success(null)
            }
            "stopCaptureService" -> {
                stopService(Intent(this, CaptureService::class.java))
                result.success(null)
            }
            "isAccessibilityEnabled" -> result.success(RemoteControlService.instance != null)
            "tryEnableAccessibility" -> result.success(Managed.enableAccessibility(this))
            "openAccessibilitySettings" -> {
                startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                result.success(null)
            }
            "displaySize" -> result.success(displaySize())
            else -> handleControl(call, result)
        }
    }

    private fun handleControl(call: MethodCall, result: MethodChannel.Result) {
        val svc = RemoteControlService.instance
        if (svc == null) {
            result.error("no_service", "Bedienungshilfe-Dienst ist nicht aktiv", null)
            return
        }
        fun f(key: String) = (call.argument<Number>(key) ?: 0).toFloat()
        when (call.method) {
            "tap" -> result.success(svc.tap(f("x"), f("y")))
            "longPress" -> result.success(svc.longPress(f("x"), f("y")))
            "swipe" -> result.success(
                svc.swipe(f("x1"), f("y1"), f("x2"), f("y2"), (call.argument<Number>("duration") ?: 300).toLong())
            )
            "globalAction" -> result.success(svc.globalAction(call.argument<String>("name") ?: ""))
            "typeText" -> result.success(svc.typeText(call.argument<String>("text") ?: ""))
            "backspace" -> result.success(svc.backspace())
            else -> result.notImplemented()
        }
    }
}
