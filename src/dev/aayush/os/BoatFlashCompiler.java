package dev.aayush.os;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.net.Uri;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;

/**
 * Watchface compiler & CRC-16/BUYPASS verifier for boAt Watch Flash (BGR565 Big-Endian).
 */
public final class BoatFlashCompiler {

    public static final int CLOCK_POS_UPPER = 0;
    public static final int CLOCK_POS_LOWER = 1;
    public static final int CLOCK_POS_TOP   = 2;

    private BoatFlashCompiler() {}

    /**
     * K6 Cloud Dial CRC-16/BUYPASS (poly=0x8005, init=0x0000, non-reflected) over bytes[16:].
     */
    public static int crc16Buypass(byte[] data, int offset) {
        int crc = 0x0000;
        for (int i = offset; i < data.length; i++) {
            crc ^= ((data[i] & 0xFF) << 8);
            for (int b = 0; b < 8; b++) {
                if ((crc & 0x8000) != 0) {
                    crc = ((crc << 1) ^ 0x8005) & 0xFFFF;
                } else {
                    crc = (crc << 1) & 0xFFFF;
                }
            }
        }
        return crc;
    }

    /**
     * Validates a sub=0x03 cloud dial .bin header CRC-16/BUYPASS against bytes[16:].
     */
    public static boolean verifyCloudDialBin(byte[] bin) {
        if (bin == null || bin.length < 32) return false;
        int expectedCrc = (bin[4] & 0xFF) | ((bin[5] & 0xFF) << 8);
        int actualCrc = crc16Buypass(bin, 16);
        return expectedCrc == actualCrc;
    }

    /**
     * Converts 0xAARRGGBB ARGB int into 16-bit BGR565 (FLASH LCD swaps Red and Blue channels!).
     */
    public static int argbToBgr565(int argb) {
        int r = (argb >> 16) & 0xFF;
        int g = (argb >> 8) & 0xFF;
        int b = argb & 0xFF;
        return ((b >> 3) << 11) | ((g >> 2) << 5) | (r >> 3);
    }

    /**
     * Builds a 115,210-byte static digital wallpaper binary (sub=0x02) from a user image URI.
     * Center-crops to 240x240 and encodes pixels in BGR565 Big-Endian.
     */
    public static byte[] buildDigitalWallpaperFromUri(Context ctx, Uri uri, int clockPos, int clockColorArgb) throws Exception {
        Bitmap src;
        try (InputStream is = ctx.getContentResolver().openInputStream(uri)) {
            if (is == null) throw new IllegalArgumentException("Cannot open image stream");
            src = BitmapFactory.decodeStream(is);
        }
        if (src == null) throw new IllegalArgumentException("Unsupported image format");

        int sw = src.getWidth();
        int sh = src.getHeight();
        int side = Math.min(sw, sh);
        int x0 = (sw - side) / 2;
        int y0 = (sh - side) / 2;
        Bitmap square = Bitmap.createBitmap(src, x0, y0, side, side);
        Bitmap scaled = Bitmap.createScaledBitmap(square, 240, 240, true);
        if (square != src) square.recycle();
        if (scaled != src) src.recycle();

        byte[] out = new byte[115210];
        int c565 = argbToBgr565(clockColorArgb);
        out[0] = 0x00;
        out[1] = 0x00; // above_widget
        out[2] = 0x00; // below_widget
        out[3] = (byte) ((c565 >> 8) & 0xFF);
        out[4] = (byte) (c565 & 0xFF);
        out[5] = (byte) (clockPos & 0xFF);
        out[6] = (byte) 0xF0;
        out[7] = 0x00;
        out[8] = (byte) 0xF0;
        out[9] = 0x00;

        int[] pixels = new int[240 * 240];
        scaled.getPixels(pixels, 0, 240, 0, 0, 240, 240);
        scaled.recycle();

        int idx = 10;
        for (int p : pixels) {
            int v = argbToBgr565(p);
            out[idx++] = (byte) ((v >> 8) & 0xFF);
            out[idx++] = (byte) (v & 0xFF);
        }
        return out;
    }

    public static byte[] readRawResource(Context ctx, int resId) throws Exception {
        try (InputStream is = ctx.getResources().openRawResource(resId);
             ByteArrayOutputStream bos = new ByteArrayOutputStream()) {
            byte[] buf = new byte[8192];
            int n;
            while ((n = is.read(buf)) != -1) {
                bos.write(buf, 0, n);
            }
            return bos.toByteArray();
        }
    }

    public static byte[] readUriBytes(Context ctx, Uri uri) throws Exception {
        try (InputStream is = ctx.getContentResolver().openInputStream(uri);
             ByteArrayOutputStream bos = new ByteArrayOutputStream()) {
            if (is == null) throw new IllegalArgumentException("Cannot open file stream");
            byte[] buf = new byte[8192];
            int n;
            while ((n = is.read(buf)) != -1) {
                bos.write(buf, 0, n);
            }
            return bos.toByteArray();
        }
    }
}
