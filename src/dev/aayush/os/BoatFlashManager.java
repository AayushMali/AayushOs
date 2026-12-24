package dev.aayush.os;

import android.annotation.SuppressLint;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanResult;
import android.bluetooth.le.ScanSettings;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;
import java.util.Locale;
import java.util.TimeZone;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Native Android BLE controller for boAt Watch Flash ("FLASH", Kewo/Coolwear K6 protocol).
 * Replaces the resource-heavy boAt Wearables app with zero-overhead on-demand BLE.
 */
@SuppressLint("MissingPermission")
public final class BoatFlashManager {

    public static final String TARGET_NAME = "FLASH";
    public static final String TARGET_MAC = "08:7C:85:06:37:E6";

    public static final UUID SERVICE_UUID = UUID.fromString("0000f618-0000-1000-8000-00805f9b34fb");
    public static final UUID WRITE_UUID   = UUID.fromString("0000b002-0000-1000-8000-00805f9b34fb");
    public static final UUID NOTIFY_UUID  = UUID.fromString("0000b001-0000-1000-8000-00805f9b34fb");
    public static final UUID CCCD_UUID    = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");

    private static final int DEV_TYPE = 0xBD;

    public interface Listener {
        void onStateChanged(WatchState state);
        void onLog(String line);
    }

    public interface ProgressCallback {
        void onProgress(int percent, int bytesSent, int totalBytes);
    }

    public static final class WatchState {
        public boolean connected;
        public boolean scanning;
        public boolean flashing;
        public String statusText = "DISCONNECTED";
        public String deviceName = TARGET_NAME;
        public String deviceAddress = TARGET_MAC;
        public int mtu = 23;
        public int batteryPercent = -1;
        public String firmwareVersion = "--";
        public int activeSlot = -1;
        public int activeCrc16 = -1;
    }

    private static volatile BoatFlashManager instance;

    public static BoatFlashManager getInstance(Context ctx) {
        if (instance == null) {
            synchronized (BoatFlashManager.class) {
                if (instance == null) {
                    instance = new BoatFlashManager(ctx.getApplicationContext());
                }
            }
        }
        return instance;
    }

    private final Context appCtx;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final ExecutorService ioExec = Executors.newSingleThreadExecutor();
    private final ExecutorService ackExec = Executors.newSingleThreadExecutor();
    private final WatchState state = new WatchState();
    private volatile Listener listener;

    private BluetoothGatt gatt;
    private BluetoothGattCharacteristic writeChar;
    private BluetoothGattCharacteristic notifyChar;
    private BluetoothLeScanner scanner;
    private ScanCallback activeScanCallback;
    private final AtomicBoolean ready = new AtomicBoolean(false);
    private final AtomicBoolean autoReconnect = new AtomicBoolean(false);
    private int seqCounter = 0;

    // Synchronization for GATT writes and K6 frame ACKs/replies
    private final Object writeLock = new Object();
    private volatile CountDownLatch gattWriteLatch;
    private final ConcurrentHashMap<Integer, CountDownLatch> ackLatches = new ConcurrentHashMap<>();
    private final ConcurrentHashMap<Integer, CountDownLatch> replyLatches = new ConcurrentHashMap<>();
    private final ConcurrentHashMap<Integer, byte[]> replyPayloads = new ConcurrentHashMap<>();

    // Multi-page reassembly state
    private int pDevType, pPages, pSeq, pDataType, pPlen, pLastPage;
    private byte[] pBuf;
    private int pBufLen;

    private BoatFlashManager(Context ctx) {
        this.appCtx = ctx;
    }

    public void setListener(Listener l) {
        this.listener = l;
        notifyState();
    }

    public WatchState getState() {
        return state;
    }

    public static boolean hasBlePermissions(Context ctx) {
        if (Build.VERSION.SDK_INT >= 31) {
            return ctx.checkSelfPermission(android.Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED
                    && ctx.checkSelfPermission(android.Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED;
        }
        return true;
    }

    private void log(String msg) {
        mainHandler.post(() -> {
            if (listener != null) listener.onLog(msg);
        });
    }

    private void notifyState() {
        mainHandler.post(() -> {
            if (listener != null) listener.onStateChanged(state);
        });
    }

    public void scanAndConnect() {
        autoReconnect.set(true);
        if (!hasBlePermissions(appCtx)) {
            state.statusText = "BLE PERMISSION NEEDED";
            notifyState();
            log("Missing BLUETOOTH_SCAN / BLUETOOTH_CONNECT permission.");
            return;
        }
        BluetoothManager bm = (BluetoothManager) appCtx.getSystemService(Context.BLUETOOTH_SERVICE);
        BluetoothAdapter adapter = bm != null ? bm.getAdapter() : null;
        if (adapter == null || !adapter.isEnabled()) {
            state.statusText = "BLUETOOTH OFF";
            notifyState();
            log("Enable Bluetooth on Pixel 7 first.");
            return;
        }
        if (state.connected && ready.get()) {
            refreshTelemetry();
            return;
        }
        disconnectInternal(false);

        scanner = adapter.getBluetoothLeScanner();
        if (scanner == null) {
            state.statusText = "BLE SCANNER UNAVAILABLE";
            notifyState();
            return;
        }

        state.scanning = true;
        state.statusText = "SCANNING FOR FLASH...";
        notifyState();
        log("Scanning for boAt Watch Flash (disconnect phone/boAt app if already paired)...");

        final AtomicBoolean found = new AtomicBoolean(false);
        activeScanCallback = new ScanCallback() {
            @Override
            public void onScanResult(int callbackType, ScanResult result) {
                BluetoothDevice dev = result.getDevice();
                if (dev == null) return;
                String name = dev.getName();
                String addr = dev.getAddress();
                boolean matchName = TARGET_NAME.equalsIgnoreCase(name);
                boolean matchMac = TARGET_MAC.equalsIgnoreCase(addr);
                boolean matchSvc = result.getScanRecord() != null
                        && result.getScanRecord().getServiceUuids() != null
                        && result.getScanRecord().getServiceUuids().stream()
                        .anyMatch(p -> SERVICE_UUID.equals(p.getUuid()));
                if ((matchName || matchMac || matchSvc) && found.compareAndSet(false, true)) {
                    stopScanInternal();
                    state.deviceName = name != null ? name : TARGET_NAME;
                    state.deviceAddress = addr != null ? addr : TARGET_MAC;
                    connectGattDevice(dev);
                }
            }

            @Override
            public void onScanFailed(int errorCode) {
                state.scanning = false;
                state.statusText = "SCAN FAILED (" + errorCode + ")";
                notifyState();
                log("BLE scan failed with code " + errorCode);
            }
        };

        ScanSettings settings = new ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                .build();
        scanner.startScan(null, settings, activeScanCallback);

        mainHandler.postDelayed(() -> {
            if (state.scanning && !found.get()) {
                stopScanInternal();
                // Direct MAC fallback in case advertising was missed
                try {
                    BluetoothDevice direct = adapter.getRemoteDevice(TARGET_MAC);
                    if (direct != null) {
                        log("Scan timeout; attempting direct GATT connect to " + TARGET_MAC);
                        connectGattDevice(direct);
                        return;
                    }
                } catch (Exception ignored) {
                }
                state.statusText = "FLASH NOT FOUND";
                notifyState();
                log("FLASH not found. Wake watch screen and ensure boAt Wearables app is closed.");
            }
        }, 9000);
    }

    private void stopScanInternal() {
        state.scanning = false;
        if (scanner != null && activeScanCallback != null) {
            try {
                scanner.stopScan(activeScanCallback);
            } catch (Exception ignored) {
            }
            activeScanCallback = null;
        }
    }

    private void connectGattDevice(BluetoothDevice device) {
        state.statusText = "CONNECTING...";
        notifyState();
        log("Connecting to " + state.deviceAddress + "...");
        gatt = device.connectGatt(appCtx, false, gattCallback, BluetoothDevice.TRANSPORT_LE);
    }

    public void disconnect() {
        autoReconnect.set(false);
        disconnectInternal(true);
    }

    private void disconnectInternal(boolean notify) {
        stopScanInternal();
        ready.set(false);
        state.connected = false;
        state.flashing = false;
        if (gatt != null) {
            try {
                gatt.disconnect();
                gatt.close();
            } catch (Exception ignored) {
            }
            gatt = null;
        }
        writeChar = null;
        notifyChar = null;
        if (notify) {
            state.statusText = "DISCONNECTED";
            notifyState();
            log("Disconnected from FLASH.");
        }
    }

    private final BluetoothGattCallback gattCallback = new BluetoothGattCallback() {
        @Override
        public void onConnectionStateChange(BluetoothGatt g, int status, int newState) {
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                state.connected = true;
                state.statusText = "NEGOTIATING MTU...";
                notifyState();
                log("Connected! Requesting MTU 247...");
                if (!g.requestMtu(247)) {
                    g.discoverServices();
                }
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                log("GATT disconnected (status=" + status + ")");
                disconnectInternal(true);
                if (autoReconnect.get()) {
                    state.statusText = "RECONNECTING TO FLASH...";
                    notifyState();
                    mainHandler.postDelayed(() -> {
                        if (autoReconnect.get() && !state.connected && !state.scanning) {
                            scanAndConnect();
                        }
                    }, 3000);
                }
            }
        }

        @Override
        public void onMtuChanged(BluetoothGatt g, int mtu, int status) {
            state.mtu = mtu;
            state.statusText = "DISCOVERING K6 SERVICES...";
            notifyState();
            log("MTU negotiated: " + mtu + " (status=" + status + ")");
            g.discoverServices();
        }

        @Override
        public void onServicesDiscovered(BluetoothGatt g, int status) {
            if (status != BluetoothGatt.GATT_SUCCESS) {
                state.statusText = "SERVICE DISCOVERY FAILED";
                notifyState();
                return;
            }
            BluetoothGattService svc = g.getService(SERVICE_UUID);
            if (svc == null) {
                state.statusText = "K6 SERVICE 0xF618 MISSING";
                notifyState();
                log("Service 0xF618 not found on device.");
                return;
            }
            writeChar = svc.getCharacteristic(WRITE_UUID);
            notifyChar = svc.getCharacteristic(NOTIFY_UUID);
            if (writeChar == null || notifyChar == null) {
                state.statusText = "K6 CHARS MISSING";
                notifyState();
                return;
            }
            g.setCharacteristicNotification(notifyChar, true);
            BluetoothGattDescriptor cccd = notifyChar.getDescriptor(CCCD_UUID);
            if (cccd != null) {
                if (Build.VERSION.SDK_INT >= 33) {
                    g.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE);
                } else {
                    cccd.setValue(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE);
                    g.writeDescriptor(cccd);
                }
            } else {
                onReady(g);
            }
        }

        @Override
        public void onDescriptorWrite(BluetoothGatt g, BluetoothGattDescriptor descriptor, int status) {
            if (CCCD_UUID.equals(descriptor.getUuid())) {
                onReady(g);
            }
        }

        @Override
        public void onCharacteristicWrite(BluetoothGatt g, BluetoothGattCharacteristic characteristic, int status) {
            CountDownLatch l = gattWriteLatch;
            if (l != null) l.countDown();
        }

        @Override
        public void onCharacteristicChanged(BluetoothGatt g, BluetoothGattCharacteristic characteristic, byte[] value) {
            handleNotifyBytes(value);
        }

        @Override
        @SuppressWarnings("deprecation")
        public void onCharacteristicChanged(BluetoothGatt g, BluetoothGattCharacteristic characteristic) {
            if (Build.VERSION.SDK_INT < 33) {
                handleNotifyBytes(characteristic.getValue());
            }
        }
    };

    private void onReady(BluetoothGatt g) {
        ready.set(true);
        state.statusText = "CONNECTED • READY";
        notifyState();
        log("K6 channel ready! Querying battery, firmware, and watchface...");
        refreshTelemetry();
    }

    private void handleNotifyBytes(byte[] b) {
        if (b == null || b.length < 20) return;
        if ((b[0] & 0xFF) == 0) {
            int devT = b[1] & 0xFF;
            int pages = b[2] & 0xFF;
            int seq = b[3] & 0xFF;
            int cmd = b[4] & 0x0F;
            int dt = b[5] & 0xFF;
            int plen = (b[8] & 0xFF) | ((b[9] & 0xFF) << 8);

            if (cmd == 4) {
                CountDownLatch l = ackLatches.get(dt);
                if (l != null) l.countDown();
                pBuf = null;
                return;
            }

            if (pages == 0) {
                int copyLen = Math.min(plen, 10);
                byte[] payload = Arrays.copyOfRange(b, 10, 10 + copyLen);
                if (dt != 144) {
                    sendAppAckAsync(devT, seq, dt);
                }
                deliverReply(dt, payload);
            } else {
                pDevType = devT;
                pPages = pages;
                pSeq = seq;
                pDataType = dt;
                pPlen = plen;
                pLastPage = 0;
                pBuf = new byte[Math.max(plen, 10 + pages * 19)];
                int firstLen = Math.min(10, pBuf.length);
                System.arraycopy(b, 10, pBuf, 0, firstLen);
                pBufLen = firstLen;
            }
        } else if (pBuf != null) {
            int pageIdx = b[0] & 0xFF;
            int toCopy = Math.min(19, pBuf.length - pBufLen);
            if (toCopy > 0) {
                System.arraycopy(b, 1, pBuf, pBufLen, toCopy);
                pBufLen += toCopy;
            }
            pLastPage = pageIdx;
            if (pLastPage >= pPages) {
                byte[] payload = Arrays.copyOf(pBuf, Math.min(pPlen, pBufLen));
                int devT = pDevType, seq = pSeq, dt = pDataType;
                pBuf = null;
                if (dt != 144) {
                    sendAppAckAsync(devT, seq, dt);
                }
                deliverReply(dt, payload);
            }
        }
    }

    private void deliverReply(int dt, byte[] payload) {
        replyPayloads.put(dt, payload);
        CountDownLatch l = replyLatches.get(dt);
        if (l != null) l.countDown();
    }

    private void sendAppAckAsync(int devT, int seq, int dt) {
        ackExec.execute(() -> {
            byte[] ack = new byte[20];
            ack[1] = (byte) devT;
            ack[3] = (byte) (seq & 0xFF);
            ack[4] = 0x04;
            ack[5] = (byte) (dt & 0xFF);
            ack[8] = 0x01;
            ack[10] = 0x01;
            writeK6Raw(ack);
        });
    }

    private byte[] packK6Frame(int cmdType, int dataType, byte[] payload) {
        int plen = payload != null ? payload.length : 0;
        int pages = plen <= 10 ? 0 : ((plen - 10 + 18) / 19);
        int seq = (seqCounter++) & 0xFF;

        byte[] out = new byte[20 * (1 + pages)];
        out[0] = 0x00;
        out[1] = (byte) DEV_TYPE;
        out[2] = (byte) (pages & 0xFF);
        out[3] = (byte) seq;
        out[4] = (byte) (cmdType & 0xFF);
        out[5] = (byte) (dataType & 0xFF);
        out[8] = (byte) (plen & 0xFF);
        out[9] = (byte) ((plen >> 8) & 0xFF);
        if (plen > 0) {
            System.arraycopy(payload, 0, out, 10, Math.min(10, plen));
        }
        for (int p = 1; p <= pages; p++) {
            int dst = p * 20;
            out[dst] = (byte) (p & 0xFF);
            int src = 10 + (p - 1) * 19;
            int chunk = Math.min(19, plen - src);
            if (chunk > 0) {
                System.arraycopy(payload, src, out, dst + 1, chunk);
            }
        }
        return out;
    }

    private void writeK6Raw(byte[] buf) {
        BluetoothGatt g = gatt;
        BluetoothGattCharacteristic wc = writeChar;
        if (g == null || wc == null) return;
        boolean split20 = state.mtu < 243;
        synchronized (writeLock) {
            if (split20) {
                for (int off = 0; off < buf.length; off += 20) {
                    int len = Math.min(20, buf.length - off);
                    writeSinglePacketLocked(g, wc, Arrays.copyOfRange(buf, off, off + len));
                }
            } else {
                writeSinglePacketLocked(g, wc, buf);
            }
        }
    }

    private void writeSinglePacketLocked(BluetoothGatt g, BluetoothGattCharacteristic wc, byte[] pkt) {
        CountDownLatch latch = new CountDownLatch(1);
        gattWriteLatch = latch;
        boolean ok;
        if (Build.VERSION.SDK_INT >= 33) {
            int rc = g.writeCharacteristic(wc, pkt, BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE);
            ok = (rc == 0);
        } else {
            wc.setWriteType(BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE);
            wc.setValue(pkt);
            ok = g.writeCharacteristic(wc);
        }
        if (ok) {
            try {
                latch.await(500, TimeUnit.MILLISECONDS);
            } catch (InterruptedException ignored) {
            }
        }
    }

    private boolean sendAndWaitAck(int cmd, int dt, byte[] payload, long timeoutMs) {
        if (!ready.get()) return false;
        CountDownLatch latch = new CountDownLatch(1);
        ackLatches.put(dt, latch);
        writeK6Raw(packK6Frame(cmd, dt, payload));
        try {
            return latch.await(timeoutMs, TimeUnit.MILLISECONDS);
        } catch (InterruptedException e) {
            return false;
        } finally {
            ackLatches.remove(dt, latch);
        }
    }

    private byte[] requestAndWaitReply(int dt, long timeoutMs) {
        if (!ready.get()) return null;
        CountDownLatch ackL = new CountDownLatch(1);
        CountDownLatch repL = new CountDownLatch(1);
        ackLatches.put(dt, ackL);
        replyLatches.put(dt, repL);
        replyPayloads.remove(dt);
        writeK6Raw(packK6Frame(3, dt, new byte[0]));
        try {
            ackL.await(timeoutMs, TimeUnit.MILLISECONDS);
            if (repL.await(timeoutMs, TimeUnit.MILLISECONDS)) {
                return replyPayloads.get(dt);
            }
        } catch (InterruptedException ignored) {
        } finally {
            ackLatches.remove(dt, ackL);
            replyLatches.remove(dt, repL);
        }
        return null;
    }

    public void refreshTelemetry() {
        ioExec.execute(() -> {
            if (!ready.get()) return;
            byte[] bat = requestAndWaitReply(0x03, 3000);
            if (bat != null && bat.length >= 1) {
                state.batteryPercent = bat[0] & 0xFF;
            }
            byte[] fw = requestAndWaitReply(0x02, 3000);
            if (fw != null && fw.length >= 6) {
                state.firmwareVersion = String.format(Locale.US, "%d.%d.%d.%d.%d",
                        fw[1] & 0xFF, fw[2] & 0xFF, fw[3] & 0xFF, fw[4] & 0xFF, fw[5] & 0xFF);
            }
            byte[] wf = requestAndWaitReply(0x84, 3000);
            if (wf != null && wf.length >= 1) {
                state.activeSlot = wf[0] & 0xFF;
                if (wf.length >= 11) {
                    state.activeCrc16 = (wf[9] & 0xFF) | ((wf[10] & 0xFF) << 8);
                }
            }
            notifyState();
            log(String.format(Locale.US, "Telemetry -> Battery: %d%% | FW: %s | Slot: %d | CRC: 0x%04X",
                    state.batteryPercent, state.firmwareVersion, state.activeSlot, Math.max(0, state.activeCrc16)));
        });
    }

    public void syncTime(boolean is24h) {
        ioExec.execute(() -> {
            if (!ready.get()) {
                log("Connect to FLASH first.");
                return;
            }
            int nowUtc = (int) (System.currentTimeMillis() / 1000L);
            int tzSec = TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 1000;
            ByteBuffer bb = ByteBuffer.allocate(9).order(ByteOrder.LITTLE_ENDIAN);
            bb.putInt(nowUtc);
            bb.putInt(tzSec);
            bb.put((byte) (is24h ? 0 : 1));
            boolean ok = sendAndWaitAck(1, 0x68, bb.array(), 4000);
            log(ok ? ("Time synced (" + (is24h ? "24h" : "12h") + ").") : "Time sync failed (no ACK).");
        });
    }

    public void findWatchPulse(int pulses) {
        ioExec.execute(() -> {
            if (!ready.get()) {
                log("Connect to FLASH first.");
                return;
            }
            for (int i = 0; i < pulses; i++) {
                sendAndWaitAck(1, 0x0B, new byte[]{0x01}, 2500);
                try {
                    Thread.sleep(600);
                } catch (InterruptedException ignored) {
                    break;
                }
            }
            log("Sent " + pulses + "x vibrate pulse to FLASH.");
        });
    }

    public void switchWatchfaceSlot(int slot) {
        ioExec.execute(() -> {
            if (!ready.get()) {
                log("Connect to FLASH first.");
                return;
            }
            boolean ok = sendAndWaitAck(1, 0x83, new byte[]{0x01, (byte) (slot & 0xFF)}, 4000);
            if (ok) {
                state.activeSlot = slot;
                notifyState();
                log("Switched to watchface slot " + slot + ".");
            } else {
                log("Slot switch failed (no ACK).");
            }
        });
    }

    public void flashWatchface(byte[] payloadBin, int subOpcode, String label, ProgressCallback cb) {
        ioExec.execute(() -> {
            if (!ready.get()) {
                log("Connect to FLASH first.");
                return;
            }
            if (state.flashing) {
                log("Flash already in progress.");
                return;
            }
            state.flashing = true;
            state.statusText = "FLASHING " + label + "...";
            notifyState();
            log("Starting flash (" + label + ", " + payloadBin.length + " B, sub=0x"
                    + Integer.toHexString(subOpcode) + ")...");

            try {
                if (subOpcode == 0x02) {
                    sendAndWaitAck(1, 0x83, new byte[]{0x01, 0x07}, 4000);
                    Thread.sleep(200);
                }
                requestAndWaitReply(0x84, 4000);
                Thread.sleep(300);

                int total = payloadBin.length;
                ByteBuffer hdr = ByteBuffer.allocate(9).order(ByteOrder.LITTLE_ENDIAN);
                for (int off = 0; off < total; off += 200) {
                    if (!state.connected) throw new IllegalStateException("BLE disconnected mid-flash");
                    int chunkLen = Math.min(200, total - off);
                    hdr.clear();
                    hdr.put((byte) subOpcode);
                    hdr.putInt(total);
                    hdr.putInt(off);

                    byte[] pkt = new byte[9 + chunkLen];
                    System.arraycopy(hdr.array(), 0, pkt, 0, 9);
                    System.arraycopy(payloadBin, off, pkt, 9, chunkLen);

                    boolean acked = false;
                    for (int attempt = 0; attempt < 3; attempt++) {
                        if (sendAndWaitAck(1, 0x83, pkt, 5000)) {
                            acked = true;
                            break;
                        }
                    }
                    if (!acked) {
                        throw new IllegalStateException("Chunk timeout at offset " + off);
                    }
                    int sent = off + chunkLen;
                    int pct = Math.min(100, (int) ((sent * 100L) / total));
                    if (cb != null) {
                        mainHandler.post(() -> cb.onProgress(pct, sent, total));
                    }
                }
                Thread.sleep(500);
                refreshTelemetry();
                log("Flash complete (" + label + ")!");
            } catch (Exception e) {
                log("Flash failed: " + e.getMessage());
            } finally {
                state.flashing = false;
                state.statusText = state.connected ? "CONNECTED • READY" : "DISCONNECTED";
                notifyState();
            }
        });
    }
}
