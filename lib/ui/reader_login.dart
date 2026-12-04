import 'package:flutter/material.dart';
import 'package:oxwald_design/oxwald_design.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../ecosystem/reader_account.dart';
import 'styles.dart';

class ReaderLogin extends StatelessWidget {
  const ReaderLogin({super.key, required this.account});

  final ReaderAccount account;

  @override
  Widget build(BuildContext context) {
    final grant = account.grant;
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
                    OxwaldSsoButton(
                      onPressed: account.busy ? null : account.signIn,
                      label: 'Войти через OxwaldPass',
                      isLoading: account.busy,
                    ),
                    TextButton(
                      onPressed: account.busy
                          ? null
                          : () => account.signIn(browserOnly: true),
                      child: const Text('Войти в браузере или по QR-коду'),
                    ),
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
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: account.openVerification,
                      child: const Text('Открыть OxwaldPass в браузере'),
                    ),
                    TextButton(
                      onPressed: account.cancelSignIn,
                      child: const Text('Отмена'),
                    ),
                  ],
                  if (account.error case final message?)
                    Semantics(liveRegion: true, child: Text(message)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
