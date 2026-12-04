import 'dart:async';

import 'package:flutter/material.dart';
import 'package:oxwald_design/oxwald_design.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../ecosystem/reader_account.dart';
import 'styles.dart';

class ReaderLogin extends StatefulWidget {
  const ReaderLogin({super.key, required this.account});

  final ReaderAccount account;

  @override
  State<ReaderLogin> createState() => _ReaderLoginState();
}

class _ReaderLoginState extends State<ReaderLogin> {
  final _identifier = TextEditingController();
  final _password = TextEditingController();
  final _totp = TextEditingController();
  String? _validationError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.account.canOfferSavedCredential) {
        unawaited(widget.account.tryAvailableCredential());
      }
    });
  }

  @override
  void dispose() {
    _identifier.dispose();
    _password.dispose();
    _totp.dispose();
    super.dispose();
  }

  void _clearValidation(String _) {
    if (_validationError != null) {
      setState(() => _validationError = null);
    }
  }

  void _cancel() {
    _password.clear();
    _totp.clear();
    _clearValidation('');
    widget.account.cancelSignIn();
  }

  Future<void> _submitPassword() async {
    final account = widget.account;
    if (account.busy) return;
    final identifier = _identifier.text.trim();
    final password = _password.text;
    final totp = _totp.text.replaceAll(RegExp(r'\s+'), '');
    if (identifier.isEmpty || password.isEmpty) {
      setState(() => _validationError = 'Введите логин или email и пароль');
      return;
    }
    if (account.needsTotp && !RegExp(r'^\d{6}$').hasMatch(totp)) {
      setState(() => _validationError = 'Введите шестизначный код');
      return;
    }
    _clearValidation('');
    FocusScope.of(context).unfocus();
    await account.signInWithPassword(
      identifier,
      password,
      totp: account.needsTotp ? totp : null,
    );
    if (!mounted || !identical(account, widget.account)) return;
    _totp.clear();
    if (!account.needsTotp) _password.clear();
  }

  Future<void> _submitPasskey() async {
    final account = widget.account;
    if (account.busy) return;
    _clearValidation('');
    FocusScope.of(context).unfocus();
    final identifier = _identifier.text.trim();
    await account.signInWithPasskey(
      identifier: identifier.isEmpty ? null : identifier,
    );
  }

  Widget _passwordForm(ReaderAccount account) {
    final needsTotp = account.needsTotp;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (needsTotp)
          OxwaldTextField(
            key: const ValueKey('reader-login-totp'),
            controller: _totp,
            label: 'Код из приложения-аутентификатора',
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.go,
            autofocus: true,
            enabled: !account.busy,
            onChanged: _clearValidation,
            onSubmitted: (_) => unawaited(_submitPassword()),
          )
        else ...[
          OxwaldTextField(
            key: const ValueKey('reader-login-identifier'),
            controller: _identifier,
            label: 'Логин или email',
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            enabled: !account.busy,
            onChanged: _clearValidation,
          ),
          const SizedBox(height: 10),
          OxwaldTextField(
            key: const ValueKey('reader-login-password'),
            controller: _password,
            label: 'Пароль',
            obscureText: true,
            textInputAction: TextInputAction.go,
            enabled: !account.busy,
            onChanged: _clearValidation,
            onSubmitted: (_) => unawaited(_submitPassword()),
          ),
        ],
        const SizedBox(height: 12),
        FilledButton(
          onPressed: account.busy ? null : _submitPassword,
          child: Text(needsTotp ? 'Подтвердить' : 'Войти'),
        ),
        if (needsTotp || account.busy)
          TextButton(onPressed: _cancel, child: const Text('Отмена'))
        else ...[
          OutlinedButton.icon(
            onPressed: _submitPasskey,
            icon: const Icon(Icons.key_rounded),
            label: const Text('Войти с ключом доступа'),
          ),
          TextButton(
            onPressed: account.signIn,
            child: const Text('Войти через OxwaldPass'),
          ),
          TextButton(
            onPressed: () => account.signIn(qrOnly: true),
            child: const Text('Войти по QR-коду с другого устройства'),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    final grant = account.grant;
    final error = _validationError ?? account.error;
    final passkeyStatus = switch (account.passkeyStage) {
      ReaderPasskeyStage.requesting => 'Запрашиваем проверку ключа',
      ReaderPasskeyStage.choosing => 'Подтвердите выбор ключа в Android',
      ReaderPasskeyStage.confirming => 'Проверяем ответ ключа в OxwaldPass',
      ReaderPasskeyStage.waitingForToken => 'Ключ подтверждён. Получаем сеанс',
      ReaderPasskeyStage.openingSession => 'Открываем сеанс OxwaldPass',
      null => null,
    };
    return ReaderScaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'OxwaldIBook',
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 12),
                  if (grant == null) ...[
                    if (account.busy) ...[
                      const LinearProgressIndicator(),
                      if (passkeyStatus != null)
                        Semantics(liveRegion: true, child: Text(passkeyStatus)),
                      const SizedBox(height: 12),
                    ],
                    _passwordForm(account),
                  ] else ...[
                    const Text('Подтвердите новый вход и сверьте код'),
                    const SizedBox(height: 8),
                    SelectableText(
                      grant.userCode,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    Center(
                      child: QrImageView(
                        data: grant.url.toString(),
                        size: 176,
                        backgroundColor: Colors.white,
                        semanticsLabel: 'QR-код подтверждения входа',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextButton(onPressed: _cancel, child: const Text('Отмена')),
                  ],
                  if (error != null) ...[
                    const SizedBox(height: 12),
                    Semantics(liveRegion: true, child: Text(error)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
