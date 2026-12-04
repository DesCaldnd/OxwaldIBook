# OxwaldIBook

OxwaldIBook — читалка интерактивных книг для Android. Открывает книги
`.oxibook` из файлового менеджера или через меню «Поделиться». Поддерживает
импорт текстовых EPUB и FB2. Учётная запись OxwaldPass связывает устройства
читателя. После входа книги и сохранения доступны для чтения без сети.

Формат интерактивной книги и команды сборки описаны в
[скилле author-oxibook](skills/author-oxibook/SKILL.md).

## Разработка

Требуются Flutter 3.47.9, Python 3.13, Node.js 24, JDK 17 и Android SDK.
Для проверки браузерной читалки нужен Chrome или Microsoft Edge. Путь
к другому Chromium задаётся переменной `OXIBOOK_BROWSER`.
Перед запуском подготовьте ассет скилла из исходников.

```sh
python -B tools/package_author_skill.py
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
python -B -m unittest discover -s test -p 'test_*.py'
node --test oxibook.test.cjs
flutter build apk --release --no-pub
```

Для разработки на подключённом Android-устройстве запустите `flutter run`.
Эталонные снимки читалки сравниваются попиксельно в Windows. Функциональные
тесты запускаются и на Linux.
Локальная сборка для проверки может использовать неподписанный APK.
Сборку для распространения и защиту ветки описывает
[руководство по выпуску](docs/release.md).

Код распространяется под лицензией [Apache-2.0](LICENSE).
