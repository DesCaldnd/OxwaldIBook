package ru.oxwald.oxwaldibook;

import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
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
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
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
    private static final Pattern READER_KEY = Pattern.compile("[a-zA-Z0-9][a-zA-Z0-9._-]{0,191}");
    private static final Pattern READER_RECORD = Pattern.compile(
            "record-(" + READER_KEY.pattern() + ")\\.bin(?:\\.(?:bak|new))?");
    // Serialize files across activity instances when Android recreates the window.
    private static final ExecutorService STORAGE = Executors.newSingleThreadExecutor();

    private MethodChannel.Result pendingPicker;
    private byte[] pendingExport;
    private boolean immersive;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        applyOrientation(readOrientation());
    }

    @Override
    public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), CHANNEL)
                .setMethodCallHandler(this::handleCall);
    }

    private void handleCall(MethodCall call, MethodChannel.Result result) {
        switch (call.method) {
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
                List<String> keys = call.arguments();
                if (keys == null || keys.stream().anyMatch(key -> !isReaderKey(key))) {
                    result.error("invalid_key", "Недопустимый список записей читалки.", null);
                    break;
                }
                Set<String> activeKeys = new HashSet<>(keys);
                runStorage(result, () -> {
                    cleanupReaderFiles(activeKeys);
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

    private void cleanupReaderFiles(Set<String> activeKeys) throws IOException {
        File directory = readerDirectory().getCanonicalFile();
        File[] files = directory.listFiles();
        if (files == null) {
            return;
        }
        for (File file : files) {
            Matcher match = READER_RECORD.matcher(file.getName());
            if (match.matches() && !activeKeys.contains(match.group(1))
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
