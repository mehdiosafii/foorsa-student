import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'src/config.dart';
import 'src/crm_shell.dart';
import 'src/web_view_touch.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // On an iPhone the web view takes its touches straight from iOS
  // (web_view_touch.dart, the same fix as the student app's).
  useUnblockedWebViewTouches();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    // Dark icons over the white launch screen; the page's own colour follows.
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
  ));
  // The shell collects a launch notification while the web view starts.
  runApp(const FoorsaCrmApp());
}

class FoorsaCrmApp extends StatelessWidget {
  const FoorsaCrmApp({super.key, this.initialRoute});

  final String? initialRoute;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Foorsa CRM',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(CrmConfig.navy)),
        useMaterial3: true,
      ),
      home: CrmShell(initialRoute: initialRoute),
    );
  }
}
