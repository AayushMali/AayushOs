package dev.aayush.os;

import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.HorizontalScrollView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;

import java.util.ArrayDeque;
import java.util.Deque;
import java.util.Locale;

/**
 * Aayush OS — boAt Watch Flash ("FLASH" / K6 BLE) Control Deck & Watchface Studio.
 * Replaces the resource-heavy boAt Wearables app with zero-background-drain on-demand BLE.
 */
public final class BoatFlashDeckView implements BoatFlashManager.Listener {

    public static final int REQ_PICK_WATCH_IMAGE = 8151;
    public static final int REQ_PICK_WATCH_BIN   = 8152;
    public static final int REQ_BLE_PERMS        = 8153;

    private MainActivity hostAct;
    private BoatFlashManager mgr;

    private TextView statusPill;
    private TextView telemetryText;
    private TextView permBtn;
    private ProgressBar flashProgressBar;
    private TextView flashProgressText;
    private TextView logConsoleText;

    private int selectedClockPos = BoatFlashCompiler.CLOCK_POS_LOWER;
    private int selectedClockColor = 0xFFFFFFFF;
    private final TextView[] posPills = new TextView[3];
    private final TextView[] colorPills = new TextView[4];
    private final Deque<String> logLines = new ArrayDeque<>();

    public View buildAll(final MainActivity act) {
        this.hostAct = act;
        this.mgr = BoatFlashManager.getInstance(act);

        LinearLayout container = new LinearLayout(act);
        container.setOrientation(LinearLayout.VERTICAL);

        container.addView(buildConnectionCard(act));
        container.addView(buildQuickControlsCard(act));
        container.addView(buildWatchfaceStudioCard(act));
        container.addView(buildOppoHubCard(act));

        mgr.setListener(this);
        return container;
    }

    private View buildConnectionCard(final MainActivity act) {
        LinearLayout card = Theme.createCard(act, true);

        LinearLayout headerRow = new LinearLayout(act);
        headerRow.setOrientation(LinearLayout.HORIZONTAL);
        headerRow.setGravity(Gravity.CENTER_VERTICAL);

        TextView title = Theme.createSectionLabel(act, "BOAT WATCH FLASH // K6 BLE CONTROLLER");
        LinearLayout.LayoutParams tLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        tLp.rightMargin = Theme.dp(act, 8);
        title.setLayoutParams(tLp);
        headerRow.addView(title);

        statusPill = Theme.createPill(act, "DISCONNECTED", Theme.BG_ELEVATED, Theme.TEXT_SECONDARY, Theme.BORDER_GRAPHITE);
        headerRow.addView(statusPill);
        card.addView(headerRow);

        telemetryText = new TextView(act);
        telemetryText.setTypeface(Theme.MONO);
        telemetryText.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        telemetryText.setTextColor(Theme.TEXT_PRIMARY);
        telemetryText.setText("DEVICE: FLASH (08:7C:85:06:37:E6) • MTU: --\nBATTERY: --% • FW: -- • SLOT: -- • CRC: --");
        LinearLayout.LayoutParams mLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        mLp.topMargin = Theme.dp(act, 6);
        mLp.bottomMargin = Theme.dp(act, 10);
        telemetryText.setLayoutParams(mLp);
        card.addView(telemetryText);

        HorizontalScrollView hsv = new HorizontalScrollView(act);
        hsv.setHorizontalScrollBarEnabled(false);
        LinearLayout row = new LinearLayout(act);
        row.setOrientation(LinearLayout.HORIZONTAL);

        row.addView(makeActionBtn(act, "📡 SCAN & CONNECT", true, v -> {
            if (!BoatFlashManager.hasBlePermissions(act)) {
                requestBlePermissions(act);
                return;
            }
            mgr.scanAndConnect();
        }));
        row.addView(makeActionBtn(act, "🔄 REFRESH STATS", false, v -> mgr.refreshTelemetry()));
        row.addView(makeActionBtn(act, "🔌 DISCONNECT", false, v -> mgr.disconnect()));

        permBtn = makeActionBtn(act, "🔐 GRANT BLE PERMS", false, v -> requestBlePermissions(act));
        permBtn.setVisibility(BoatFlashManager.hasBlePermissions(act) ? View.GONE : View.VISIBLE);
        row.addView(permBtn);

        hsv.addView(row);
        card.addView(hsv);

        TextView note = new TextView(act);
        note.setTypeface(Theme.MONO);
        note.setTextSize(TypedValue.COMPLEX_UNIT_SP, 10);
        note.setTextColor(Theme.TEXT_MUTED);
        note.setText("Tip: Uninstall or force-stop boAt Wearables first — FLASH only advertises when nothing is connected.");
        LinearLayout.LayoutParams nLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        nLp.topMargin = Theme.dp(act, 8);
        note.setLayoutParams(nLp);
        card.addView(note);

        return card;
    }

    private View buildQuickControlsCard(final MainActivity act) {
        LinearLayout card = Theme.createCard(act, false);
        card.addView(Theme.createSectionLabel(act, "QUICK ACTIONS & INSTANT SLOT SWITCHER (0.1S)"));

        HorizontalScrollView actionScroll = new HorizontalScrollView(act);
        actionScroll.setHorizontalScrollBarEnabled(false);
        LinearLayout actionRow = new LinearLayout(act);
        actionRow.setOrientation(LinearLayout.HORIZONTAL);

        actionRow.addView(makeActionBtn(act, "🕒 SYNC TIME (24H)", true, v -> mgr.syncTime(true)));
        actionRow.addView(makeActionBtn(act, "🕒 SYNC TIME (12H)", false, v -> mgr.syncTime(false)));
        actionRow.addView(makeActionBtn(act, "📳 FIND WATCH (3× BUZZ)", false, v -> mgr.findWatchPulse(3)));
        actionScroll.addView(actionRow);
        card.addView(actionScroll);

        TextView slotLabel = new TextView(act);
        slotLabel.setTypeface(Theme.MONO_BOLD);
        slotLabel.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        slotLabel.setTextColor(Theme.TEXT_SECONDARY);
        slotLabel.setText("ACTIVE WATCHFACE SLOT (0–5 ROM • 7 CUSTOM):");
        LinearLayout.LayoutParams sLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        sLp.topMargin = Theme.dp(act, 12);
        sLp.bottomMargin = Theme.dp(act, 6);
        slotLabel.setLayoutParams(sLp);
        card.addView(slotLabel);

        HorizontalScrollView slotScroll = new HorizontalScrollView(act);
        slotScroll.setHorizontalScrollBarEnabled(false);
        LinearLayout slotRow = new LinearLayout(act);
        slotRow.setOrientation(LinearLayout.HORIZONTAL);

        int[] slots = {0, 1, 2, 3, 4, 5, 7};
        for (int s : slots) {
            final int slot = s;
            String lbl = (s == 7) ? "SLOT 7 (CUSTOM)" : ("SLOT " + s);
            slotRow.addView(makeActionBtn(act, lbl, s == 7, v -> mgr.switchWatchfaceSlot(slot)));
        }
        slotScroll.addView(slotRow);
        card.addView(slotScroll);

        return card;
    }

    private View buildWatchfaceStudioCard(final MainActivity act) {
        LinearLayout card = Theme.createCard(act, false);
        card.addView(Theme.createSectionLabel(act, "WATCHFACE STUDIO & FLASHER (BGR565 + CRC-16/BUYPASS)"));

        TextView presetLbl = new TextView(act);
        presetLbl.setTypeface(Theme.MONO_BOLD);
        presetLbl.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        presetLbl.setTextColor(Theme.TEXT_SECONDARY);
        presetLbl.setText("BUNDLED SPIDER-MAN HUDS (1-TAP FLASH • SUB=0x03):");
        LinearLayout.LayoutParams pLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        pLp.bottomMargin = Theme.dp(act, 6);
        presetLbl.setLayoutParams(pLp);
        card.addView(presetLbl);

        HorizontalScrollView presetScroll = new HorizontalScrollView(act);
        presetScroll.setHorizontalScrollBarEnabled(false);
        LinearLayout presetRow = new LinearLayout(act);
        presetRow.setOrientation(LinearLayout.HORIZONTAL);
        presetRow.addView(makeActionBtn(act, "🕷️ FLAGSHIP v4", true,
                v -> flashBundledRaw(act, R.raw.spider_flagship_v4, "Flagship v4")));
        presetRow.addView(makeActionBtn(act, "🕸️ FLAGSHIP v3", false,
                v -> flashBundledRaw(act, R.raw.spider_flagship_v3, "Flagship v3")));
        presetRow.addView(makeActionBtn(act, "⚡ ALL-IN-ONE HUD", false,
                v -> flashBundledRaw(act, R.raw.spider_all_in_one_hud, "All-In-One HUD")));
        presetScroll.addView(presetRow);
        card.addView(presetScroll);

        card.addView(Theme.createDivider(act));

        TextView customLbl = new TextView(act);
        customLbl.setTypeface(Theme.MONO_BOLD);
        customLbl.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        customLbl.setTextColor(Theme.TEXT_SECONDARY);
        customLbl.setText("CUSTOM PHOTO WALLPAPER (240×240 BGR565 • SUB=0x02):");
        LinearLayout.LayoutParams cLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        cLp.topMargin = Theme.dp(act, 6);
        cLp.bottomMargin = Theme.dp(act, 6);
        customLbl.setLayoutParams(cLp);
        card.addView(customLbl);

        // Clock Position Row
        LinearLayout posRow = new LinearLayout(act);
        posRow.setOrientation(LinearLayout.HORIZONTAL);
        String[] posNames = {"UPPER", "LOWER", "TOP"};
        int[] posVals = {BoatFlashCompiler.CLOCK_POS_UPPER, BoatFlashCompiler.CLOCK_POS_LOWER, BoatFlashCompiler.CLOCK_POS_TOP};
        for (int i = 0; i < 3; i++) {
            final int idx = i;
            TextView pill = makeActionBtn(act, "POS: " + posNames[i], posVals[i] == selectedClockPos, v -> {
                selectedClockPos = posVals[idx];
                refreshOptionPills();
            });
            posPills[i] = pill;
            posRow.addView(pill);
        }
        card.addView(posRow);

        // Clock Color Row
        HorizontalScrollView colScroll = new HorizontalScrollView(act);
        colScroll.setHorizontalScrollBarEnabled(false);
        LinearLayout colRow = new LinearLayout(act);
        colRow.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout.LayoutParams crLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        crLp.topMargin = Theme.dp(act, 6);
        crLp.bottomMargin = Theme.dp(act, 8);
        colScroll.setLayoutParams(crLp);

        String[] colNames = {"WHITE", "PAPAYA #81", "SPIDER RED", "CYAN"};
        int[] colVals = {0xFFFFFFFF, 0xFFFF8000, 0xFFEB2032, 0xFF00E5FF};
        for (int i = 0; i < 4; i++) {
            final int idx = i;
            TextView pill = makeActionBtn(act, colNames[i], colVals[i] == selectedClockColor, v -> {
                selectedClockColor = colVals[idx];
                refreshOptionPills();
            });
            colorPills[i] = pill;
            colRow.addView(pill);
        }
        colScroll.addView(colRow);
        card.addView(colScroll);

        HorizontalScrollView pickScroll = new HorizontalScrollView(act);
        pickScroll.setHorizontalScrollBarEnabled(false);
        LinearLayout pickRow = new LinearLayout(act);
        pickRow.setOrientation(LinearLayout.HORIZONTAL);
        pickRow.addView(makeActionBtn(act, "🖼️ PICK PHOTO & FLASH", true, v -> {
            Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
            intent.addCategory(Intent.CATEGORY_OPENABLE);
            intent.setType("image/*");
            act.startActivityForResult(intent, REQ_PICK_WATCH_IMAGE);
        }));
        pickRow.addView(makeActionBtn(act, "📦 PICK .BIN & FLASH", false, v -> {
            Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
            intent.addCategory(Intent.CATEGORY_OPENABLE);
            intent.setType("*/*");
            act.startActivityForResult(intent, REQ_PICK_WATCH_BIN);
        }));
        pickScroll.addView(pickRow);
        card.addView(pickScroll);

        flashProgressBar = new ProgressBar(act, null, android.R.attr.progressBarStyleHorizontal);
        flashProgressBar.setMax(100);
        flashProgressBar.setProgress(0);
        LinearLayout.LayoutParams pbLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, Theme.dp(act, 8));
        pbLp.topMargin = Theme.dp(act, 10);
        flashProgressBar.setLayoutParams(pbLp);
        card.addView(flashProgressBar);

        flashProgressText = new TextView(act);
        flashProgressText.setTypeface(Theme.MONO);
        flashProgressText.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        flashProgressText.setTextColor(Theme.TEXT_SECONDARY);
        flashProgressText.setText("TRANSFER: IDLE");
        LinearLayout.LayoutParams fpLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        fpLp.topMargin = Theme.dp(act, 4);
        flashProgressText.setLayoutParams(fpLp);
        card.addView(flashProgressText);

        logConsoleText = new TextView(act);
        logConsoleText.setTypeface(Theme.MONO);
        logConsoleText.setTextSize(TypedValue.COMPLEX_UNIT_SP, 10);
        logConsoleText.setTextColor(Theme.TEXT_MUTED);
        logConsoleText.setText("BLE Console ready.");
        logConsoleText.setBackground(Theme.cardDrawable(act, Theme.BG_OBSIDIAN, Theme.BORDER_GRAPHITE, 10f, 1f));
        int pad = Theme.dp(act, 10);
        logConsoleText.setPadding(pad, pad, pad, pad);
        LinearLayout.LayoutParams lLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lLp.topMargin = Theme.dp(act, 8);
        logConsoleText.setLayoutParams(lLp);
        card.addView(logConsoleText);

        refreshOptionPills();
        return card;
    }

    private View buildOppoHubCard(final MainActivity act) {
        LinearLayout card = Theme.createCard(act, false);
        card.addView(Theme.createSectionLabel(act, "OPPO A53 / UNIFIED HUB RELAY (:8184)"));

        TextView hubInfo = new TextView(act);
        hubInfo.setTypeface(Theme.MONO);
        hubInfo.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        hubInfo.setTextColor(Theme.TEXT_SECONDARY);
        java.util.List<String> ips = OppoHubServer.getLocalIpv4Addresses();
        String urlHint = ips.isEmpty() ? "Turn on Wi-Fi or Hotspot" : ("http://" + ips.get(0) + ":8184/");
        hubInfo.setText("HUB URL: " + urlHint + "\nOpen on Windows, Mac, or Pixel for zero-install Clipboard & Hub Logs.");
        LinearLayout.LayoutParams hLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        hLp.bottomMargin = Theme.dp(act, 10);
        hubInfo.setLayoutParams(hLp);
        card.addView(hubInfo);

        LinearLayout toggle = Theme.createAppleToggleRow(
                act,
                "Run This Phone as Aayush Hub",
                "Serves :8184 over Hotspot, Home/Office Wi-Fi, or Tailscale",
                OppoHubServer.isHubEnabled(act),
                checked -> {
                    OppoHubServer.setHubEnabled(act, checked);
                    java.util.List<String> curIps = OppoHubServer.getLocalIpv4Addresses();
                    String curUrl = curIps.isEmpty() ? "localhost:8184" : ("http://" + curIps.get(0) + ":8184/");
                    hubInfo.setText(checked
                            ? ("HUB LIVE: " + curUrl + "\nLogs: " + String.join(" | ", OppoHubServer.getLogs()))
                            : "HUB STOPPED. Toggle ON to host :8184 on this device.");
                    Toast.makeText(act, checked ? "Hub started on :8184" : "Hub stopped", Toast.LENGTH_SHORT).show();
                }
        );
        card.addView(toggle);
        return card;
    }

    private void refreshOptionPills() {
        int[] posVals = {BoatFlashCompiler.CLOCK_POS_UPPER, BoatFlashCompiler.CLOCK_POS_LOWER, BoatFlashCompiler.CLOCK_POS_TOP};
        for (int i = 0; i < posPills.length; i++) {
            boolean sel = posVals[i] == selectedClockPos;
            stylePill(posPills[i], sel);
        }
        int[] colVals = {0xFFFFFFFF, 0xFFFF8000, 0xFFEB2032, 0xFF00E5FF};
        for (int i = 0; i < colorPills.length; i++) {
            boolean sel = colVals[i] == selectedClockColor;
            stylePill(colorPills[i], sel);
        }
    }

    private void stylePill(TextView tv, boolean highlight) {
        if (tv == null || hostAct == null) return;
        tv.setBackground(Theme.cardDrawable(
                hostAct,
                highlight ? Theme.PAPAYA : Theme.BG_ELEVATED,
                highlight ? Theme.PAPAYA : Theme.BORDER_GRAPHITE,
                999f, 1f));
        tv.setTextColor(highlight ? Theme.BG_OBSIDIAN : Theme.TEXT_PRIMARY);
    }

    private TextView makeActionBtn(MainActivity act, String label, boolean highlight, View.OnClickListener onClick) {
        TextView btn = Theme.createPill(
                act,
                label,
                highlight ? Theme.PAPAYA : Theme.BG_ELEVATED,
                highlight ? Theme.BG_OBSIDIAN : Theme.TEXT_PRIMARY,
                highlight ? Theme.PAPAYA : Theme.BORDER_GRAPHITE);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.rightMargin = Theme.dp(act, 8);
        btn.setLayoutParams(lp);
        btn.setOnClickListener(onClick);
        return btn;
    }

    private void requestBlePermissions(MainActivity act) {
        if (Build.VERSION.SDK_INT >= 31) {
            act.requestPermissions(new String[]{
                    android.Manifest.permission.BLUETOOTH_SCAN,
                    android.Manifest.permission.BLUETOOTH_CONNECT
            }, REQ_BLE_PERMS);
        }
    }

    public void onPermissionsResult(MainActivity act) {
        if (permBtn != null) {
            permBtn.setVisibility(BoatFlashManager.hasBlePermissions(act) ? View.GONE : View.VISIBLE);
        }
        if (BoatFlashManager.hasBlePermissions(act)) {
            onLog("BLE permissions granted.");
        }
    }

    private void flashBundledRaw(MainActivity act, int rawResId, String label) {
        try {
            byte[] bin = BoatFlashCompiler.readRawResource(act, rawResId);
            if (!BoatFlashCompiler.verifyCloudDialBin(bin)) {
                Toast.makeText(act, "CRC mismatch in bundled " + label, Toast.LENGTH_SHORT).show();
                return;
            }
            mgr.flashWatchface(bin, 0x03, label, this::updateProgress);
        } catch (Exception e) {
            onLog("Error loading " + label + ": " + e.getMessage());
        }
    }

    public void handlePickedImage(MainActivity act, Uri uri) {
        onLog("Compiling 240x240 BGR565 wallpaper...");
        new Thread(() -> {
            try {
                byte[] bin = BoatFlashCompiler.buildDigitalWallpaperFromUri(
                        act, uri, selectedClockPos, selectedClockColor);
                act.runOnUiThread(() -> mgr.flashWatchface(bin, 0x02, "Custom Photo", this::updateProgress));
            } catch (Exception e) {
                act.runOnUiThread(() -> onLog("Image compile failed: " + e.getMessage()));
            }
        }).start();
    }

    public void handlePickedBin(MainActivity act, Uri uri) {
        new Thread(() -> {
            try {
                byte[] bin = BoatFlashCompiler.readUriBytes(act, uri);
                int sub = (bin.length == 115210) ? 0x02 : 0x03;
                if (sub == 0x03 && !BoatFlashCompiler.verifyCloudDialBin(bin)) {
                    act.runOnUiThread(() -> {
                        onLog("Rejected .bin: CRC-16/BUYPASS mismatch!");
                        Toast.makeText(act, "Invalid .bin CRC-16/BUYPASS", Toast.LENGTH_LONG).show();
                    });
                    return;
                }
                act.runOnUiThread(() -> mgr.flashWatchface(bin, sub, "Custom .bin", this::updateProgress));
            } catch (Exception e) {
                act.runOnUiThread(() -> onLog("File read failed: " + e.getMessage()));
            }
        }).start();
    }

    private void updateProgress(int percent, int sent, int total) {
        if (flashProgressBar != null) flashProgressBar.setProgress(percent);
        if (flashProgressText != null) {
            flashProgressText.setText(String.format(Locale.US, "TRANSFER: %d%% (%d / %d bytes)", percent, sent, total));
        }
    }

    @Override
    public void onStateChanged(BoatFlashManager.WatchState st) {
        if (statusPill != null) {
            statusPill.setText(st.statusText);
            if (st.flashing) {
                statusPill.setTextColor(Theme.BG_OBSIDIAN);
                statusPill.setBackground(Theme.cardDrawable(hostAct, Theme.PAPAYA, Theme.PAPAYA, 999f, 1f));
            } else if (st.connected) {
                statusPill.setTextColor(Theme.TELEMETRY_GREEN);
                statusPill.setBackground(Theme.cardDrawable(hostAct, Theme.BG_ELEVATED, Theme.TELEMETRY_GREEN, 999f, 1f));
            } else {
                statusPill.setTextColor(Theme.TEXT_SECONDARY);
                statusPill.setBackground(Theme.cardDrawable(hostAct, Theme.BG_ELEVATED, Theme.BORDER_GRAPHITE, 999f, 1f));
            }
        }
        if (telemetryText != null) {
            String bat = st.batteryPercent >= 0 ? (st.batteryPercent + "%") : "--%";
            String slot = st.activeSlot >= 0 ? String.valueOf(st.activeSlot) : "--";
            String crc = st.activeCrc16 >= 0 ? String.format(Locale.US, "0x%04X", st.activeCrc16) : "--";
            telemetryText.setText(String.format(Locale.US,
                    "DEVICE: %s (%s) • MTU: %d\nBATTERY: %s • FW: %s • SLOT: %s • CRC: %s",
                    st.deviceName, st.deviceAddress, st.mtu, bat, st.firmwareVersion, slot, crc));
        }
    }

    @Override
    public void onLog(String line) {
        if (logLines.size() >= 8) {
            logLines.removeFirst();
        }
        logLines.addLast("› " + line);
        if (logConsoleText != null) {
            StringBuilder sb = new StringBuilder();
            for (String l : logLines) {
                if (sb.length() > 0) sb.append('\n');
                sb.append(l);
            }
            logConsoleText.setText(sb.toString());
        }
    }
}
