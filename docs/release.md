# Выпуск OxwaldIBook

## GitHub

В настройках GitHub импортируйте оба ruleset из
[`.github/rulesets/`](../.github/rulesets/) для `main`. Первый даёт
`DesCaldnd` право обновлять ветку только через PR. Второй требует PR,
успешные проверки `Android and format checks`, `Web reader checks` и
`Windows UI regression`, а также разрешённые обсуждения. Эти требования
применяются ко всем. Сохраняйте автообъединение выключенным. CI для PR
всегда работает на GitHub-hosted runner.

Доверенные проверки на личном раннере выполняет отдельный приватный
репозиторий `OxwaldIBookCI`. Его workflow проверяет только
`DesCaldnd/OxwaldIBook@main`. Раннер регистрируется только в приватном
CI-репозитории, поскольку workflow из публичного форка может сам выбирать
метку раннера.

## Подпись и настройки

Ограничьте GitHub Environment `release` веткой `main`. Настройте
следующие секреты окружения.

| Секрет | Значение |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | Существующее хранилище ключа OxwaldIBook в base64 |
| `ANDROID_KEYSTORE_PASSWORD` | Пароль хранилища |
| `ANDROID_KEY_ALIAS` | Псевдоним ключа |
| `ANDROID_KEY_PASSWORD` | Пароль ключа |
| `OXWALD_RELEASE_SIGNING_SEED` | 32 байта закрытого seed Ed25519 в base64 |
| `OXWALD_PASS_RELEASE_TOKEN` | Выделенный Bearer-токен CI для `AppsService/PublishRelease` |

Текущий OxwaldPass не выдаёт токены через grant `client_credentials`.
Для публикации нужен действующий токен ECOSYSTEM к моменту
запуска задания `publish`.

Задайте переменную репозитория `OXWALD_RELEASE_PUBLIC_KEY` с 32 байтами
соответствующего открытого ключа Ed25519 в base64. Этот ключ встраивается
в APK как параметр Flutter. Сохраняйте ключ для проверки последующих
релизов уже установленными версиями. CI проверяет, что APK подписан тем
же Android-сертификатом, что выпуски 1.0.0 и 1.1.0.

## Выпуск

1. Проведите через PR новую стабильную версию в `pubspec.yaml`.
   Android build number должен быть больше номера предыдущего APK.
2. Запустите **Release Android** на `main` от имени `DesCaldnd`.
   По умолчанию запуск формирует артефакт проверки. Для публичного
   выпуска включите `OXWALD_RELEASE_ENABLED=true` и вход `publish`.
3. Workflow публикует `OxwaldIBook-android.apk`, `SHA256SUMS` и
   `OxwaldIBook-android.apk.sig` в GitHub Releases. Затем регистрирует
   URL того же APK в OxwaldPass для приложения `oxwald.ibook`.

`SHA256SUMS` содержит 64 строчных шестнадцатеричных символа, два
пробела, имя APK и перевод строки LF. Файл `.sig` содержит ровно 64
сырых байта подписи Ed25519 **32 сырых байтов SHA-256 APK**. В RPC
`AppRelease.sha256` передаётся хеш в hex, а в
`AppRelease.signature_ed25519` — сырые байты подписи. Подпись Android
APK действует независимо и проверяется при установке обновления.
