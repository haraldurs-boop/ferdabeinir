package fb.ferdabeinir;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.nio.charset.StandardCharsets;
import java.util.UUID;

/**
 * Ferðabeinir: talks to the travel router over Bluetooth Low Energy, with no Wi-Fi needed.
 * Reads the status text every 5 s and sends commands. Every command gets clear feedback:
 * sending (amber), confirmed by the router (green, the router reports the last command it acted on
 * as the first line of its status), or failed with what to do (red).
 * Only uses a router that is already paired with this phone, so no scanning and no location.
 * GATT: service 6f1a0000-8b3c-4b8e-9d2f-1e7a5c4b3a20, status ...0001 (read), command ...0002 (write).
 */
public class MainActivity extends Activity {
    static final UUID SVC = UUID.fromString("6f1a0000-8b3c-4b8e-9d2f-1e7a5c4b3a20");
    static final UUID STAT = UUID.fromString("6f1a0001-8b3c-4b8e-9d2f-1e7a5c4b3a20");
    static final UUID CMD = UUID.fromString("6f1a0002-8b3c-4b8e-9d2f-1e7a5c4b3a20");
    static final String NAME = "Ferdabeinir";
    static final String LAST = "Síðasta skipun";

    static final int BG = Color.BLACK, TXT = Color.rgb(234, 220, 198), DIM = Color.rgb(150, 136, 110),
            AMB = Color.rgb(255, 176, 0), GRN = Color.rgb(0, 200, 64), RED = Color.rgb(255, 72, 72),
            CARD = Color.rgb(20, 18, 14);

    private final Handler ui = new Handler(Looper.getMainLooper());
    private TextView conn, connHelp, feedback, status;
    private LinearLayout feedbackCard;
    private BluetoothGatt gatt;
    private BluetoothGattCharacteristic statChar, cmdChar;
    private boolean visible;
    private long busySince;               // 0 = idle; a read or write is in flight since then
    private String pendingCmd, pendingLabel, sentLabel, lastSeen = "";
    private long sentAt;
    private String tzCmd; private boolean tzWrite;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(BG);
        int p = dp(16);

        TextView title = text("Ferðabeinir", 30, TXT);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        root.addView(title);
        conn = text("Tengist...", 17, AMB);
        conn.setTypeface(Typeface.DEFAULT_BOLD);
        conn.setPadding(0, dp(4), 0, dp(2));
        root.addView(conn);
        connHelp = text("", 14, DIM);
        root.addView(connHelp);

        // feedback card: what happened to the last command
        feedbackCard = new LinearLayout(this);
        feedbackCard.setOrientation(LinearLayout.VERTICAL);
        feedbackCard.setPadding(dp(14), dp(12), dp(14), dp(12));
        feedback = text("", 17, TXT);
        feedback.setTypeface(Typeface.DEFAULT_BOLD);
        feedbackCard.addView(feedback);
        feedbackCard.setVisibility(View.GONE);
        LinearLayout.LayoutParams fl = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        fl.setMargins(0, dp(10), 0, dp(4));
        root.addView(feedbackCard, fl);

        root.addView(heading("Staða beinisins"));
        status = text("Bíð eftir beininum...", 16, TXT);
        status.setLineSpacing(0, 1.25f);
        status.setBackground(box(Color.rgb(51, 51, 51)));
        status.setPadding(dp(14), dp(12), dp(14), dp(12));
        root.addView(status);

        root.addView(heading("Nettenging"));
        root.addView(button("Endurræsa Wi-Fi", "Ef Ferdanet eða netið virkar ekki. Ferdanet dettur út í um eina mínútu.",
                v -> send("wifi-restart", "Endurræsa Wi-Fi", "Endurræsa Wi-Fi? Ferdanet dettur út í um eina mínútu.")));
        root.addView(button("Innskráningarhamur (60 s)", "Ef hótel-, kaffihúsa- eða flugnet biður um innskráningu og síðan opnast ekki. "
                + "Slökktu fyrst á farsímagögnum í símanum og opnaðu svo neverssl.com.", v -> send("captive", "Innskráningarhamur", null)));

        root.addView(heading("VPN um heimaþjóninn"));
        root.addView(button("Kveikja á VPN", "Öll umferð Ferdanet fer dulkóðuð um heimaþjóninn. Gott á ókunnum netum.",
                v -> send("vpn-on", "Kveikja á VPN", null)));
        root.addView(button("Slökkva á VPN", "Umferðin fer aftur beint út á netið.", v -> send("vpn-off", "Slökkva á VPN", null)));

        root.addView(heading("Síminn sem net (Bluetooth)"));
        root.addView(button("Nota síma sem net", "Þegar ekkert Wi-Fi er til staðar. Kveiktu FYRST á Bluetooth-tjóðrun í símanum "
                + "(Stillingar → Netkerfi → Heitur reitur og tjóðrun).", v -> send("pan-on", "Nota síma sem net", null)));
        root.addView(button("Hætta að nota síma", "Beinirinn fer aftur á Wi-Fi.", v -> send("pan-off", "Hætta að nota síma", null)));

        root.addView(heading("Flugvélarhamur"));
        root.addView(button("Slökkva á flugvélarham", "Ef beinirinn var skilinn eftir í flugvélarham. Wi-Fi og Ferdanet kvikna á ný.",
                v -> send("flight-off", "Slökkva á flugvélarham", null)));
        root.addView(button("Kveikja á flugvélarham", "Slekkur á Wi-Fi og Ferdanet. Þetta forrit getur kveikt á þeim aftur.",
                v -> send("flight-on", "Kveikja á flugvélarham", "Kveikja á flugvélarham? Wi-Fi og Ferdanet slokkna.")));

        root.addView(spacer(14));
        root.addView(text("Svona virkar þetta: forritið talar við beininn yfir Bluetooth, líka þegar ekkert net er til. "
                + "Beinirinn þarf að vera paraður við þennan síma og í nokkurra metra fjarlægð. Grænn texti efst þýðir "
                + "að beinirinn hafi staðfest skipunina; staðan uppfærist á 5 sek. fresti.", 13, DIM));

        root.setOnApplyWindowInsetsListener((v, in) -> {
            Insets i = in.getInsets(WindowInsets.Type.systemBars());
            v.setPadding(p, i.top + dp(12), p, i.bottom + p);
            return in;
        });
        ScrollView sv = new ScrollView(this);
        sv.setBackgroundColor(BG);
        sv.addView(root);
        setContentView(sv);
    }

    @Override protected void onResume() { super.onResume(); visible = true; start(); ui.post(this::tick); }
    @Override protected void onPause() { super.onPause(); visible = false; ui.removeCallbacksAndMessages(null); close(); }

    // ---------- UI helpers ----------
    private int dp(int v) { return (int) TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics()); }
    private TextView text(String s, int sp, int col) { TextView t = new TextView(this); t.setText(s); t.setTextSize(sp); t.setTextColor(col); return t; }
    private View spacer(int h) { View v = new View(this); v.setMinimumHeight(dp(h)); return v; }
    private GradientDrawable box(int stroke) {
        GradientDrawable d = new GradientDrawable(); d.setColor(CARD); d.setStroke(dp(1), stroke); d.setCornerRadius(dp(6)); return d;
    }
    private TextView heading(String s) {
        TextView t = text(s, 15, AMB); t.setTypeface(Typeface.DEFAULT_BOLD); t.setPadding(0, dp(18), 0, dp(4)); return t;
    }
    private View button(String label, String help, View.OnClickListener l) {
        LinearLayout c = new LinearLayout(this); c.setOrientation(LinearLayout.VERTICAL);
        Button bt = new Button(this);
        bt.setText(label); bt.setAllCaps(false); bt.setTextSize(17); bt.setTextColor(AMB);
        GradientDrawable d = new GradientDrawable(); d.setColor(BG); d.setStroke(dp(1), Color.rgb(110, 88, 44)); d.setCornerRadius(dp(6));
        bt.setBackground(d); bt.setGravity(Gravity.CENTER); bt.setOnClickListener(l);
        c.addView(bt, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(54)));
        TextView h = text(help, 13, DIM); h.setPadding(dp(4), dp(3), dp(4), dp(8));
        c.addView(h);
        return c;
    }
    private void setConn(String s, int col, String help) { ui.post(() -> { conn.setText(s); conn.setTextColor(col); connHelp.setText(help == null ? "" : help); }); }
    private void showFeedback(String s, int col) {
        ui.post(() -> {
            feedback.setText(s); feedback.setTextColor(col);
            feedbackCard.setBackground(box(col)); feedbackCard.setVisibility(View.VISIBLE);
        });
    }

    // ---------- Bluetooth ----------
    private void start() {
        if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.BLUETOOTH_CONNECT}, 1);
            setConn("Forritið þarf leyfi til að nota Bluetooth", AMB, "Ýttu á „Leyfa“ í glugganum sem birtist.");
            return;
        }
        connect();
    }

    @Override
    public void onRequestPermissionsResult(int code, String[] perms, int[] res) {
        if (res.length > 0 && res[0] == PackageManager.PERMISSION_GRANTED) connect();
        else setConn("Án Bluetooth-leyfis getur forritið ekki talað við beininn", RED,
                "Stillingar → Forrit → Ferðabeinir → Heimildir → Tæki í nágrenninu → Leyfa.");
    }

    @SuppressWarnings({"MissingPermission", "deprecation"})
    private void connect() {
        if (!visible || gatt != null) return;
        BluetoothManager bm = getSystemService(BluetoothManager.class);
        BluetoothAdapter ad = bm == null ? null : bm.getAdapter();
        if (ad == null || !ad.isEnabled()) { setConn("Bluetooth er slökkt í símanum", AMB, "Kveiktu á Bluetooth (dragðu niður efst á skjánum)."); retry(5000); return; }
        BluetoothDevice dev = null;
        for (BluetoothDevice d : ad.getBondedDevices()) if (NAME.equals(d.getName())) dev = d;
        if (dev == null) {
            setConn("Ferðabeinir er ekki paraður við þennan síma", AMB,
                    "Á beininum: Bluetooth → Para síma. Í símanum: Stillingar → Tengd tæki → Para nýtt tæki → Ferdabeinir.");
            retry(5000); return;
        }
        setConn("Tengist beininum...", AMB, "Hafðu símann innan nokkurra metra frá beininum.");
        gatt = dev.connectGatt(this, false, cb, BluetoothDevice.TRANSPORT_LE);
        ui.postDelayed(() -> {
            if (statChar == null && gatt != null) {
                close();
                setConn("Næ ekki sambandi við beininn, reyni aftur...", AMB,
                        "Er kveikt á beininum og hann nálægt? Ef þetta varir: endurræstu Bluetooth í símanum.");
                retry(3000);
            }
        }, 15000);
    }

    private void retry(long ms) { ui.postDelayed(this::connect, ms); }

    @SuppressWarnings("MissingPermission")
    private void close() {
        if (gatt != null) { try { gatt.disconnect(); gatt.close(); } catch (Exception ignored) { } }
        gatt = null; statChar = null; cmdChar = null; busySince = 0;
    }

    /** every second: read the status every 5 s, send a waiting command, clear a stuck request, time out confirmations */
    private long lastRead;
    @SuppressWarnings("MissingPermission")
    private void tick() {
        if (!visible) return;
        long now = SystemClock.elapsedRealtime();
        if (busySince != 0 && now - busySince > 5000) busySince = 0;        // a request never answered: do not block commands
        if (gatt != null && statChar != null && busySince == 0) {
            if (pendingCmd != null) { String c = pendingCmd, l = pendingLabel; pendingCmd = null; write(c, l); }
            else if (tzCmd != null) {
                String c = tzCmd; tzCmd = null; busySince = now;
                if (gatt.writeCharacteristic(cmdChar, c.getBytes(StandardCharsets.UTF_8), BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) != BluetoothGatt.GATT_SUCCESS) busySince = 0;
                else tzWrite = true;
            }
            else if (now - lastRead >= (sentLabel != null ? 1500 : 5000)) {
                busySince = now; lastRead = now;
                if (!gatt.readCharacteristic(statChar)) busySince = 0;
            }
        }
        if (pendingCmd != null && cmdChar == null && now - pendingAt > 30000) {
            showFeedback("Mistókst: náði ekki sambandi við beininn til að senda „" + pendingLabel + "“. " + connHelp.getText(), RED);
            Toast.makeText(this, "Ekki tengt beininum", Toast.LENGTH_SHORT).show();
            pendingCmd = null;
        }
        if (sentLabel != null && now - sentAt > 10000) {
            showFeedback("„" + sentLabel + "“ var sent, en beinirinn hefur ekki staðfest hana. Athugaðu stöðuna hér að neðan; "
                    + "reyndu aftur ef ekkert breytist.", AMB);
            sentLabel = null;
        }
        ui.postDelayed(this::tick, 1000);
    }

    private void send(String cmd, String label, String confirm) {
        if (confirm != null) {
            new AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                    .setMessage(confirm)
                    .setPositiveButton("Já", (d, w) -> queue(cmd, label))
                    .setNegativeButton("Nei", null).show();
        } else queue(cmd, label);
    }

    private void queue(String cmd, String label) {
        pendingCmd = cmd; pendingLabel = label; pendingAt = SystemClock.elapsedRealtime();
        if (gatt == null || cmdChar == null) {
            // still connecting: keep the command and send it as soon as the link is ready (up to 30 s)
            showFeedback("Bíð eftir tengingu við beininn. „" + label + "“ verður send um leið og tengingin er tilbúin.", AMB);
            return;
        }
        showFeedback("Sendi „" + label + "“ til beinisins...", AMB);
    }
    private long pendingAt;

    @SuppressWarnings("MissingPermission")
    private void write(String cmd, String label) {
        busySince = SystemClock.elapsedRealtime();
        int r = gatt.writeCharacteristic(cmdChar, cmd.getBytes(StandardCharsets.UTF_8), BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT);
        if (r != BluetoothGatt.GATT_SUCCESS) {
            busySince = 0;
            showFeedback("Mistókst að senda „" + label + "“ (villa " + r + "). Reyndu aftur eftir augnablik.", RED);
        } else { sentLabel = label; sentAt = SystemClock.elapsedRealtime(); }
    }

    private final BluetoothGattCallback cb = new BluetoothGattCallback() {
        @SuppressWarnings("MissingPermission")
        @Override public void onConnectionStateChange(BluetoothGatt g, int st, int ns) {
            if (ns == BluetoothProfile.STATE_CONNECTED) {
                setConn("Tengt, les þjónustur...", AMB, null);
                g.requestMtu(185);
            } else if (ns == BluetoothProfile.STATE_DISCONNECTED) {
                ui.post(() -> {
                    if (g == gatt) {
                        close();
                        setConn("Samband rofnaði, reyni aftur...", AMB, "Er beinirinn í nokkurra metra fjarlægð?");
                        retry(3000);
                    }
                });
            }
        }
        @SuppressWarnings("MissingPermission")
        @Override public void onMtuChanged(BluetoothGatt g, int mtu, int st) { g.discoverServices(); }
        @Override public void onServicesDiscovered(BluetoothGatt g, int st) {
            BluetoothGattService s = g.getService(SVC);
            if (s == null) { setConn("Þjónusta Ferðabeinis fannst ekki", RED, "Beinirinn er með eldri hugbúnað, eða þetta er rangt tæki."); return; }
            statChar = s.getCharacteristic(STAT); cmdChar = s.getCharacteristic(CMD);
            setConn("Tengt yfir Bluetooth", GRN, "Skipanir virka líka þegar ekkert net er til.");
            // tell the router this phone's time zone (for the clock on its screen); silent, no feedback
            java.util.TimeZone tz = java.util.TimeZone.getDefault();
            tzCmd = "tz=" + tz.getID() + " " + (tz.getOffset(System.currentTimeMillis()) / 1000);
        }
        @Override public void onCharacteristicRead(BluetoothGatt g, BluetoothGattCharacteristic c, byte[] v, int st) {
            busySince = 0;
            if (st != BluetoothGatt.GATT_SUCCESS) {
                setConn("Get ekki lesið stöðuna (villa " + st + ")", RED,
                        "Síminn þarf að vera paraður við beininn. Prófaðu að afpara og para aftur.");
                return;
            }
            String s = new String(v, StandardCharsets.UTF_8).trim();
            String first = s.contains("\n") ? s.substring(0, s.indexOf('\n')) : s;
            if (first.startsWith(LAST)) {
                if (sentLabel != null && !first.equals(lastSeen)) {        // the router acted on our command
                    int k = first.indexOf("UTC:");
                    String what = k >= 0 ? first.substring(k + 4).trim() : first;
                    showFeedback("Beinirinn staðfestir: " + what, GRN);
                    sentLabel = null;
                }
                lastSeen = first;
            }
            ui.post(() -> status.setText(s));
        }
        @Override public void onCharacteristicWrite(BluetoothGatt g, BluetoothGattCharacteristic c, int st) {
            busySince = 0;
            if (tzWrite) { tzWrite = false; return; }   /* the silent time-zone message */
            if (st == BluetoothGatt.GATT_SUCCESS) showFeedback("„" + sentLabel + "“ barst beininum. Bíð eftir staðfestingu...", AMB);
            else { showFeedback("Beinirinn hafnaði skipuninni (villa " + st + "). Er síminn paraður?", RED); sentLabel = null; }
        }
    };
}
