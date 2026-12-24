package dev.aayush.os;

import android.annotation.SuppressLint;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothServerSocket;
import android.bluetooth.BluetoothSocket;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.BatteryManager;
import android.os.Handler;
import android.os.Looper;

import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.io.PrintWriter;
import java.nio.charset.StandardCharsets;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Direct Bluetooth Classic RFCOMM (SPP) bridge between Pixel 7 and paired MacBook Air M4.
 * Zero Wi-Fi / router dependency — strictly point-to-point between paired devices.
 */
@SuppressLint("MissingPermission")
public final class BluetoothBridgeServer {

    public static final String SERVICE_NAME = "AayushOS_BT";
    public static final UUID SERVICE_UUID = UUID.fromString("8181aa00-5050-4000-8000-00805f9b34fb");

    private static volatile BluetoothBridgeServer instance;

    public static BluetoothBridgeServer getInstance(Context ctx) {
        if (instance == null) {
            synchronized (BluetoothBridgeServer.class) {
                if (instance == null) {
                    instance = new BluetoothBridgeServer(ctx.getApplicationContext());
                }
            }
        }
        return instance;
    }

    private final Context appCtx;
    private final AtomicBoolean running = new AtomicBoolean(false);
    private BluetoothServerSocket serverSocket;
    private Thread acceptThread;
    private volatile String lastPeerName = "None";

    private BluetoothBridgeServer(Context ctx) {
        this.appCtx = ctx;
    }

    public boolean isRunning() {
        return running.get();
    }

    public String getLastPeerName() {
        return lastPeerName;
    }

    public void start() {
        if (!BoatFlashManager.hasBlePermissions(appCtx)) return;
        BluetoothManager bm = (BluetoothManager) appCtx.getSystemService(Context.BLUETOOTH_SERVICE);
        BluetoothAdapter adapter = bm != null ? bm.getAdapter() : null;
        if (adapter == null || !adapter.isEnabled()) return;
        if (!running.compareAndSet(false, true)) return;

        acceptThread = new Thread(() -> {
            while (running.get()) {
                try {
                    serverSocket = adapter.listenUsingRfcommWithServiceRecord(SERVICE_NAME, SERVICE_UUID);
                    while (running.get()) {
                        BluetoothSocket sock = serverSocket.accept();
                        if (sock != null) {
                            lastPeerName = sock.getRemoteDevice() != null && sock.getRemoteDevice().getName() != null
                                    ? sock.getRemoteDevice().getName()
                                    : "Mac";
                            handleClient(sock);
                        }
                    }
                } catch (Exception e) {
                    try {
                        Thread.sleep(2000);
                    } catch (InterruptedException ignored) {
                        break;
                    }
                } finally {
                    closeQuietly(serverSocket);
                }
            }
        }, "AayushBTServer");
        acceptThread.setDaemon(true);
        acceptThread.start();
    }

    public void stop() {
        running.set(false);
        closeQuietly(serverSocket);
    }

    private void handleClient(BluetoothSocket sock) {
        new Thread(() -> {
            try (BluetoothSocket s = sock;
                 BufferedReader reader = new BufferedReader(new InputStreamReader(s.getInputStream(), StandardCharsets.UTF_8));
                 PrintWriter writer = new PrintWriter(new OutputStreamWriter(s.getOutputStream(), StandardCharsets.UTF_8), true)) {
                String line;
                while ((line = reader.readLine()) != null) {
                    String resp = processCommand(line.trim());
                    writer.println(resp);
                    writer.flush();
                }
            } catch (Exception ignored) {
            }
        }, "AayushBTClient").start();
    }

    private String processCommand(String raw) {
        try {
            JSONObject req = raw.isEmpty() ? new JSONObject() : new JSONObject(raw);
            String cmd = req.optString("cmd", "STATUS").toUpperCase();
            JSONObject res = new JSONObject();
            res.put("ok", true);
            res.put("cmd", cmd);

            switch (cmd) {
                case "PING":
                    res.put("device", "Pixel 7 Panther");
                    break;
                case "STATUS":
                    fillStatus(res);
                    break;
                case "CLIP_GET": {
                    final String[] clipOut = {""};
                    runOnMainSync(() -> {
                        ClipboardManager cm = (ClipboardManager) appCtx.getSystemService(Context.CLIPBOARD_SERVICE);
                        if (cm != null && cm.hasPrimaryClip() && cm.getPrimaryClip().getItemCount() > 0) {
                            CharSequence cs = cm.getPrimaryClip().getItemAt(0).coerceToText(appCtx);
                            if (cs != null) clipOut[0] = cs.toString();
                        }
                    });
                    res.put("text", clipOut[0]);
                    break;
                }
                case "CLIP_SET": {
                    String text = req.optString("text", "");
                    runOnMainSync(() -> {
                        ClipboardManager cm = (ClipboardManager) appCtx.getSystemService(Context.CLIPBOARD_SERVICE);
                        if (cm != null) {
                            cm.setPrimaryClip(ClipData.newPlainText("AayushOS_BT", text));
                        }
                    });
                    res.put("output", "Clipboard updated on Pixel 7 via Bluetooth");
                    break;
                }
                case "LOCK":
                    res.put("output", "Lock requested");
                    break;
                case "RING":
                    res.put("output", "Pixel pinged via Bluetooth");
                    break;
                default:
                    res.put("ok", false);
                    res.put("error", "Unknown command: " + cmd);
            }
            return res.toString();
        } catch (Exception e) {
            return "{\"ok\":false,\"error\":\"" + e.getMessage() + "\"}";
        }
    }

    private void fillStatus(JSONObject res) throws Exception {
        Intent bat = appCtx.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        int level = bat != null ? bat.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) : -1;
        int scale = bat != null ? bat.getIntExtra(BatteryManager.EXTRA_SCALE, 100) : 100;
        int pct = (level >= 0 && scale > 0) ? (level * 100) / scale : -1;
        int tempTenths = bat != null ? bat.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) : 0;

        res.put("device", "Pixel 7 Panther");
        res.put("battery", pct);
        res.put("temp_c", tempTenths / 10.0);
        res.put("transport", "BLUETOOTH RFCOMM");
    }

    private void runOnMainSync(Runnable r) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            r.run();
            return;
        }
        final Object lock = new Object();
        final boolean[] done = {false};
        new Handler(Looper.getMainLooper()).post(() -> {
            try {
                r.run();
            } finally {
                synchronized (lock) {
                    done[0] = true;
                    lock.notifyAll();
                }
            }
        });
        synchronized (lock) {
            long end = System.currentTimeMillis() + 1500;
            while (!done[0] && System.currentTimeMillis() < end) {
                try {
                    lock.wait(200);
                } catch (InterruptedException ignored) {
                    break;
                }
            }
        }
    }

    private static void closeQuietly(BluetoothServerSocket s) {
        if (s != null) {
            try {
                s.close();
            } catch (Exception ignored) {
            }
        }
    }
}
