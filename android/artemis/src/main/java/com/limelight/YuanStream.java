package com.limelight;

import android.content.Context;
import android.content.Intent;
import android.util.Base64;
import com.limelight.binding.PlatformBinding;
import com.limelight.computers.IdentityManager;
import com.limelight.nvstream.http.*;
import com.limelight.profiles.ProfilesManager;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.security.cert.*;
import java.util.ArrayList;

public final class YuanStream {
    private static boolean loaded;

    // Activity and service callbacks run on the main thread, in the same process.
    private static int visibleActivities;
    private static Runnable visibilityListener;

    public static void setVisibilityListener(Runnable listener) {
        visibilityListener = listener;
    }

    public static boolean isVisible() {
        return visibleActivities > 0;
    }

    static void activityVisible(boolean visible) {
        visibleActivities += visible ? 1 : -1;
        if (visibilityListener != null) visibilityListener.run();
    }

    public static synchronized Intent connect(Context context, String device, String host,
                                              String otp, String passphrase) throws Exception {
        return connect(context, device, host, otp, passphrase, 0, 0, 0);
    }

    public static synchronized Intent connect(Context context, String device, String host,
                                              String otp, String passphrase,
                                              int width, int height, int fps) throws Exception {
        if (!loaded) loaded = ProfilesManager.getInstance().load(context);
        if (!loaded) throw new IOException("无法读取串流配置");
        var prefs = context.getSharedPreferences("yuan_stream", Context.MODE_PRIVATE);
        String encoded = prefs.getString(device, null);
        X509Certificate cert = encoded == null ? null : (X509Certificate)
                CertificateFactory.getInstance("X.509").generateCertificate(
                        new ByteArrayInputStream(Base64.decode(encoded, Base64.DEFAULT)));
        var address = new ComputerDetails.AddressTuple(host, 47989);
        var crypto = PlatformBinding.getCryptoProvider(context);
        String id = new IdentityManager(context).getUniqueId();
        NvHTTP http = new NvHTTP(address, 0, id, cert, crypto);
        String info = http.getServerInfo(true);
        if (cert == null || http.getPairState(info) != PairingManager.PairState.PAIRED) {
            var manager = http.getPairingManager();
            if (manager.pair(info, otp, passphrase) != PairingManager.PairState.PAIRED)
                throw new IOException("电脑配对失败，请重新连接");
            cert = manager.getPairedCert();
            http = new NvHTTP(address, 0, id, cert, crypto);
            info = http.getServerInfo(true);
            if (http.getPairState(info) != PairingManager.PairState.PAIRED)
                throw new IOException("电脑未确认配对");
            prefs.edit().putString(device, Base64.encodeToString(cert.getEncoded(), Base64.NO_WRAP)).apply();
        }
        ComputerDetails pc = http.getComputerDetails(info);
        for (NvApp app : http.getAppList()) {
            if (!"Desktop".equals(app.getAppName())) continue;
            return new Intent(context, Game.class)
                    .putExtra(Game.EXTRA_HOST, host)
                    .putExtra(Game.EXTRA_PORT, 47989)
                    .putExtra(Game.EXTRA_HTTPS_PORT, pc.httpsPort)
                    .putExtra(Game.EXTRA_APP_NAME, app.getAppName())
                    .putExtra(Game.EXTRA_APP_UUID, app.getAppUUID())
                    .putExtra(Game.EXTRA_APP_ID, app.getAppId())
                    .putExtra(Game.EXTRA_UNIQUEID, id)
                    .putExtra(Game.EXTRA_PC_UUID, pc.uuid)
                    .putExtra(Game.EXTRA_PC_NAME, pc.name)
                    .putExtra(Game.EXTRA_VDISPLAY, false)
                    .putExtra(Game.EXTRA_STREAM_WIDTH, width)
                    .putExtra(Game.EXTRA_STREAM_HEIGHT, height)
                    .putExtra(Game.EXTRA_STREAM_FPS, fps)
                    .putStringArrayListExtra(Game.EXTRA_SERVER_COMMANDS, new ArrayList<>())
                    .putExtra(Game.EXTRA_SERVER_CERT, cert.getEncoded());
        }
        throw new IOException("电脑未提供桌面，请重启电脑端远控");
    }
}
