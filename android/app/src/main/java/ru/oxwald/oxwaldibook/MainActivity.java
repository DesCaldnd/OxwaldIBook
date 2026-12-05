package ru.oxwald.oxwaldibook;

import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Process;
import android.provider.OpenableColumns;
import android.util.AtomicFile;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

public final class MainActivity extends FlutterActivity {
    private static final String CHANNEL = "ru.oxwald.oxwaldibook/reader";
    private static final String ORIENTATION = "orientation";
    private static final int OPEN_DOCUMENT = 4100;
    private static final int CREATE_DOCUMENT = 4101;
    private static final int IMPORT_LIMIT = 64 * 1024 * 1024;
    private static final int MAX_PENDING_EXTERNAL = 32;
    private static final int MAX_EXTERNAL_REFERENCE = 4608;
    private static final String PENDING_EXTERNAL = "ru.oxwald.oxwaldibook.pending_external";
    private static final Pattern READER_KEY = Pattern.compile("[a-zA-Z0-9][a-zA-Z0-9._-]{0,191}");
    private static final Pattern READER_RECORD = Pattern.compile(
            "record-(" + READER_KEY.pattern() + ")\\.bin(?:\\.(?:bak|new))?");
    private static final Pattern READER_ACCOUNT = Pattern.compile("[a-f0-9]{64}");
    private static final Pattern READER_SCOPE = Pattern.compile("account-[a-f0-9]{64}-");
    private static final Pattern SCOPED_READER_KEY = Pattern.compile("account-[a-f0-9]{64}-.+");
    // Serialize files across activity instances when Android recreates the window.
    private static final ExecutorService STORAGE = Executors.newSingleThreadExecutor();

    private MethodChannel.Result pendingPicker;
    private byte[] pendingExport;
    private boolean immersive;
    private MethodChannel readerChannel;
    private ReaderSsoBridge readerSso;
    private ReaderPasskeyBridge readerPasskeys;
    private final ArrayDeque<ExternalOpen> externalOpens = new ArrayDeque<>();

    private static final class ExternalOpen {
        final String id;
        final Uri content;
        final String link;
        final String mimeType;

        ExternalOpen(String id, Uri content, String link, String mimeType) {
            this.id = id;
            this.content = content;
            this.link = link;
            this.mimeType = mimeType;
        }
    }

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        applyOrientation(readOrientation());
        if (state == null) {
            enqueueExternalOpen(getIntent());
        } else {
            restoreExternalOpens(state);
        }
    }

    @Override
    protected void onSaveInstanceState(Bundle state) {
        super.onSaveInstanceState(state);
        ArrayList<String> opens = new ArrayList<>();
        for (ExternalOpen open : externalOpens) {
            opens.add(open.id);
            opens.add(open.content == null ? open.link : open.content.toString());
            opens.add(open.mimeType);
        }
        state.putStringArrayList(PENDING_EXTERNAL, opens);
    }

    private void restoreExternalOpens(Bundle state) {
        List<String> opens = state.getStringArrayList(PENDING_EXTERNAL);
        if (opens == null) return;
        for (int i = 0; i + 2 < opens.size() && externalOpens.size() < MAX_PENDING_EXTERNAL;
                i += 3) {
            final String id = opens.get(i);
            final String reference = opens.get(i + 1);
            if (id == null || id.length() != 36 || reference == null
                    || reference.length() > MAX_EXTERNAL_REFERENCE) continue;
            final Uri uri = Uri.parse(reference);
            if (isContentUri(uri)) {
                externalOpens.add(new ExternalOpen(id, uri, null, opens.get(i + 2)));
            } else if ("oxwald-ibook".equals(uri.getScheme())) {
                externalOpens.add(new ExternalOpen(id, null, reference, null));
            }
        }
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        enqueueExternalOpen(intent);
    }

    @Override
    public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        readerChannel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), CHANNEL);
        readerPasskeys = new ReaderPasskeyBridge(this);
        readerChannel.setMethodCallHandler(this::handleCall);
        readerSso = new ReaderSsoBridge(this, engine.getDartExecutor().getBinaryMessenger());
    }

    @Override
    public void cleanUpFlutterEngine(FlutterEngine engine) {
        readerPasskeys.cancel();
        readerPasskeys = null;
        readerSso.close();
        readerSso = null;
        readerChannel.setMethodCallHandler(null);
        readerChannel = null;
        super.cleanUpFlutterEngine(engine);
    }

    private static boolean isContentUri(Uri uri) {
        return uri != null && "content".equals(uri.getScheme())
                && uri.getAuthority() != null && !uri.getAuthority().isEmpty();
    }

    private boolean hasReadGrant(Uri uri) {
        return isContentUri(uri) && checkUriPermission(uri, Process.myPid(), Process.myUid(),
                Intent.FLAG_GRANT_READ_URI_PERMISSION) == PackageManager.PERMISSION_GRANTED;
    }

    @SuppressWarnings("deprecation")
    private void enqueueExternalOpen(Intent intent) {
        if (intent == null || externalOpens.size() >= MAX_PENDING_EXTERNAL) return;
        try {
            String action = intent.getAction();
            Uri data = intent.getData();
            if (Intent.ACTION_VIEW.equals(action) && data != null
                    && "oxwald-ibook".equals(data.getScheme())) {
                String link = data.toString();
                if (link.length() > MAX_EXTERNAL_REFERENCE) return;
                externalOpens.add(new ExternalOpen(UUID.randomUUID().toString(), null, link, null));
            } else if (Intent.ACTION_VIEW.equals(action)
                    || Intent.ACTION_SEND.equals(action)
                    || Intent.ACTION_SEND_MULTIPLE.equals(action)) {
                Set<Uri> uris = new LinkedHashSet<>();
                if (data != null) uris.add(data);
                ClipData clips = intent.getClipData();
                if (clips != null) {
                    for (int i = 0; i < Math.min(clips.getItemCount(), MAX_PENDING_EXTERNAL); i++) {
                        uris.add(clips.getItemAt(i).getUri());
                    }
                }
                if (Intent.ACTION_SEND.equals(action)) {
                    Object stream = intent.getParcelableExtra(Intent.EXTRA_STREAM);
                    if (stream instanceof Uri) uris.add((Uri) stream);
                } else if (Intent.ACTION_SEND_MULTIPLE.equals(action)) {
                    List<?> streams = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
                    if (streams != null) {
                        for (int i = 0; i < Math.min(streams.size(), MAX_PENDING_EXTERNAL); i++) {
                            Object stream = streams.get(i);
                            if (stream instanceof Uri) uris.add((Uri) stream);
                        }
                    }
                }
                for (Uri uri : uris) {
                    if (externalOpens.size() >= MAX_PENDING_EXTERNAL) break;
                    if (isContentUri(uri) && uri.toString().length() <= MAX_EXTERNAL_REFERENCE) {
                        String mime = intent.getType();
                        if (mime != null && mime.length() > 255) mime = null;
                        externalOpens.add(new ExternalOpen(UUID.randomUUID().toString(), uri, null, mime));
                    }
                }
            }
        } catch (RuntimeException ignored) {
            // External intents may contain invalid parcelable extras.
        }
        if (readerChannel != null && !externalOpens.isEmpty()) {
            readerChannel.invokeMethod("externalOpenAvailable", null);
        }
    }

    private void readExternal(Uri uri, String mimeType, MethodChannel.Result result) {
        if (!hasReadGrant(uri)) {
            result.error("file_io", "Приложению не предоставлен доступ к книге.", null);
            return;
        }
        runStorage(result, () -> {
            Map<String, Object> file = readDocument(uri);
            if (file.get("mimeType") == null) file.put("mimeType", mimeType);
            return file;
        });
    }

    private void handleCall(MethodCall call, MethodChannel.Result result) {
        switch (call.method) {
            case "authenticatePasskey":
                readerPasskeys.authenticate(call.argument("options"),
                        Boolean.TRUE.equals(call.argument("immediate")), result);
                return;
            case "cancelPasskey":
                readerPasskeys.cancel();
                result.success(null);
                return;
            case "readerBuildNumber":
                try {
                    result.success(ReaderUpdateInstaller.installedVersion(this));
                } catch (PackageManager.NameNotFoundException error) {
                    result.error("version_unavailable", "Cannot read the installed version", null);
                }
                return;
            case "verifyReaderRelease":
                byte[] releaseDigest = call.argument("digest");
                byte[] releaseSignature = call.argument("signature");
                runStorage(result, () -> ReaderUpdateInstaller.verifyRelease(this, releaseDigest, releaseSignature));
                return;
            case "installReaderUpdate":
                Number candidateBuild = call.argument("build");
                String candidateVersion = call.argument("version");
                if (candidateBuild == null || candidateVersion == null) {
                    result.error("invalid_update", "Missing update version", null);
                    return;
                }
                STORAGE.execute(() -> {
                    try {
                        final File apk = ReaderUpdateInstaller.validate(this, candidateBuild.longValue(), candidateVersion);
                        runOnUiThread(() -> {
                            try {
                                result.success(ReaderUpdateInstaller.launch(this, apk));
                            } catch (RuntimeException error) {
                                result.error("installer_unavailable", "Cannot open the Android installer", null);
                            }
                        });
                    } catch (PackageManager.NameNotFoundException | RuntimeException error) {
                        runOnUiThread(() ->
                                result.error("invalid_update", "APK does not match the installed app", null));
                    }
                });
                return;
            case "takeExternalOpen":
                ExternalOpen external = externalOpens.peek();
                if (external == null) {
                    result.success(null);
                } else {
                    Map<String, Object> request = new HashMap<>();
                    request.put("id", external.id);
                    if (external.link != null) {
                        request.put("link", external.link);
                    } else {
                        request.put("uri", external.content.toString());
                        request.put("mimeType", external.mimeType);
                    }
                    result.success(request);
                }
                break;
            case "finishExternalOpen":
                ExternalOpen first = externalOpens.peek();
                if (first != null && first.id.equals(call.arguments)) externalOpens.remove();
                result.success(null);
                break;
            case "readExternalContent":
                String uri = call.argument("uri");
                readExternal(uri == null ? null : Uri.parse(uri), call.argument("mimeType"), result);
                break;
            case "openFile":
                openPicker(new Intent(Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*"), OPEN_DOCUMENT, null, result);
                break;
            case "saveFile":
                String name = call.argument("name");
                openPicker(new Intent(Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType(name != null && name.endsWith(".skill")
                                ? "application/vnd.oxwald.skill"
                                : "application/vnd.oxwald.oxibook")
                        .putExtra(Intent.EXTRA_TITLE, name),
                        CREATE_DOCUMENT, call.argument("bytes"), result);
                break;
            case "getOrientation":
                result.success(readOrientation());
                break;
            case "setOrientation":
                String orientation = (String) call.arguments;
                getPreferences(MODE_PRIVATE).edit().putString(ORIENTATION, orientation).apply();
                applyOrientation(orientation);
                result.success(null);
                break;
            case "setImmersive":
                immersive = Boolean.TRUE.equals(call.arguments);
                applyWindowMode();
                result.success(null);
                break;
            case "setBrightness":
                WindowManager.LayoutParams params = getWindow().getAttributes();
                Number brightness = (Number) call.arguments;
                params.screenBrightness = brightness == null
                        ? WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                        : Math.max(0f, Math.min(1f, brightness.floatValue()));
                getWindow().setAttributes(params);
                result.success(null);
                break;
            case "loadState":
                runStorage(result, () -> {
                    byte[] contents = readAtomic(stateFile());
                    return contents == null ? null : new String(contents, StandardCharsets.UTF_8);
                });
                break;
            case "saveState":
                String state = (String) call.arguments;
                runStorage(result, () -> {
                    writeAtomic(stateFile(), state.getBytes(StandardCharsets.UTF_8));
                    return null;
                });
                break;
            case "claimReaderAccount":
                String account = call.arguments();
                if (account == null || !READER_ACCOUNT.matcher(account).matches()) {
                    result.error("invalid_key", "Некорректный владелец данных читалки.", null);
                    break;
                }
                runStorage(result, () -> {
                    AtomicFile owner = new AtomicFile(new File(getFilesDir(), "reader-owner"));
                    byte[] previous = readAtomic(owner);
                    if (previous == null) {
                        writeAtomic(owner, account.getBytes(StandardCharsets.UTF_8));
                        return true;
                    }
                    return account.equals(new String(previous, StandardCharsets.UTF_8));
                });
                break;
            case "loadReaderFile":
                AtomicFile readFile = readerFile((String) call.arguments, result);
                if (readFile != null) {
                    runStorage(result, () -> readAtomic(readFile));
                }
                break;
            case "saveReaderFile":
                AtomicFile writeFile = readerFile(call.argument("key"), result);
                if (writeFile == null) {
                    break;
                }
                byte[] contents = call.argument("contents");
                runStorage(result, () -> {
                    writeAtomic(writeFile, contents);
                    return null;
                });
                break;
            case "cleanupReaderFiles":
            case "cleanupScopedReaderFiles":
                boolean scoped = "cleanupScopedReaderFiles".equals(call.method);
                String scope = scoped ? call.argument("scope") : null;
                List<String> keys = scoped ? call.argument("keys") : call.arguments();
                if (scoped && (scope == null || !READER_SCOPE.matcher(scope).matches())) {
                    result.error("invalid_key", "Некорректный раздел данных читалки.", null);
                    break;
                }
                if (keys == null || keys.stream().anyMatch(key -> !isReaderKey(key))) {
                    result.error("invalid_key", "Недопустимый список записей читалки.", null);
                    break;
                }
                Set<String> activeKeys = new HashSet<>(keys);
                runStorage(result, () -> {
                    cleanupReaderFiles(activeKeys, scope);
                    return null;
                });
                break;
            default:
                result.notImplemented();
        }
    }

    private String readOrientation() {
        return getPreferences(MODE_PRIVATE).getString(ORIENTATION, "system");
    }

    private void applyOrientation(String orientation) {
        switch (orientation) {
            case "portrait":
                setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_PORTRAIT);
                break;
            case "landscape":
                setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE);
                break;
            default:
                setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED);
        }
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) {
            applyWindowMode();
        }
    }

    @SuppressWarnings("deprecation")
    private void applyWindowMode() {
        if (Build.VERSION.SDK_INT >= 30) {
            WindowInsetsController controller = getWindow().getInsetsController();
            if (controller != null) {
                if (immersive) {
                    controller.setSystemBarsBehavior(
                            WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
                    controller.hide(WindowInsets.Type.systemBars());
                } else {
                    controller.show(WindowInsets.Type.systemBars());
                }
            }
            return;
        }
        View decor = getWindow().getDecorView();
        int hideBars = View.SYSTEM_UI_FLAG_FULLSCREEN | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY;
        int flags = decor.getSystemUiVisibility();
        decor.setSystemUiVisibility(immersive ? flags | hideBars : flags & ~hideBars);
    }

    @SuppressWarnings("deprecation")
    private void openPicker(Intent intent, int requestCode, byte[] bytes,
                            MethodChannel.Result result) {
        if (pendingPicker != null) {
            result.error("picker_busy", "Диалог выбора файла уже открыт.", null);
            return;
        }
        pendingPicker = result;
        pendingExport = bytes;
        try {
            startActivityForResult(intent, requestCode);
        } catch (ActivityNotFoundException | SecurityException error) {
            pendingPicker = null;
            pendingExport = null;
            result.error("picker_unavailable", "Системный выбор файлов недоступен.", null);
        }
    }

    @Override
    @SuppressWarnings("deprecation")
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (readerSso != null && readerSso.onActivityResult(requestCode, resultCode, data)) return;
        if (requestCode != OPEN_DOCUMENT && requestCode != CREATE_DOCUMENT) {
            return;
        }
        MethodChannel.Result result = pendingPicker;
        byte[] export = pendingExport;
        pendingPicker = null;
        pendingExport = null;
        if (result == null) {
            return;
        }
        Uri uri = data == null ? null : data.getData();
        if (resultCode != RESULT_OK || uri == null) {
            result.success(requestCode == CREATE_DOCUMENT ? false : null);
        } else if (requestCode == OPEN_DOCUMENT) {
            runStorage(result, () -> readDocument(uri));
        } else {
            runStorage(result, () -> {
                try (OutputStream stream = getContentResolver().openOutputStream(uri, "wt")) {
                    if (stream == null) {
                        throw new IOException("Не удалось открыть файл для записи.");
                    }
                    stream.write(export);
                }
                return true;
            });
        }
    }

    private Map<String, Object> readDocument(Uri uri) throws IOException {
        String name = uri.getLastPathSegment();
        try (Cursor cursor = getContentResolver().query(uri,
                new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (cursor != null && cursor.moveToFirst() && !cursor.isNull(0)) {
                name = cursor.getString(0);
            }
        }
        try (InputStream stream = getContentResolver().openInputStream(uri)) {
            if (stream == null) {
                throw new IOException("Не удалось открыть файл для чтения.");
            }
            Map<String, Object> file = new HashMap<>();
            file.put("name", name == null ? "" : name);
            file.put("mimeType", getContentResolver().getType(uri));
            file.put("bytes", readBytes(stream, IMPORT_LIMIT));
            return file;
        }
    }

    private AtomicFile stateFile() {
        return new AtomicFile(new File(getFilesDir(), "reader-state.json"));
    }

    private AtomicFile readerFile(String key, MethodChannel.Result result) {
        if (!isReaderKey(key)) {
            result.error("invalid_key", "Недопустимое имя записи читалки.", null);
            return null;
        }
        return new AtomicFile(new File(readerDirectory(), "record-" + key + ".bin"));
    }

    private static boolean isReaderKey(String key) {
        return key != null && READER_KEY.matcher(key).matches();
    }

    private File readerDirectory() {
        return new File(getFilesDir(), "reader-objects");
    }

    private void cleanupReaderFiles(Set<String> activeKeys, String scope) throws IOException {
        File directory = readerDirectory().getCanonicalFile();
        File[] files = directory.listFiles();
        if (files == null) {
            return;
        }
        for (File file : files) {
            Matcher match = READER_RECORD.matcher(file.getName());
            if (!match.matches()) continue;
            String key = match.group(1);
            boolean inScope = scope == null
                    ? !SCOPED_READER_KEY.matcher(key).matches()
                    : key.startsWith(scope);
            if (inScope && !activeKeys.contains(key)
                    && file.isFile() && file.getCanonicalFile().equals(file)
                    && !file.delete() && file.exists()) {
                throw new IOException("Не удалось удалить устаревшую запись читалки.");
            }
        }
    }

    private byte[] readAtomic(AtomicFile file) throws IOException {
        try {
            return file.readFully();
        } catch (FileNotFoundException error) {
            if (file.getBaseFile().exists()) {
                throw error;
            }
            return null;
        }
    }

    private void writeAtomic(AtomicFile file, byte[] contents) throws IOException {
        FileOutputStream stream = file.startWrite();
        try {
            stream.write(contents);
            stream.getFD().sync();
            file.finishWrite(stream);
        } catch (IOException error) {
            file.failWrite(stream);
            throw error;
        }
    }

    private static byte[] readBytes(InputStream stream, int limit) throws IOException {
        ByteArrayOutputStream contents = new ByteArrayOutputStream();
        byte[] buffer = new byte[8192];
        int read;
        while ((read = stream.read(buffer)) != -1) {
            if (read > limit - contents.size()) {
                throw new IOException("Размер файла превышает допустимый предел.");
            }
            contents.write(buffer, 0, read);
        }
        return contents.toByteArray();
    }

    private void runStorage(MethodChannel.Result result, StorageOperation operation) {
        STORAGE.execute(() -> {
            try {
                Object value = operation.run();
                runOnUiThread(() -> result.success(value));
            } catch (IOException | RuntimeException error) {
                runOnUiThread(() -> result.error("file_io", error.getLocalizedMessage(), null));
            }
        });
    }

    private interface StorageOperation {
        Object run() throws IOException;
    }
}
