import 'package:flutter/material.dart';

import 'app.dart';
import 'services/localization.dart';
import 'services/window_close_gateway.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MethodChannelWindowCloseGateway.instance.initialize();
  Localization().useSystemLocale();
  runApp(const S2PassPreviewApp());
}
