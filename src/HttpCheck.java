import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;

/**
 * Run on the device with app_process: downloads a URL over plain HTTP and prints how many bytes
 * arrived and how long it took. Exits 0 when the whole body arrived (Content-Length bytes, or at
 * least MIN bytes when given), 1 when it stalled or came up short, 2 when the connection failed.
 *   CLASSPATH=/data/local/tmp/http.dex app_process / HttpCheck http://es:8080/big.bin [MIN]
 */
public class HttpCheck {
    public static void main(String[] args) throws Exception {
        long min = args.length > 1 ? Long.parseLong(args[1]) : 1;
        long start = System.currentTimeMillis();
        long got = 0;
        long expected = -1;
        try {
            HttpURLConnection c = (HttpURLConnection) new URL(args[0]).openConnection();
            c.setConnectTimeout(15000);
            c.setReadTimeout(15000);
            int code = c.getResponseCode();
            expected = c.getContentLengthLong();
            try (InputStream in = c.getInputStream()) {
                byte[] buf = new byte[65536];
                int n;
                while ((n = in.read(buf)) > 0) {
                    got += n;
                }
            }
            long ms = System.currentTimeMillis() - start;
            boolean ok = code == 200 && got >= min && (expected < 0 || got == expected);
            System.out.println((ok ? "OK" : "SHORT") + " http=" + code + " bytes=" + got + " expected=" + expected + " ms=" + ms);
            System.exit(ok ? 0 : 1);
        } catch (Exception e) {
            long ms = System.currentTimeMillis() - start;
            System.out.println((got > 0 || expected >= 0 ? "STALLED " : "ERROR ") + e + " bytes=" + got + " expected=" + expected + " ms=" + ms);
            System.exit(got > 0 || expected >= 0 ? 1 : 2);
        }
    }
}
