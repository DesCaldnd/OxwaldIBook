import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/ecosystem/reader_account.dart';
import 'package:oxwaldibook/ui/reader_login.dart';
import 'package:oxwaldibook/ui/styles.dart';

class _LoginAccount extends ReaderAccount {
  bool offer = true;
  bool secondFactorRequired = false;
  ReaderPasskeyStage? _stage;
  int automaticAttempts = 0;
  int cancellations = 0;
  final brokerRequests = <bool>[];
  final manualPasskeys = <String>[];
  final passwordRequests = <(String, String, String?)>[];

  @override
  bool get canOfferSavedCredential => offer;

  @override
  bool get needsTotp => secondFactorRequired;
  @override
  bool get busy => _stage != null;
  @override
  ReaderPasskeyStage? get passkeyStage => _stage;

  void showStage(ReaderPasskeyStage stage) {
    _stage = stage;
    notifyListeners();
  }

  @override
  Future<void> tryAvailableCredential() async {
    automaticAttempts++;
    offer = false;
    notifyListeners();
  }

  @override
  Future<void> signIn({bool qrOnly = false}) async {
    brokerRequests.add(qrOnly);
  }

  @override
  Future<void> signInWithPasskey({required String identifier}) async {
    manualPasskeys.add(identifier);
  }

  @override
  Future<void> signInWithPassword(
    String identifier,
    String password, {
    String? totp,
  }) async {
    passwordRequests.add((identifier, password, totp));
    secondFactorRequired = totp == null;
    notifyListeners();
  }

  @override
  void cancelSignIn() {
    secondFactorRequired = false;
    cancellations++;
    notifyListeners();
  }
}

Future<void> _launch(WidgetTester tester, _LoginAccount account) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: appTheme(),
      home: ListenableBuilder(
        listenable: account,
        builder: (_, _) => ReaderLogin(account: account),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _field(String key) => find.descendant(
  of: find.byKey(ValueKey('reader-login-$key')),
  matching: find.byType(TextField),
);

Future<void> _press(WidgetTester tester, String label) async {
  final control = find.text(label);
  await tester.ensureVisible(control);
  await tester.pumpAndSettle();
  await tester.tap(control);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'puts OxwaldPass first and keeps lower-emphasis fallback controls',
    (tester) async {
      final account = _LoginAccount()..offer = false;
      addTearDown(account.dispose);
      final semantics = tester.ensureSemantics();
      await _launch(tester, account);

      final primary = find.widgetWithText(
        FilledButton,
        'Войти через OxwaldPass',
      );
      final password = find.widgetWithText(OutlinedButton, 'Войти');
      final passkey = find.widgetWithText(TextButton, 'Войти с ключом доступа');
      final qr = find.widgetWithText(
        TextButton,
        'Войти по QR-коду с другого устройства',
      );
      try {
        expect(find.bySemanticsLabel('Войти через OxwaldPass'), findsOneWidget);
      } finally {
        semantics.dispose();
      }
      expect(tester.getSize(primary).height, greaterThanOrEqualTo(56));
      expect(
        tester.getTopLeft(primary).dy,
        lessThan(tester.getTopLeft(_field('identifier')).dy),
      );
      expect(
        tester.getTopLeft(password).dy,
        lessThan(tester.getTopLeft(passkey).dy),
      );
      expect(tester.getTopLeft(passkey).dy, lessThan(tester.getTopLeft(qr).dy));

      await _press(tester, 'Войти через OxwaldPass');
      await _press(tester, 'Войти по QR-коду с другого устройства');
      expect(account.brokerRequests, [false, true]);

      account.showStage(ReaderPasskeyStage.requesting);
      await tester.pump();
      for (final finder in [primary, password, passkey, qr]) {
        expect(tester.widget<ButtonStyleButton>(finder).onPressed, isNull);
      }
      expect(find.text('Отмена'), findsOneWidget);
    },
  );

  testWidgets('distinguishes Android selection from approved session waiting', (
    tester,
  ) async {
    final account = _LoginAccount()..offer = false;
    addTearDown(account.dispose);
    await _launch(tester, account);
    account.showStage(ReaderPasskeyStage.choosing);
    await tester.pump();
    expect(find.text('Подтвердите выбор ключа в Android'), findsOneWidget);
    account.showStage(ReaderPasskeyStage.waitingForToken);
    await tester.pump();
    expect(find.text('Ключ подтверждён. Получаем сеанс'), findsOneWidget);
    expect(find.text('Подтвердите выбор ключа в Android'), findsNothing);
  });

  testWidgets(
    'offers the Pass broker once and asks for an account before opening the key picker',
    (tester) async {
      final account = _LoginAccount();
      addTearDown(account.dispose);
      await _launch(tester, account);
      expect(account.automaticAttempts, 1);
      expect(_field('identifier'), findsOneWidget);
      expect(_field('password'), findsOneWidget);
      expect(find.textContaining('браузер'), findsNothing);
      await _press(tester, 'Войти с ключом доступа');
      expect(
        find.text('Введите логин или email для входа с ключом'),
        findsOneWidget,
      );
      expect(account.manualPasskeys, isEmpty);
      expect(
        tester.widget<TextField>(_field('identifier')).focusNode!.hasFocus,
        isTrue,
      );
      await tester.enterText(_field('identifier'), 'reader@example.test ');
      await _press(tester, 'Войти с ключом доступа');
      expect(account.manualPasskeys, ['reader@example.test']);
      expect(account.automaticAttempts, 1);
    },
  );

  testWidgets('validates and submits password and TOTP inside the app', (
    tester,
  ) async {
    final account = _LoginAccount()..offer = false;
    addTearDown(account.dispose);
    await _launch(tester, account);
    expect(account.automaticAttempts, 0);
    await _press(tester, 'Войти');
    expect(find.text('Введите логин или email и пароль'), findsOneWidget);
    expect(account.passwordRequests, isEmpty);
    await tester.enterText(_field('identifier'), 'reader@example.test');
    await tester.enterText(_field('password'), ' local test password ');
    await _press(tester, 'Войти');
    expect(account.passwordRequests, [
      ('reader@example.test', ' local test password ', null),
    ]);
    expect(_field('totp'), findsOneWidget);
    await tester.enterText(_field('totp'), '012345');
    await _press(tester, 'Подтвердить');
    expect(account.passwordRequests.last, (
      'reader@example.test',
      ' local test password ',
      '012345',
    ));
    expect(
      tester.widget<TextField>(_field('password')).controller!.text,
      isEmpty,
    );
    expect(find.textContaining('браузер'), findsNothing);
  });

  testWidgets('cancelling TOTP clears the typed password', (tester) async {
    final account = _LoginAccount()..offer = false;
    addTearDown(account.dispose);
    await _launch(tester, account);
    await tester.enterText(_field('identifier'), 'reader');
    await tester.enterText(_field('password'), 'local test password');
    await _press(tester, 'Войти');
    await _press(tester, 'Отмена');
    expect(account.cancellations, 1);
    expect(
      tester.widget<TextField>(_field('password')).controller!.text,
      isEmpty,
    );
  });
}
