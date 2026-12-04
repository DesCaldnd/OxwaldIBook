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

import java.io.File;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;

final class ReaderUpdateInstaller {
    private ReaderUpdateInstaller() {}

    static long installedVersion(Context context) throws PackageManager.NameNotFoundException {
        return versionCode(context.getPackageManager().getPackageInfo(context.getPackageName(), 0));
    }

    @SuppressWarnings("deprecation")
    static File validate(Context context, long expectedVersion)
            throws PackageManager.NameNotFoundException {
        File archive = new File(context.getCacheDir(), "updates/OxwaldIBook-android.apk");
        int flags = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
                ? PackageManager.GET_SIGNING_CERTIFICATES : PackageManager.GET_SIGNATURES;
        PackageManager manager = context.getPackageManager();
        PackageInfo installed = manager.getPackageInfo(context.getPackageName(), flags);
        PackageInfo update = manager.getPackageArchiveInfo(archive.getPath(), flags);
        if (update == null || !context.getPackageName().equals(update.packageName)
                || versionCode(update) != expectedVersion || versionCode(installed) >= expectedVersion) {
            throw new IllegalArgumentException("Invalid update package or version");
        }
        Set<Signature> installedSigners = signers(installed);
        if (installedSigners.isEmpty() || !installedSigners.equals(signers(update))) {
            throw new IllegalArgumentException("Update signed with a different Android key");
        }
        return archive;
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
