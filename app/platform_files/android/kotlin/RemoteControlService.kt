package __PKG__

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Intent
import android.graphics.Path
import android.os.Build
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * Führt Gesten und Texteingaben aus. Der Dienst reagiert ausschließlich auf Befehle der App,
 * und die App leitet Befehle nur während einer vom Nutzer bestätigten Sitzung mit
 * Berechtigung "Fernsteuerung" weiter. Der Nutzer muss den Dienst selbst in den
 * Systemeinstellungen aktivieren (Android erlaubt das nicht per Code).
 */
class RemoteControlService : AccessibilityService() {
    companion object {
        @Volatile
        var instance: RemoteControlService? = null
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onUnbind(intent: Intent?): Boolean {
        instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    private fun dispatch(path: Path, durationMs: Long): Boolean {
        val stroke = GestureDescription.StrokeDescription(path, 0, durationMs.coerceIn(1, 60_000))
        return dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    fun tap(x: Float, y: Float): Boolean = dispatch(Path().apply { moveTo(x, y) }, 50)

    fun longPress(x: Float, y: Float): Boolean = dispatch(Path().apply { moveTo(x, y) }, 800)

    fun swipe(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long): Boolean =
        dispatch(Path().apply { moveTo(x1, y1); lineTo(x2, y2) }, durationMs)

    fun globalAction(name: String): Boolean = when (name) {
        "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
        "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
        "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
        else -> false
    }

    private fun focusedInput(): AccessibilityNodeInfo? = findFocus(AccessibilityNodeInfo.FOCUS_INPUT)

    private fun currentText(node: AccessibilityNodeInfo): String {
        if (Build.VERSION.SDK_INT >= 26 && node.isShowingHintText) return ""
        return node.text?.toString() ?: ""
    }

    private fun setText(node: AccessibilityNodeInfo, text: String): Boolean {
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        }
        return node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    /** Hängt Text an das fokussierte Eingabefeld an (die Cursorposition wird nicht berücksichtigt). */
    fun typeText(text: String): Boolean {
        val node = focusedInput() ?: return false
        return setText(node, currentText(node) + text)
    }

    fun backspace(): Boolean {
        val node = focusedInput() ?: return false
        return setText(node, currentText(node).dropLast(1))
    }
}
