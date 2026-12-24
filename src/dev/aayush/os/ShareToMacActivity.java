package dev.aayush.os;

import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.OpenableColumns;
import android.widget.Toast;

import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.util.ArrayList;

/**
 * AirDrop-style Android Share Sheet receiver ("⚡ Send to Mac").
 * Accepts single or multiple files (any MIME type) from any app and streams them to Mac ~/Downloads/PixelDrop.
 */
public class ShareToMacActivity extends Activity {

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Intent intent = getIntent();
        if (intent == null) {
            finish();
            return;
        }

        final ArrayList<Uri> uris = new ArrayList<>();
        String action = intent.getAction();
        if (Intent.ACTION_SEND.equals(action)) {
            Uri u = intent.getParcelableExtra(Intent.EXTRA_STREAM);
            if (u != null) uris.add(u);
        } else if (Intent.ACTION_SEND_MULTIPLE.equals(action)) {
            ArrayList<Uri> list = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
            if (list != null) uris.addAll(list);
        }

        if (uris.isEmpty()) {
            Toast.makeText(this, "No file to send to Mac", Toast.LENGTH_SHORT).show();
            finish();
            return;
        }

        Toast.makeText(this, "Sending " + uris.size() + " file(s) to Mac...", Toast.LENGTH_SHORT).show();
        new Thread(() -> {
            int okCount = 0;
            String lastErr = "";
            for (Uri u : uris) {
                try {
                    if (uploadUri(u)) okCount++;
                } catch (Exception e) {
                    lastErr = e.getMessage();
                }
            }
            final int sent = okCount;
            final String err = lastErr;
            runOnUiThread(() -> {
                if (sent == uris.size()) {
                    String msg = "Sent " + sent + " file(s) to Mac PixelDrop";
                    Toast.makeText(this, msg, Toast.LENGTH_LONG).show();
                    postTransferNotification("Aayush OS // Sent to Mac", msg);
                } else {
                    String msg = "Sent " + sent + "/" + uris.size() + " (" + err + ")";
                    Toast.makeText(this, msg, Toast.LENGTH_LONG).show();
                    postTransferNotification("Aayush OS // Transfer Partial", msg);
                }
            });
        }).start();
        finish();
    }

    private boolean uploadUri(Uri uri) throws Exception {
        String name = queryFilename(uri);
        long size = queryFileSize(uri);
        byte[] fallbackBytes = null;
        if (size <= 0) {
            try (InputStream is = getContentResolver().openInputStream(uri);
                 java.io.ByteArrayOutputStream bos = new java.io.ByteArrayOutputStream()) {
                if (is == null) throw new IllegalStateException("Cannot open file");
                byte[] buf = new byte[16384];
                int n;
                while ((n = is.read(buf)) != -1) {
                    bos.write(buf, 0, n);
                }
                fallbackBytes = bos.toByteArray();
                size = fallbackBytes.length;
            }
        }

        String token = MacCompanion.getAuthToken(this);
        String[] hosts = buildCandidateHosts();

        Exception lastEx = null;
        for (String host : hosts) {
            if (host == null || host.trim().isEmpty()) continue;
            try {
                URL url = new URL("http://" + host.trim() + ":8181/file/upload");
                HttpURLConnection conn = (HttpURLConnection) url.openConnection();
                conn.setRequestMethod("POST");
                conn.setConnectTimeout(2000);
                conn.setReadTimeout(30000);
                conn.setDoOutput(true);
                conn.setFixedLengthStreamingMode(size);
                conn.setRequestProperty("Content-Length", String.valueOf(size));
                conn.setRequestProperty("X-Aayush-Token", token);
                conn.setRequestProperty("X-Filename", URLEncoder.encode(name, "UTF-8"));
                conn.setRequestProperty("X-Dest-Folder", "PixelDrop");

                try (OutputStream os = conn.getOutputStream()) {
                    if (fallbackBytes != null) {
                        os.write(fallbackBytes);
                    } else {
                        try (InputStream is = getContentResolver().openInputStream(uri)) {
                            if (is == null) throw new IllegalStateException("Cannot open file");
                            byte[] buf = new byte[16384];
                            int n;
                            while ((n = is.read(buf)) != -1) {
                                os.write(buf, 0, n);
                            }
                        }
                    }
                    os.flush();
                }
                int code = conn.getResponseCode();
                conn.disconnect();
                if (code >= 200 && code < 300) return true;
                lastEx = new IllegalStateException("HTTP " + code);
            } catch (Exception e) {
                lastEx = e;
            }
        }
        if (lastEx != null) throw lastEx;
        return false;
    }

    private long queryFileSize(Uri uri) {
        try (Cursor c = getContentResolver().query(uri, null, null, null, null)) {
            if (c != null && c.moveToFirst()) {
                int idx = c.getColumnIndex(OpenableColumns.SIZE);
                if (idx >= 0 && !c.isNull(idx)) {
                    long s = c.getLong(idx);
                    if (s > 0) return s;
                }
            }
        } catch (Exception ignored) {
        }
        try (android.content.res.AssetFileDescriptor afd = getContentResolver().openAssetFileDescriptor(uri, "r")) {
            if (afd != null && afd.getLength() > 0) return afd.getLength();
        } catch (Exception ignored) {
        }
        return -1L;
    }

    private String[] buildCandidateHosts() {
        return new String[]{
                "127.0.0.1", // Instant USB ADB reverse tunnel
                MacCompanion.getMacHost(this),
                MacCompanion.getMacTailscaleHost(this)
        };
    }

    private String queryFilename(Uri uri) {
        String name = "pixel_share_" + System.currentTimeMillis();
        try (Cursor c = getContentResolver().query(uri, null, null, null, null)) {
            if (c != null && c.moveToFirst()) {
                int idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME);
                if (idx >= 0) {
                    String n = c.getString(idx);
                    if (n != null && !n.trim().isEmpty()) name = n;
                }
            }
        } catch (Exception ignored) {
        }
        return new java.io.File(name).getName();
    }

    private void postTransferNotification(String title, String body) {
        try {
            NotificationManager nm = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
            if (nm == null) return;
            String chId = "aayush_transfers";
            if (Build.VERSION.SDK_INT >= 26) {
                NotificationChannel ch = new NotificationChannel(chId, "Aayush OS File Transfers", NotificationManager.IMPORTANCE_DEFAULT);
                nm.createNotificationChannel(ch);
            }
            Notification.Builder b = (Build.VERSION.SDK_INT >= 26)
                    ? new Notification.Builder(this, chId)
                    : new Notification.Builder(this);
            b.setSmallIcon(R.drawable.ic_aayush_os)
                    .setContentTitle(title)
                    .setContentText(body)
                    .setAutoCancel(true);
            nm.notify((int) (System.currentTimeMillis() & 0x7FFF), b.build());
        } catch (Exception ignored) {
        }
    }
}
