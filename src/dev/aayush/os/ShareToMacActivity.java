package dev.aayush.os;

import android.app.Activity;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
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
                    Toast.makeText(this, "Sent " + sent + " file(s) to Mac PixelDrop!", Toast.LENGTH_LONG).show();
                } else {
                    Toast.makeText(this, "Sent " + sent + "/" + uris.size() + " (" + err + ")", Toast.LENGTH_LONG).show();
                }
            });
        }).start();
        finish();
    }

    private boolean uploadUri(Uri uri) throws Exception {
        String name = queryFilename(uri);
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
                conn.setChunkedStreamingMode(16384);
                conn.setRequestProperty("X-Aayush-Token", token);
                conn.setRequestProperty("X-Filename", URLEncoder.encode(name, "UTF-8"));
                conn.setRequestProperty("X-Dest-Folder", "PixelDrop");

                try (InputStream is = getContentResolver().openInputStream(uri);
                     OutputStream os = conn.getOutputStream()) {
                    if (is == null) throw new IllegalStateException("Cannot open file");
                    byte[] buf = new byte[16384];
                    int n;
                    while ((n = is.read(buf)) != -1) {
                        os.write(buf, 0, n);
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
        return name;
    }
}
