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
  final manualPasskeys = <String?>[];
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
  Future<void> signInWithPasskey({
    String? identifier,
    bool immediatelyAvailable = false,
  }) async {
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
    'offers the saved credential automatically once and keeps manual entry',
    (tester) async {
      final account = _LoginAccount();
      addTearDown(account.dispose);
      await _launch(tester, account);
      expect(account.automaticAttempts, 1);
      expect(_field('identifier'), findsOneWidget);
      expect(_field('password'), findsOneWidget);
      expect(find.textContaining('браузер'), findsNothing);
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
