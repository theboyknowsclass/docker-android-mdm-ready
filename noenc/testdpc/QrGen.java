// QrGen <text-file> <out.png>: QR code (zxing) of the file's text, 4-module quiet zone, 8 px per module
import com.google.zxing.BarcodeFormat;
import com.google.zxing.EncodeHintType;
import com.google.zxing.common.BitMatrix;
import com.google.zxing.qrcode.QRCodeWriter;
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel;
import java.awt.image.BufferedImage;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.HashMap;
import java.util.Map;
import javax.imageio.ImageIO;

public class QrGen {
    public static void main(String[] a) throws Exception {
        String text = new String(Files.readAllBytes(new File(a[0]).toPath()), StandardCharsets.UTF_8);
        Map<EncodeHintType, Object> h = new HashMap<>();
        h.put(EncodeHintType.ERROR_CORRECTION, ErrorCorrectionLevel.M);
        h.put(EncodeHintType.CHARACTER_SET, "UTF-8");
        h.put(EncodeHintType.MARGIN, 4);
        BitMatrix m = new QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, h);
        int s = 8, w = m.getWidth() * s, ht = m.getHeight() * s;
        BufferedImage img = new BufferedImage(w, ht, BufferedImage.TYPE_INT_RGB);
        for (int y = 0; y < ht; y++)
            for (int x = 0; x < w; x++)
                img.setRGB(x, y, m.get(x / s, y / s) ? 0 : 0xFFFFFF);
        ImageIO.write(img, "png", new File(a[1]));
    }
}
