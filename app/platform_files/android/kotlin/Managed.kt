package __PKG__

import android.Manifest
import android.app.admin.DeviceAdminReceiver
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings

/**
 * Hilfen für verwaltete Geräte (Device-Owner-Modus, z. B. firmeneigene Geräte).
 *
 * Wichtig: Auch als Device Owner umgeht die App NICHT die Android-Abfrage für die Bildschirmaufnahme.
 * Android verlangt diese Bestätigung bei jeder Sitzung am Gerät (kein dokumentierter Ausweg).
 * Der Device-Owner-Modus erspart nur das manuelle Einrichten: Benachrichtigungs-Berechtigung und
 * der Fernsteuerungs-Dienst (Bedienungshilfe) werden ohne Handgriffe des Nutzers aktiviert.
 */
object Managed {
    /** Schaltet den Fernsteuerungs-Dienst ein, wenn die App WRITE_SECURE_SETTINGS besitzt (per adb vergeben). */
    fun enableAccessibility(ctx: Context): Boolean {
        if (ctx.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) != PackageManager.PERMISSION_GRANTED) {
            return false
        }
        val component = ComponentName(ctx, RemoteControlService::class.java).flattenToString()
        val resolver = ctx.contentResolver
        val current = Settings.Secure.getString(resolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: ""
        if (current.split(':').contains(component)) return true
        val updated = if (current.isEmpty()) component else "$current:$component"
        return try {
            Settings.Secure.putString(resolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, updated) &&
                Settings.Secure.putInt(resolver, Settings.Secure.ACCESSIBILITY_ENABLED, 1)
        } catch (e: SecurityException) {
            false
        }
    }
}

/** Wird beim Einrichten als Device Owner aufgerufen (`dpm set-device-owner`, siehe tools/android_managed_setup.sh). */
class FernwartungAdminReceiver : DeviceAdminReceiver() {
    override fun onEnabled(context: Context, intent: Intent) {
        super.onEnabled(context, intent)
        val dpm = context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
        val admin = ComponentName(context, FernwartungAdminReceiver::class.java)
        if (!dpm.isDeviceOwnerApp(context.packageName)) return
        try {
            if (Build.VERSION.SDK_INT >= 33) {
                dpm.setPermissionGrantState(
                    admin, context.packageName, Manifest.permission.POST_NOTIFICATIONS,
                    DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED
                )
            }
            dpm.setPermissionGrantState(
                admin, context.packageName, Manifest.permission.WRITE_SECURE_SETTINGS,
                DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED
            )
        } catch (e: SecurityException) {
            // Auf manchen Geräten nicht erlaubt: dann per adb vergeben (Skript macht das).
        }
        Managed.enableAccessibility(context)
    }
}
