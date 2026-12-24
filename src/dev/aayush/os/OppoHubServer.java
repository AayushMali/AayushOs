package dev.aayush.os;

import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.BatteryManager;
import android.os.Build;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Date;
import java.util.Deque;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Aayush OS Unified Hub Relay (:8184) — designed to run on Oppo A53 (or Pixel 7).
 * Works over Portable Wi-Fi Hotspot (192.168.43.1), Home/Office Wi-Fi, or Tailscale.
 * Serves a zero-install Web Dashboard for Windows & MacBook plus JSON APIs for Pixel 7.
 */
public final class OppoHubServer {

    public static final int PORT = 8184;
    private static final String PREF_HUB = "aayush_oppo_hub";
    private static final String KEY_HUB_ENABLED = "hub_enabled";

    private static final AtomicBoolean running = new AtomicBoolean(false);
    private static ServerSocket serverSocket;
    private static final ExecutorService pool = Executors.newFixedThreadPool(6);
    private static final Deque<String> logs = new ArrayDeque<>();
    private static final SimpleDateFormat TIME_FMT = new SimpleDateFormat("HH:mm:ss", Locale.US);

    private static volatile String sharedClipboard = "";
    private static volatile String sharedClipboardSource = "none";
    private static volatile long sharedClipboardTs = 0L;

    private OppoHubServer() {}

    public static boolean isHubEnabled(Context ctx) {
        return ctx.getSharedPreferences(PREF_HUB, Context.MODE_PRIVATE).getBoolean(KEY_HUB_ENABLED, false);
    }

    public static void setHubEnabled(Context ctx, boolean enabled) {
        ctx.getSharedPreferences(PREF_HUB, Context.MODE_PRIVATE).edit().putBoolean(KEY_HUB_ENABLED, enabled).apply();
        if (enabled) start(ctx);
        else stop();
    }

    public static boolean isRunning() {
        return running.get();
    }

    public static synchronized void addLog(String msg) {
        String line = TIME_FMT.format(new Date()) + " • " + msg;
        if (logs.size() >= 18) logs.removeFirst();
        logs.addLast(line);
    }

    public static synchronized List<String> getLogs() {
        return new ArrayList<>(logs);
    }

    public static List<String> getLocalIpv4Addresses() {
        List<String> out = new ArrayList<>();
        try {
            for (NetworkInterface nif : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                if (!nif.isUp() || nif.isLoopback()) continue;
                for (InetAddress addr : Collections.list(nif.getInetAddresses())) {
                    if (addr instanceof Inet4Address && !addr.isLoopbackAddress()) {
                        out.add(addr.getHostAddress());
                    }
                }
            }
        } catch (Exception ignored) {
        }
        return out;
    }

    public static synchronized void start(final Context ctx) {
        if (running.get()) return;
        final Context appCtx = ctx.getApplicationContext();
        running.set(true);
        addLog("Starting Hub on :" + PORT + " (" + Build.MODEL + ")");
        new Thread(() -> {
            try {
                serverSocket = new ServerSocket();
                serverSocket.setReuseAddress(true);
                serverSocket.bind(new java.net.InetSocketAddress(PORT));
                addLog("Hub listening on " + getLocalIpv4Addresses());
                while (running.get()) {
                    Socket sock = serverSocket.accept();
                    pool.execute(() -> handleClient(appCtx, sock));
                }
            } catch (Exception e) {
                if (running.get()) addLog("Hub error: " + e.getMessage());
            } finally {
                running.set(false);
            }
        }, "OppoHubServer").start();
    }

    public static synchronized void stop() {
        running.set(false);
        addLog("Hub stopped.");
        if (serverSocket != null) {
            try {
                serverSocket.close();
            } catch (Exception ignored) {
            }
            serverSocket = null;
        }
    }

    private static void handleClient(Context ctx, Socket sock) {
        try (Socket s = sock) {
            BufferedReader reader = new BufferedReader(new InputStreamReader(s.getInputStream(), StandardCharsets.UTF_8));
            String reqLine = reader.readLine();
            if (reqLine == null || reqLine.isEmpty()) return;
            String[] parts = reqLine.split(" ");
            String method = parts.length > 0 ? parts[0] : "GET";
            String path = parts.length > 1 ? parts[1] : "/";

            int contentLength = 0;
            String hdr;
            String reqToken = "";
            while ((hdr = reader.readLine()) != null && !hdr.isEmpty()) {
                String low = hdr.toLowerCase(Locale.US);
                if (low.startsWith("content-length:")) {
                    try {
                        contentLength = Math.max(0, Integer.parseInt(hdr.substring(15).trim()));
                    } catch (NumberFormatException ignored) {
                        contentLength = 0;
                    }
                } else if (low.startsWith("x-aayush-token:")) {
                    reqToken = hdr.substring(15).trim();
                }
            }

            String body = "";
            if (contentLength > 0 && contentLength < 512 * 1024) {
                char[] buf = new char[contentLength];
                int read = 0;
                while (read < contentLength) {
                    int n = reader.read(buf, read, contentLength - read);
                    if (n == -1) break;
                    read += n;
                }
                body = new String(buf, 0, read);
            }

            String peer = s.getInetAddress() != null ? s.getInetAddress().getHostAddress() : "peer";
            String expectedToken = MacCompanion.getAuthToken(ctx);
            boolean isApi = path.startsWith("/hub/");
            if (isApi && !expectedToken.isEmpty() && !expectedToken.equals(reqToken)) {
                sendHttp(s.getOutputStream(), 401, "application/json", "{\"ok\":false,\"error\":\"Unauthorized\"}");
                return;
            }
            if ("GET".equals(method) && ("/".equals(path) || "/dashboard".equals(path))) {
                sendHttp(s.getOutputStream(), 200, "text/html; charset=utf-8", HUB_HTML);
            } else if ("GET".equals(method) && "/hub/status".equals(path)) {
                JSONObject obj = buildStatusJson(ctx);
                sendHttp(s.getOutputStream(), 200, "application/json", obj.toString());
            } else if ("GET".equals(method) && "/hub/clipboard".equals(path)) {
                JSONObject obj = new JSONObject();
                obj.put("ok", true);
                obj.put("text", sharedClipboard);
                obj.put("source", sharedClipboardSource);
                obj.put("ts", sharedClipboardTs);
                sendHttp(s.getOutputStream(), 200, "application/json", obj.toString());
            } else if ("POST".equals(method) && "/hub/clipboard".equals(path)) {
                JSONObject req = body.isEmpty() ? new JSONObject() : new JSONObject(body);
                sharedClipboard = req.optString("text", "");
                sharedClipboardSource = req.optString("source", peer);
                sharedClipboardTs = System.currentTimeMillis();
                addLog("Clipboard updated by " + sharedClipboardSource + " (" + sharedClipboard.length() + " chars)");
                JSONObject obj = new JSONObject();
                obj.put("ok", true);
                obj.put("length", sharedClipboard.length());
                sendHttp(s.getOutputStream(), 200, "application/json", obj.toString());
            } else {
                sendHttp(s.getOutputStream(), 404, "application/json", "{\"ok\":false,\"error\":\"Not found\"}");
            }
        } catch (Exception ignored) {
        }
    }

    private static JSONObject buildStatusJson(Context ctx) throws Exception {
        Intent bat = ctx.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        int lvl = bat != null ? bat.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) : -1;
        JSONObject obj = new JSONObject();
        obj.put("ok", true);
        obj.put("hub_device", Build.MODEL);
        obj.put("battery", lvl);
        obj.put("ips", new JSONArray(getLocalIpv4Addresses()));
        obj.put("clipboard", sharedClipboard);
        obj.put("clipboard_source", sharedClipboardSource);
        obj.put("logs", new JSONArray(getLogs()));
        return obj;
    }

    private static void sendHttp(OutputStream out, int code, String contentType, String body) throws Exception {
        byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
        String hdr = "HTTP/1.1 " + code + " OK\r\n"
                + "Content-Type: " + contentType + "\r\n"
                + "Content-Length: " + bytes.length + "\r\n"
                + "X-Content-Type-Options: nosniff\r\n"
                + "Connection: close\r\n\r\n";
        out.write(hdr.getBytes(StandardCharsets.US_ASCII));
        out.write(bytes);
        out.flush();
    }

    private static final String HUB_HTML = "<!DOCTYPE html><html><head><meta charset='utf-8'/>"
            + "<title>Aayush OS // Oppo Hub</title><style>"
            + "body{margin:0;padding:24px;background:#0a0a0a;color:#f5f5f5;font-family:monospace}"
            + ".card{background:#141414;border:1px solid #2b2b2b;border-radius:14px;padding:16px;margin-bottom:14px}"
            + "h2{color:#ff8000;font-size:13px;letter-spacing:1.3px;margin:0 0 10px 0}"
            + "textarea{width:100%;background:#090909;color:#fff;border:1px solid #333;border-radius:8px;padding:10px;font-family:monospace}"
            + "button{background:#ff8000;color:#0a0a0a;border:0;border-radius:999px;padding:8px 14px;font-weight:700;cursor:pointer;margin-top:8px;margin-right:8px}"
            + "button.sec{background:#1f1f1f;color:#fff;border:1px solid #333}"
            + "pre{font-size:12px;color:#b3b3b3;white-space:pre-wrap}</style></head><body>"
            + "<div class='card'><h2>AAYUSH OS // OPPO A53 UNIFIED HUB (:8184)</h2>"
            + "<pre id='st'>Loading hub status...</pre></div>"
            + "<div class='card'><h2>SHARED CLIPBOARD RELAY (WINDOWS • MAC • PIXEL • OPPO)</h2>"
            + "<textarea id='clip' rows='4' placeholder='Paste text/code to share across all devices...'></textarea><br/>"
            + "<button onclick='pushClip()'>PUSH TO HUB</button>"
            + "<button class='sec' onclick='pullClip()'>PULL FROM HUB</button></div>"
            + "<div class='card'><h2>LIVE HUB LOGS</h2><pre id='logs'></pre></div>"
            + "<script>async function refresh(){const r=await fetch('/hub/status');const j=await r.json();"
            + "document.getElementById('st').textContent='HUB: '+j.hub_device+' • BATTERY: '+j.battery+'% • IPs: '+j.ips.join(', ');"
            + "document.getElementById('logs').textContent=(j.logs||[]).join('\\n');}"
            + "async function pullClip(){const r=await fetch('/hub/clipboard');const j=await r.json();"
            + "document.getElementById('clip').value=j.text||'';}"
            + "async function pushClip(){await fetch('/hub/clipboard',{method:'POST',body:JSON.stringify({text:document.getElementById('clip').value,source:'Browser'})});refresh();}"
            + "setInterval(refresh,2000);refresh();</script></body></html>";
}
