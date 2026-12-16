package dev.mdmready.qrscan;

import android.app.Activity;
import android.content.Context;
import android.content.res.Configuration;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.graphics.SurfaceTexture;
import android.graphics.Typeface;
import android.hardware.Camera;
import android.os.Bundle;
import android.util.Base64;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.TextureView;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import com.google.zxing.Binarizer;
import com.google.zxing.BinaryBitmap;
import com.google.zxing.DecodeHintType;
import com.google.zxing.InvertedLuminanceSource;
import com.google.zxing.LuminanceSource;
import com.google.zxing.RGBLuminanceSource;
import com.google.zxing.PlanarYUVLuminanceSource;
import com.google.zxing.Result;
import com.google.zxing.common.GlobalHistogramBinarizer;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.qrcode.QRCodeReader;

import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.EnumMap;
import java.util.Map;

/**
 * Test-only QR scanner: reads frames from the back camera (the emulator's
 * virtual scene) and decodes the first QR code it sees with ZXing.
 * The decoded text goes to files/qr.txt and to logcat as QRSCAN RESULT:<base64>.
 * The screen looks like a phone's own scanner (it shows in e2e recordings): the camera picture at its
 * real aspect ratio, a viewfinder frame, a title and hint, and a "scanned" state. It has no animation,
 * so drawing never competes with decoding (both run on the main thread).
 */
public class ScanActivity extends Activity implements TextureView.SurfaceTextureListener, Camera.PreviewCallback {
    private static final String TAG = "QRSCAN";
    private static final double[] SCALES = {1.0, 0.75, 0.6, 0.9};
    private static final int BACKGROUND = 0xFF101214;
    private static final int GREEN = 0xFF34C759;
    private static final int RED = 0xFFFF6B6B;
    private Camera camera;
    private TextureView preview;
    private Viewfinder viewfinder;
    private TextView title;
    private TextView hint;
    private final QRCodeReader reader = new QRCodeReader();
    private final Map<DecodeHintType, Object> hints = new EnumMap<>(DecodeHintType.class);
    private int width;
    private int height;
    private int frames;
    private boolean done;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        // The manifest's configChanges keep this one instance through the config changes the emulator
        // sends soon after boot; a new instance would lose the "scanned" state (and delete qr.txt).
        Log.i(TAG, "created" + (state != null ? " (recreated)" : ""));
        hints.put(DecodeHintType.TRY_HARDER, Boolean.TRUE);
        hints.put(DecodeHintType.CHARACTER_SET, "UTF-8");
        getWindow().setStatusBarColor(BACKGROUND);
        getWindow().setNavigationBarColor(BACKGROUND);
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(BACKGROUND);
        preview = new TextureView(this);
        preview.setSurfaceTextureListener(this);
        viewfinder = new Viewfinder(this);
        root.addView(preview);
        root.addView(viewfinder);

        LinearLayout top = new LinearLayout(this);
        top.setOrientation(LinearLayout.VERTICAL);
        top.setGravity(Gravity.CENTER_HORIZONTAL);
        top.setPadding(dp(24), dp(40), dp(24), 0);
        title = text(24, Color.WHITE, Typeface.BOLD);
        title.setText("Scan QR code");
        hint = text(15, 0xFFB8BEC6, Typeface.NORMAL);
        hint.setText("Hold the QR code inside the frame");
        hint.setPadding(0, dp(8), 0, 0);
        top.addView(title);
        top.addView(hint);
        root.addView(top, new FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.TOP));
        setContentView(root);
        new File(getFilesDir(), "qr.txt").delete();
        new File(getFilesDir(), "frame.png").delete();
    }

    @Override
    public void onSurfaceTextureAvailable(SurfaceTexture texture, int w, int h) {
        try {
            camera = Camera.open(0);
            Camera.Parameters p = camera.getParameters();
            // The largest preview: a dense QR (version 20+, 100+ modules) needs every pixel it can get.
            Camera.Size best = p.getPreviewSize();
            StringBuilder sizes = new StringBuilder();
            for (Camera.Size s : p.getSupportedPreviewSizes()) {
                sizes.append(' ').append(s.width).append('x').append(s.height);
                if ((long) s.width * s.height > (long) best.width * best.height) {
                    best = s;
                }
            }
            Log.i(TAG, "preview sizes:" + sizes);
            p.setPreviewSize(best.width, best.height);
            camera.setParameters(p);
            width = best.width;
            height = best.height;
            Log.i(TAG, "camera open, preview " + width + "x" + height);
            fitPreview(w, h);
            camera.setPreviewTexture(texture);
            camera.setPreviewCallback(this);
            camera.startPreview();
        } catch (Exception e) {
            Log.e(TAG, "camera failed", e);
            title.setText("Camera not available");
            hint.setText(String.valueOf(e.getMessage()));
            hint.setTextColor(RED);
        }
    }

    @Override
    public void onPreviewFrame(byte[] data, Camera cam) {
        if (done) {
            return;
        }
        frames++;
        if (frames == 15 || frames % 150 == 0) {
            saveFrame(data);
        }
        try {
            // On dense QRs (version 20+) ZXing can misjudge the module size in the emulator's camera
            // picture and throw FormatException; a rescaled frame usually decodes. Tested on the laptop.
            Result r = null;
            for (double scale : SCALES) {
                LuminanceSource src = scaled(data, scale);
                r = decode(new HybridBinarizer(src));
                if (r == null && scale == 1.0) {
                    r = decode(new GlobalHistogramBinarizer(src));
                }
                if (r == null && scale == 1.0) {
                    // grey-on-black pictures: try the negative too
                    r = decode(new HybridBinarizer(new InvertedLuminanceSource(src)));
                }
                if (r != null) {
                    Log.i(TAG, "decoded at scale " + scale);
                    break;
                }
            }
            if (r == null) {
                if (frames % 30 == 0) {
                    Log.i(TAG, "no QR yet, frames=" + frames + " " + stats(data));
                }
                return;
            }
            done = true;
            saveFrame(data);
            String text = r.getText();
            byte[] bytes = text.getBytes(StandardCharsets.UTF_8);
            try (FileOutputStream out = new FileOutputStream(new File(getFilesDir(), "qr.txt"))) {
                out.write(bytes);
            }
            Log.i(TAG, "RESULT:" + Base64.encodeToString(bytes, Base64.NO_WRAP));
            Log.i(TAG, "QR after " + frames + " frames");
            title.setText("QR code scanned");
            hint.setText("Starting device set-up\u2026");
            viewfinder.setDone();
        } catch (Exception e) {
            Log.e(TAG, "frame " + frames + " failed", e);
        }
    }

    // The frame's luminance, scaled by `scale` (box average when shrinking).
    private LuminanceSource scaled(byte[] y, double scale) {
        if (scale == 1.0) {
            return new PlanarYUVLuminanceSource(y, width, height, 0, 0, width, height, false);
        }
        int w = (int) (width * scale), h = (int) (height * scale);
        int[] px = new int[w * h];
        for (int j = 0; j < h; j++) {
            int y0 = (int) (j / scale), y1 = Math.max(y0 + 1, Math.min(height, (int) ((j + 1) / scale)));
            for (int i = 0; i < w; i++) {
                int x0 = (int) (i / scale), x1 = Math.max(x0 + 1, Math.min(width, (int) ((i + 1) / scale)));
                int sum = 0, n = 0;
                for (int yy = y0; yy < y1; yy++) {
                    for (int xx = x0; xx < x1; xx++) {
                        sum += y[yy * width + xx] & 0xff;
                        n++;
                    }
                }
                int v = sum / n;
                px[j * w + i] = 0xff000000 | (v << 16) | (v << 8) | v;
            }
        }
        return new RGBLuminanceSource(w, h, px);
    }

    private Result decode(Binarizer b) {
        try {
            return reader.decode(new BinaryBitmap(b), hints);
        } catch (Exception e) {
            return null;
        } finally {
            reader.reset();
        }
    }

    // Luminance range of the frame: a washed-out camera picture shows up as a narrow range.
    private String stats(byte[] y) {
        int min = 255, max = 0;
        long sum = 0;
        int n = width * height;
        for (int i = 0; i < n; i += 7) {
            int v = y[i] & 0xff;
            min = Math.min(min, v);
            max = Math.max(max, v);
            sum += v;
        }
        return "luma min=" + min + " max=" + max + " mean=" + (sum * 7 / n);
    }

    // What the camera delivers, as a grey PNG in files/frame.png (pulled by emu.sh for debugging).
    private void saveFrame(byte[] y) {
        try {
            int[] px = new int[width * height];
            for (int i = 0; i < px.length; i++) {
                int v = y[i] & 0xff;
                px[i] = 0xff000000 | (v << 16) | (v << 8) | v;
            }
            Bitmap bm = Bitmap.createBitmap(px, width, height, Bitmap.Config.ARGB_8888);
            try (FileOutputStream out = new FileOutputStream(new File(getFilesDir(), "frame.png"))) {
                bm.compress(Bitmap.CompressFormat.PNG, 100, out);
            }
            bm.recycle();
            Log.i(TAG, "frame " + frames + " saved, " + stats(y));
        } catch (Exception e) {
            Log.e(TAG, "frame save failed", e);
        }
    }

    @Override
    protected void onPause() {
        super.onPause();
        if (camera != null) {
            camera.setPreviewCallback(null);
            camera.stopPreview();
            camera.release();
            camera = null;
        }
    }

    @Override
    public void onConfigurationChanged(Configuration c) {
        super.onConfigurationChanged(c);
        Log.i(TAG, "configuration changed, kept the activity: " + c);
    }

    @Override
    public void onSurfaceTextureSizeChanged(SurfaceTexture t, int w, int h) {
        fitPreview(w, h);
    }

    // The camera picture at its own aspect ratio, centred in the view (a TextureView stretches it to
    // fill by default, which made the QR look tall and thin); the viewfinder sits on the same picture.
    private void fitPreview(int viewW, int viewH) {
        if (width == 0 || height == 0 || viewW == 0 || viewH == 0) {
            return;
        }
        float scale = Math.min((float) viewW / width, (float) viewH / height);
        float shownW = width * scale, shownH = height * scale;
        Matrix m = new Matrix();
        m.setScale(shownW / viewW, shownH / viewH, viewW / 2f, viewH / 2f);
        preview.setTransform(m);
        float left = (viewW - shownW) / 2, top = (viewH - shownH) / 2;
        viewfinder.setPicture(new RectF(left, top, left + shownW, top + shownH));
    }

    private int dp(float v) {
        return Math.round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics()));
    }

    private TextView text(float sp, int colour, int style) {
        TextView t = new TextView(this);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        t.setTextColor(colour);
        t.setTypeface(Typeface.create("sans-serif", style));
        t.setGravity(Gravity.CENTER_HORIZONTAL);
        return t;
    }

    /** Dims everything but a square frame on the camera picture; corner marks turn green with a tick when scanned. */
    private static final class Viewfinder extends View {
        private final Paint scrim = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint corners = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint tick = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path path = new Path();
        private final RectF frame = new RectF();
        private final float density;
        private RectF picture;
        private boolean done;

        Viewfinder(Context c) {
            super(c);
            density = c.getResources().getDisplayMetrics().density;
            scrim.setColor(0x99000000);
            corners.setStyle(Paint.Style.STROKE);
            corners.setStrokeWidth(4 * density);
            corners.setStrokeCap(Paint.Cap.ROUND);
            corners.setStrokeJoin(Paint.Join.ROUND);
            corners.setColor(Color.WHITE);
            fill.setColor(GREEN);
            tick.setStyle(Paint.Style.STROKE);
            tick.setStrokeWidth(6 * density);
            tick.setStrokeCap(Paint.Cap.ROUND);
            tick.setStrokeJoin(Paint.Join.ROUND);
            tick.setColor(Color.WHITE);
        }

        void setPicture(RectF r) {
            picture = r;
            invalidate();
        }

        void setDone() {
            done = true;
            corners.setColor(GREEN);
            invalidate();
        }

        @Override
        protected void onDraw(Canvas c) {
            int w = getWidth(), h = getHeight();
            // Before the camera opens: a centred frame, so the screen never shows without one.
            RectF p = picture != null ? picture : new RectF(0, 0, w, h);
            float side = Math.min(p.width(), p.height()) * 0.92f;
            frame.set(p.centerX() - side / 2, p.centerY() - side / 2, p.centerX() + side / 2, p.centerY() + side / 2);
            float radius = 20 * density;

            path.reset();
            path.setFillType(Path.FillType.EVEN_ODD);
            path.addRect(0, 0, w, h, Path.Direction.CW);
            path.addRoundRect(frame, radius, radius, Path.Direction.CW);
            c.drawPath(path, scrim);

            float len = side * 0.16f;
            float l = frame.left, t = frame.top, r = frame.right, b = frame.bottom, d = radius * 2;
            path.reset();
            path.moveTo(l, t + len);
            path.arcTo(l, t, l + d, t + d, 180, 90, false);
            path.lineTo(l + len, t);
            path.moveTo(r - len, t);
            path.arcTo(r - d, t, r, t + d, 270, 90, false);
            path.lineTo(r, t + len);
            path.moveTo(r, b - len);
            path.arcTo(r - d, b - d, r, b, 0, 90, false);
            path.lineTo(r - len, b);
            path.moveTo(l + len, b);
            path.arcTo(l, b - d, l + d, b, 90, 90, false);
            path.lineTo(l, b - len);
            c.drawPath(path, corners);

            if (done) {
                float cx = frame.centerX(), cy = frame.centerY(), cr = 36 * density;
                c.drawCircle(cx, cy, cr, fill);
                path.reset();
                path.moveTo(cx - cr * 0.42f, cy + cr * 0.02f);
                path.lineTo(cx - cr * 0.12f, cy + cr * 0.32f);
                path.lineTo(cx + cr * 0.44f, cy - cr * 0.28f);
                c.drawPath(path, tick);
            }
        }
    }

    @Override
    public boolean onSurfaceTextureDestroyed(SurfaceTexture t) {
        return true;
    }

    @Override
    public void onSurfaceTextureUpdated(SurfaceTexture t) {
    }
}
