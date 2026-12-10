import java.net.URL;
import javax.net.ssl.HttpsURLConnection;
import javax.net.ssl.SSLException;

/**
 * Run on the device with app_process: opens an HTTPS URL with Android's default trust manager
 * (system CA store plus user CAs). Prints TRUSTED and exits 0 when the TLS handshake succeeds,
 * UNTRUSTED and exits 1 when the server's certificate is not trusted, ERROR and exits 2 when the
 * connection fails for another reason.
 *   CLASSPATH=/data/local/tmp/tls.dex app_process / TlsCheck https://10.0.2.2:8443/
 */
public class TlsCheck {
    public static void main(String[] args) throws Exception {
        HttpsURLConnection c = (HttpsURLConnection) new URL(args[0]).openConnection();
        c.setConnectTimeout(15000);
        c.setReadTimeout(15000);
        try {
            c.connect();
            System.out.println("TRUSTED " + c.getCipherSuite());
            System.exit(0);
        } catch (SSLException e) {
            System.out.println("UNTRUSTED " + e);
            System.exit(1);
        } catch (Exception e) {
            // anything else (no route, connection refused) is not a trust answer
            System.out.println("ERROR " + e);
            System.exit(2);
        }
    }
}
