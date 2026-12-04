package ru.oxwald.oxwaldibook;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.os.Build;

import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

final class ReaderSsoBridge {
    private static final String BROKER = "ru.oxwald.pass";
    private static final String ACTION = "ru.oxwald.pass.ACTION_SSO_AUTH";
    private static final int REQUEST_CODE = 4102;
    private static final char[] HEX = "0123456789abcdef".toCharArray();

    private final Activity host;
    private final MethodChannel channel;
    private MethodChannel.Result pending;

    ReaderSsoBridge(Activity host, BinaryMessenger messenger) {
        this.host = host;
        channel = new MethodChannel(messenger, "ru.oxwald.oxwaldibook/sso");
        channel.setMethodCallHandler(this::handle);
    }

    private void handle(MethodCall call, MethodChannel.Result result) {
        switch (call.method) {
            case "hasBroker":
                result.success(compatibleSigner());
                return;
            case "brokerCertificate":
                result.success(compatibleSigner() ? brokerCertificate() : null);
                return;
            case "authorize":
                launch(call, result);
                return;
            default:
                result.notImplemented();
        }
    }

    private boolean compatibleSigner() {
        // The Pass activity accepts ecosystem callers signed by the same key.
        return host.getPackageManager().checkSignatures(host.getPackageName(), BROKER)
                == PackageManager.SIGNATURE_MATCH;
    }

    @SuppressWarnings("deprecation")
    private String brokerCertificate() {
        try {
            PackageManager packages = host.getPackageManager();
            Signature[] signatures;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageInfo info = packages.getPackageInfo(BROKER, PackageManager.GET_SIGNING_CERTIFICATES);
                signatures = info.signingInfo == null ? null : info.signingInfo.getApkContentsSigners();
            } else {
                signatures = packages.getPackageInfo(BROKER, PackageManager.GET_SIGNATURES).signatures;
            }
            if (signatures == null || signatures.length != 1) return null;
            byte[] fingerprint = MessageDigest.getInstance("SHA-256").digest(signatures[0].toByteArray());
            StringBuilder output = new StringBuilder(fingerprint.length * 2);
            for (byte value : fingerprint) {
                output.append(HEX[(value & 0xff) >>> 4]).append(HEX[value & 15]);
            }
            return output.toString();
        } catch (PackageManager.NameNotFoundException | NoSuchAlgorithmException | SecurityException error) {
            return null;
        }
    }

    @SuppressWarnings("deprecation")
    private void launch(MethodCall call, MethodChannel.Result result) {
        if (pending != null || !compatibleSigner()) {
            result.success(null);
            return;
        }
        String clientId = call.argument("client_id");
        String challenge = call.argument("code_challenge");
        String method = call.argument("code_challenge_method");
        String state = call.argument("state");
        List<String> scopes = call.argument("scopes");
        if (clientId == null || challenge == null || !"S256".equals(method) || state == null || scopes == null) {
            result.error("invalid_sso_request", "Invalid OxwaldPass sign-in request", null);
            return;
        }
        Intent request = new Intent(ACTION).setPackage(BROKER)
                .putExtra("client_id", clientId)
                .putExtra("code_challenge", challenge)
                .putExtra("code_challenge_method", method)
                .putExtra("state", state)
                .putStringArrayListExtra("scopes", new ArrayList<>(scopes));
        pending = result;
        try {
            host.startActivityForResult(request, REQUEST_CODE);
        } catch (ActivityNotFoundException | SecurityException error) {
            pending = null;
            result.success(null);
        }
    }

    boolean onActivityResult(int requestCode, int resultCode, Intent data) {
        if (requestCode != REQUEST_CODE) return false;
        MethodChannel.Result result = pending;
        pending = null;
        if (result != null) {
            if (resultCode != Activity.RESULT_OK || data == null) {
                result.success(null);
            } else {
                Map<String, String> payload = new HashMap<>();
                payload.put("authorization_code", data.getStringExtra("authorization_code"));
                payload.put("state", data.getStringExtra("state"));
                payload.put("redirect_uri", data.getStringExtra("redirect_uri"));
                result.success(payload);
            }
        }
        return true;
    }

    void close() {
        channel.setMethodCallHandler(null);
        if (pending != null) {
            pending.success(null);
            pending = null;
        }
    }
}
