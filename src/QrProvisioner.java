import android.content.ComponentName;
import android.content.Intent;
import android.os.PersistableBundle;
import java.lang.reflect.Method;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Iterator;
import org.json.JSONObject;

// Fires the same intent the setup wizard sends after scanning a provisioning QR.
// Run as root: CLASSPATH=/data/local/tmp/qr-provisioner.dex app_process / QrProvisioner /data/local/tmp/qr.json
public class QrProvisioner {
    public static void main(String[] args) throws Exception {
        JSONObject json = new JSONObject(new String(Files.readAllBytes(Paths.get(args[0])), "UTF-8"));
        Intent intent = new Intent("android.app.action.PROVISION_MANAGED_DEVICE_FROM_TRUSTED_SOURCE");
        Iterator<String> keys = json.keys();
        while (keys.hasNext()) {
            String key = keys.next();
            Object value = json.get(key);
            if (value instanceof JSONObject) {
                JSONObject inner = (JSONObject) value;
                PersistableBundle bundle = new PersistableBundle();
                Iterator<String> innerKeys = inner.keys();
                while (innerKeys.hasNext()) {
                    String k = innerKeys.next();
                    bundle.putString(k, String.valueOf(inner.get(k)));
                }
                intent.putExtra(key, bundle);
            } else if (value instanceof Boolean) {
                intent.putExtra(key, (Boolean) value);
            } else if (key.endsWith("COMPONENT_NAME")) {
                intent.putExtra(key, ComponentName.unflattenFromString(String.valueOf(value)));
            } else {
                intent.putExtra(key, String.valueOf(value));
            }
        }
        // Android 14 ManagedProvisioning first tries to update the device management role holder from
        // Play services, which on the emulator fails ("Install is not supported": no real Play Store),
        // and without this extra provisioning then stops ("offline provisioning is not allowed").
        // Opt in with PROV_ALLOW_OFFLINE=1 (only needed with NO_ROLE_HOLDER=0); off by default, as on a real phone. A value in the QR wins.
        String offline = "android.app.extra.PROVISIONING_ALLOW_OFFLINE";
        if (!json.has(offline) && "1".equals(System.getenv("PROV_ALLOW_OFFLINE"))) {
            intent.putExtra(offline, true);
        }
        // An unencrypted /data (the noenc image) makes provisioning stop with "This device doesn't allow
        // encryption" unless the QR says to skip it; real QRs don't, so add it there (no-op on encrypted images).
        String crypto = (String) Class.forName("android.os.SystemProperties").getMethod("get", String.class).invoke(null, "ro.crypto.state");
        if (!"encrypted".equals(crypto) && !intent.hasExtra("android.app.extra.PROVISIONING_SKIP_ENCRYPTION")) {
            intent.putExtra("android.app.extra.PROVISIONING_SKIP_ENCRYPTION", true);
        }
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        Object am = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null);
        for (Method m : am.getClass().getMethods()) {
            if (!m.getName().equals("startActivityAsUser")) {
                continue;
            }
            Class<?>[] types = m.getParameterTypes();
            Object[] values = new Object[types.length];
            boolean packageSet = false;
            for (int i = 0; i < types.length; i++) {
                if (types[i] == Intent.class) {
                    values[i] = intent;
                } else if (types[i] == String.class && !packageSet) {
                    values[i] = "com.android.shell";
                    packageSet = true;
                } else if (types[i] == int.class) {
                    values[i] = 0;
                } else if (types[i] == boolean.class) {
                    values[i] = false;
                }
            }
            Object result = m.invoke(am, values);
            System.out.println("startActivityAsUser(" + types.length + " args) result=" + result + " extras=" + intent.getExtras().keySet());
            return;
        }
        System.out.println("startActivityAsUser not found");
    }
}
