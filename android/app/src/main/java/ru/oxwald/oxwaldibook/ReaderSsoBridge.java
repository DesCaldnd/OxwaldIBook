package ru.oxwald.oxwaldibook;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.ComponentName;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.os.Build;

import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

final class ReaderSsoBridge {
    private static final String BROKER = "ru.oxwald.pass";
    private static final ComponentName BROKER_ACTIVITY = new ComponentName(BROKER, BROKER + ".SsoActivity");
    private static final String BROKER_CERT =
            "66a3c263bc295c3194204e1917f9c8c25b22580fa791e97932d190f248cee87e";
    private static final String ACTION = "ru.oxwald.pass.ACTION_SSO_AUTH";
    private static final String READER_CLIENT = "oxwald.ibook";
    private static final String REDIRECT = "oxwald-sso://android";
    private static final String CAPABILITY = "ru.oxwald.pass.IBOOK_SSO_V1";
    private static final List<String> SCOPES = Arrays.asList("openid", "profile", "email");
    private static final Pattern CHALLENGE = Pattern.compile("[A-Za-z0-9_-]{43}");
    private static final Pattern STATE = Pattern.compile("[A-Za-z0-9_-]{32}");
    private static final int REQUEST_CODE = 4102;
    private static final char[] HEX = "0123456789abcdef".toCharArray();

    private final Activity host;
    private final MethodChannel channel;
    private MethodChannel.Result pending;
    private String pendingState;

    ReaderSsoBridge(Activity host, BinaryMessenger messenger) {
        this.host = host;
        channel = new MethodChannel(messenger, "ru.oxwald.oxwaldibook/sso");
        channel.setMethodCallHandler(this::handle);
    }

    private void handle(MethodCall call, MethodChannel.Result result) {
        switch (call.method) {
            case "hasBroker":
                result.success(hasBroker());
                return;
            case "brokerCertificate":
                result.success(hasBroker() ? BROKER_CERT : null);
                return;
            case "authorize":
                launch(call, result);
                return;
            default:
                result.notImplemented();
        }
    }

    private boolean hasBroker() {
        if (!BROKER_CERT.equals(brokerCertificate())) return false;
        try {
            ActivityInfo info = host.getPackageManager().getActivityInfo(BROKER_ACTIVITY, PackageManager.GET_META_DATA);
            return info.enabled && info.exported && info.metaData != null && info.metaData.getBoolean(CAPABILITY);
        } catch (PackageManager.NameNotFoundException | SecurityException error) {
            return false;
        }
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
        if (pending != null || !hasBroker()) {
            result.success(null);
            return;
        }
        String clientId = call.argument("client_id");
        String challenge = call.argument("code_challenge");
        String method = call.argument("code_challenge_method");
        String state = call.argument("state");
        List<String> scopes = call.argument("scopes");
        if (!READER_CLIENT.equals(clientId) || challenge == null || !CHALLENGE.matcher(challenge).matches()
                || !"S256".equals(method) || state == null || !STATE.matcher(state).matches()
                || scopes == null || scopes.size() != SCOPES.size() || !scopes.containsAll(SCOPES)) {
            result.error("invalid_sso_request", "Invalid OxwaldPass sign-in request", null);
            return;
        }
        Intent request = new Intent(ACTION).setComponent(BROKER_ACTIVITY)
                .putExtra("client_id", clientId)
                .putExtra("code_challenge", challenge)
                .putExtra("code_challenge_method", method)
                .putExtra("state", state)
                .putStringArrayListExtra("scopes", new ArrayList<>(scopes));
        pending = result;
        pendingState = state;
        try {
            host.startActivityForResult(request, REQUEST_CODE);
        } catch (ActivityNotFoundException | SecurityException error) {
            pending = null;
            pendingState = null;
            result.success(null);
        }
    }

    boolean onActivityResult(int requestCode, int resultCode, Intent data) {
        if (requestCode != REQUEST_CODE) return false;
        MethodChannel.Result result = pending;
        String state = pendingState;
        pending = null;
        pendingState = null;
        if (result != null) {
            if (resultCode != Activity.RESULT_OK || data == null) {
                result.success(null);
            } else if (state != null && state.equals(data.getStringExtra("state"))
                    && REDIRECT.equals(data.getStringExtra("redirect_uri"))
                    && host.getPackageName().equals(data.getPackage()) && hasBroker()) {
                Map<String, String> payload = new HashMap<>();
                String code = data.getStringExtra("authorization_code");
                if (code != null && !code.isEmpty() && code.length() <= 1024) {
                    payload.put("authorization_code", code);
                    payload.put("state", state);
                    payload.put("redirect_uri", REDIRECT);
                    result.success(payload);
                } else {
                    result.error("invalid_sso_result", null, null);
                }
            } else {
                result.error("invalid_sso_result", null, null);
            }
        }
        return true;
    }

    void close() {
        channel.setMethodCallHandler(null);
        if (pending != null) {
            pending.success(null);
            pending = null;
            pendingState = null;
        }
    }
}
