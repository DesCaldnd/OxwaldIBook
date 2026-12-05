package ru.oxwald.oxwaldibook;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;

import androidx.core.content.FileProvider;

import java.io.ByteArrayInputStream;
import java.io.File;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.cert.CertificateFactory;
import java.security.interfaces.RSAPublicKey;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;

final class ReaderUpdateInstaller {
    private static final String ORIGINAL_CERT_SHA256 =
            "99167af34c5994925f657e7578d4be859fd19d31c14defcb516e99bc3b002f30";

    private ReaderUpdateInstaller() {}

    static long installedVersion(Context context) throws PackageManager.NameNotFoundException {
        return versionCode(context.getPackageManager().getPackageInfo(context.getPackageName(), 0));
    }

    @SuppressWarnings("deprecation")
    static File validate(Context context, long expectedBuild, String expectedVersion)
            throws PackageManager.NameNotFoundException {
        File archive = new File(context.getCacheDir(), "updates/OxwaldIBook-android.apk");
        int flags = signingFlags();
        PackageManager manager = context.getPackageManager();
        PackageInfo installed = manager.getPackageInfo(context.getPackageName(), flags);
        PackageInfo update = manager.getPackageArchiveInfo(archive.getPath(), flags);
        if (update == null || !context.getPackageName().equals(update.packageName)
                || versionCode(update) != expectedBuild || versionCode(installed) >= expectedBuild
                || expectedVersion == null || !expectedVersion.equals(update.versionName)) {
            throw new IllegalArgumentException("Invalid update package or version");
        }
        Set<Signature> installedSigners = signers(installed);
        if (!isOriginalSigner(installedSigners) || !installedSigners.equals(signers(update))) {
            throw new IllegalArgumentException("Update signed with a different Android key");
        }
        return archive;
    }

    static boolean verifyRelease(Context context, byte[] digest, byte[] detached) {
        if (digest == null || digest.length != 32 || detached == null || detached.length != 512) {
            return false;
        }
        try {
            PackageInfo installed = context.getPackageManager()
                    .getPackageInfo(context.getPackageName(), signingFlags());
            Set<Signature> certificates = signers(installed);
            if (!isOriginalSigner(certificates)) return false;
            byte[] der = certificates.iterator().next().toByteArray();
            var key = CertificateFactory.getInstance("X.509")
                    .generateCertificate(new ByteArrayInputStream(der)).getPublicKey();
            if (!(key instanceof RSAPublicKey) || ((RSAPublicKey) key).getModulus().bitLength() != 4096) {
                return false;
            }
            var verifier = java.security.Signature.getInstance("SHA256withRSA");
            verifier.initVerify(key);
            verifier.update(digest);
            return verifier.verify(detached);
        } catch (PackageManager.NameNotFoundException | GeneralSecurityException ignored) {
            return false;
        }
    }

    private static boolean isOriginalSigner(Set<Signature> certificates) {
        if (certificates.size() != 1) return false;
        try {
            byte[] der = certificates.iterator().next().toByteArray();
            var hex = new StringBuilder(64);
            for (byte value : MessageDigest.getInstance("SHA-256").digest(der)) {
                hex.append(Character.forDigit((value & 0xf0) >>> 4, 16));
                hex.append(Character.forDigit(value & 0x0f, 16));
            }
            return ORIGINAL_CERT_SHA256.contentEquals(hex);
        } catch (GeneralSecurityException ignored) {
            return false;
        }
    }

    @SuppressWarnings("deprecation")
    private static int signingFlags() {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
                ? PackageManager.GET_SIGNING_CERTIFICATES : PackageManager.GET_SIGNATURES;
    }

    static boolean launch(Activity activity, File archive) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                && !activity.getPackageManager().canRequestPackageInstalls()) {
            activity.startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:" + activity.getPackageName())));
            return false;
        }
        Uri uri = FileProvider.getUriForFile(activity, activity.getPackageName() + ".updates", archive);
        activity.startActivity(new Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION));
        return true;
    }

    @SuppressWarnings("deprecation")
    private static long versionCode(PackageInfo info) {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
                ? info.getLongVersionCode() : info.versionCode;
    }

    @SuppressWarnings("deprecation")
    private static Set<Signature> signers(PackageInfo info) {
        Signature[] signatures = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
                ? (info.signingInfo == null ? null : info.signingInfo.getApkContentsSigners())
                : info.signatures;
        return signatures == null ? Collections.emptySet()
                : new HashSet<>(Arrays.asList(signatures));
    }
}
