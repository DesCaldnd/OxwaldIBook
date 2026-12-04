import 'package:flutter/material.dart';

import 'ecosystem/reader_account.dart';
import 'ui/app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(OxwaldIBookApp(account: ReaderAccount()));
}
