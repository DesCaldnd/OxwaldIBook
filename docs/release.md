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
репозиторий `OxwaldIBookCI`. Храните копию
[workflow](../.github/trusted-ci/ci.yml) в его `.github/workflows/ci.yml`.
Он принимает запуск владельца с `main` приватного репозитория и проверяет
исходники `DesCaldnd/OxwaldIBook@main`. Личный раннер зарегистрирован
только в приватном репозитории.

## Подпись и настройки

Настройте секреты в приватном `OxwaldIBookCI`.

| Секрет | Значение |
|---|---|
| `IBOOK_RELEASE_KEYSTORE_BASE64` | Существующее хранилище PKCS#12 OxwaldIBook в base64 |
| `IBOOK_RELEASE_STORE_PASSWORD` | Пароль хранилища |
| `OXWALD_RELEASE_SIGNING_SEED` | 32 байта закрытого seed Ed25519 в base64 |
| `OXWALDIBOOK_GITHUB_RELEASE_TOKEN` | Fine-grained токен с `Contents: write` только для `DesCaldnd/OxwaldIBook` |
| `OXWALD_PASS_RELEASE_TOKEN` | Короткоживущий Bearer-токен уровня ECOSYSTEM для `AppsService/PublishRelease` |

Текущий OxwaldPass не выдаёт токены через grant `client_credentials`.
Для публикации нужен токен ECOSYSTEM, действующий до шага регистрации.
Перед запуском проверьте, что OxwaldPass уже возвращает полную
регистрацию `oxwald.ibook` с Android-пакетом `ru.oxwald.oxwaldibook`.

В приватном CI задайте переменную `OXWALD_RELEASE_PUBLIC_KEY` с 32 байтами
соответствующего открытого ключа Ed25519 в base64. Этот ключ встраивается в
APK как параметр Flutter. Установленные версии доверяют обновлениям с тем
же ключом. CI проверяет точный Android-сертификат исходных выпусков,
идентификатор пакета, номер и имя версии и наличие ARM32, ARM64 и x86-64
в одном APK.

## Выпуск

1. Проведите через PR новую стабильную версию в `pubspec.yaml`.
   Android build number должен быть больше номера предыдущего APK,
   включая установленную проверочную сборку с номером 3.
2. Запустите **Trusted Android CI** на `main` приватного репозитория от
   имени `DesCaldnd`, с `source_checks=true` и `release_mode=package`.
   Задание собирает приватный артефакт `trusted-release-android` с
   подписанным APK и файлом `SOURCE_COMMIT`.
3. Для публичного выпуска задайте `OXWALD_RELEASE_ENABLED=true` и
   запустите то же задание с `release_mode=publish`. Чтобы использовать
   уже проверенный артефакт, передайте номер его запуска в `resume_run_id`.
   Для сборки, подписи и публикации за один запуск оставьте поле пустым.
4. Workflow публикует `OxwaldIBook-android.apk`, `SHA256SUMS` и
   `OxwaldIBook-android.apk.sig` в GitHub Releases, сверяет APK по его
   публичному URL, регистрирует тот же URL в OxwaldPass и проверяет ответ
   `CheckUpdates` для установленного предыдущего build number.

После сбоя регистрации используйте `resume_run_id` исходного запуска,
пока доступен артефакт и та же версия в `main`. Задание сверит уже
опубликованные файлы побайтно и повторит регистрацию. Если публикация уже
началась, а `main` продвинулся, владелец может повторить её локально из
исходного коммита, на который указывает тег. Для локального запуска нужны
Android Build Tools 36.0.0, Flutter, Bash, `curl`, `gh` с доступом на
публикацию и те же переменные OxwaldPass. В примере `dist` содержит
файлы скачанного приватного артефакта.

```bash
bash tools/release_android.sh preflight dist
bash tools/publish_github_release.sh dist
bash tools/release_android.sh publish dist
```

`SHA256SUMS` содержит 64 строчных шестнадцатеричных символа, два
пробела, имя APK и перевод строки LF. Файл `.sig` содержит ровно 64
сырых байта подписи Ed25519 **32 сырых байтов SHA-256 APK**. В RPC
`AppRelease.sha256` передаётся хеш в hex, а в
`AppRelease.signature_ed25519` — сырые байты подписи. Подпись Android
APK действует независимо и проверяется при установке обновления.

## Центр обновлений OxwaldPass

В OxwaldPass 0.1.5 экран «Центр обновлений» показывает только обновления
самого OxwaldPass. Он запрашивает последний релиз `DesCaldnd/OxwaldPass`
на GitHub. Экран каталога получает манифесты экосистемы отдельно. После
публикации APK сервис `AppsService.CheckUpdates` выдаёт метаданные
OxwaldIBook зарегистрированным клиентам, которые запрашивают обновления
для `oxwald.ibook`. Для установки OxwaldIBook прямо из центра обновлений
нужно подключить этот запрос и доверенную проверку APK в OxwaldPass.
Работа отслеживается в [OxwaldPass #17](https://github.com/DesCaldnd/OxwaldPass/issues/17).
