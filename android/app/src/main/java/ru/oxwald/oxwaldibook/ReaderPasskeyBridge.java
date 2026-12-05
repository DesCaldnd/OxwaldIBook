package ru.oxwald.oxwaldibook;

import android.app.Activity;
import android.os.Build;
import android.os.CancellationSignal;

import androidx.annotation.NonNull;
import androidx.credentials.CredentialManager;
import androidx.credentials.CredentialManagerCallback;
import androidx.credentials.GetCredentialRequest;
import androidx.credentials.GetCredentialResponse;
import androidx.credentials.GetPublicKeyCredentialOption;
import androidx.credentials.PublicKeyCredential;
import androidx.credentials.exceptions.GetCredentialCancellationException;
import androidx.credentials.exceptions.GetCredentialException;
import androidx.credentials.exceptions.GetCredentialProviderConfigurationException;
import androidx.credentials.exceptions.GetCredentialUnsupportedException;
import androidx.credentials.exceptions.NoCredentialException;
import androidx.credentials.exceptions.publickeycredential.GetPublicKeyCredentialDomException;

import io.flutter.plugin.common.MethodChannel;

final class ReaderPasskeyBridge {
    private final Activity activity;
    private Pending pending;

    ReaderPasskeyBridge(Activity activity) {
        this.activity = activity;
    }

    void authenticate(String options, boolean immediate, MethodChannel.Result result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            result.error("unavailable", null, null);
            return;
        }
        if (options == null || options.isEmpty()) {
            result.error("invalid_request", null, null);
            return;
        }
        cancel();
        Pending request = new Pending(new CancellationSignal(), result);
        pending = request;
        try {
            // The issuer's original options include any optional fields and omissions.
            GetCredentialRequest credentialRequest = new GetCredentialRequest.Builder()
                    .addCredentialOption(new GetPublicKeyCredentialOption(options))
                    .setPreferImmediatelyAvailableCredentials(immediate)
                    .build();
            CredentialManager.create(activity).getCredentialAsync(
                    activity, credentialRequest, request.signal(), activity.getMainExecutor(),
                    new CredentialManagerCallback<GetCredentialResponse, GetCredentialException>() {
                        @Override
                        public void onResult(@NonNull GetCredentialResponse response) {
                            if (!finish(request)) return;
                            if (response.getCredential() instanceof PublicKeyCredential) {
                                PublicKeyCredential key = (PublicKeyCredential) response.getCredential();
                                result.success(key.getAuthenticationResponseJson());
                            } else {
                                result.error("empty_assertion", null, null);
                            }
                        }

                        @Override
                        public void onError(@NonNull GetCredentialException error) {
                            if (finish(request)) result.error(classify(error), null, null);
                        }
                    });
        } catch (IllegalArgumentException error) {
            if (finish(request)) result.error("invalid_request", null, null);
        } catch (RuntimeException error) {
            if (finish(request)) result.error("provider_failure", null, null);
        }
    }

    void cancel() {
        Pending request = pending;
        if (request == null) return;
        pending = null;
        try {
            request.signal().cancel();
        } finally {
            request.result().error("cancelled", null, null);
        }
    }

    private boolean finish(Pending request) {
        if (pending != request) return false;
        pending = null;
        return true;
    }

    private static String classify(GetCredentialException error) {
        if ("None of the allowed credentials can be authenticated".equals(error.getMessage())) {
            return "not_authenticated";
        }
        if (error instanceof GetCredentialCancellationException) return "cancelled";
        if (error instanceof NoCredentialException || error instanceof GetCredentialUnsupportedException
                || error instanceof GetCredentialProviderConfigurationException) {
            return "unavailable";
        }
        if (error instanceof GetPublicKeyCredentialDomException) {
            if ("Failed to decrypt credential.".equals(error.getMessage())) return "sync_unavailable";
            if ("[15] Flow has timed out.".equals(error.getMessage())) return "dom_timeout";
            String type = ((GetPublicKeyCredentialDomException) error).getDomError().getType();
            return switch (type.substring(type.lastIndexOf('.') + 1)) {
                case "TYPE_DATA_ERROR" -> "dom_data";
                case "TYPE_NOT_ALLOWED_ERROR" -> "dom_not_allowed";
                case "TYPE_SECURITY_ERROR" -> "dom_security";
                case "TYPE_INVALID_STATE_ERROR" -> "dom_invalid_state";
                case "TYPE_TIMEOUT_ERROR" -> "dom_timeout";
                case "TYPE_UNKNOWN_ERROR" -> "dom_unknown";
                default -> "dom_other";
            };
        }
        return "provider_failure";
    }

    private record Pending(CancellationSignal signal, MethodChannel.Result result) {}
}
