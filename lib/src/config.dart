/// Central configuration for the Foorsa Student shell, and for the public app
/// made from the same source, Foorsa: Study in China (public-app/README.md).
library;

class AppConfig {
  AppConfig._();

  /// Whether this build is the public app, Foorsa: Study in China: anyone signs
  /// up in it, and a Foorsa student who signs in has their file as in Foorsa
  /// Student. `public-app/apply.py` turns the default on in the checkout it
  /// builds from; `--dart-define=FOORSA_PUBLIC_APP=true` does the same for a
  /// test or a run on a phone.
  static const bool publicApp =
      bool.fromEnvironment('FOORSA_PUBLIC_APP', defaultValue: false);

  /// The name under this app's icon, as its messages say it.
  static const String appName = publicApp ? 'Foorsa' : 'Foorsa Student';

  /// The student portal this shell wraps.
  // Staging builds can point at a preview portal without editing production.
  static const String baseUrl = String.fromEnvironment(
    'FOORSA_PORTAL_URL', defaultValue: 'https://student.foorsa.ma',
  );

  /// Hosts that stay inside the WebView. Anything else opens externally.
  static const List<String> internalHosts = <String>[
    'student.foorsa.ma',
    'foorsa.ma',
    'www.foorsa.ma',
  ];
  static const List<String> internalHostSuffixes = <String>[
    '.foorsa.ma',
    '.supabase.co',
    '.vercel.app',
  ];

  /// User-Agent product so the portal can detect the native shell. The public
  /// app adds its own (`PUBLIC_APP_PRODUCT` in foorsa-reward's freeVersion.ts),
  /// which is what makes the portal offer a free account.
  static const String userAgentProduct =
      publicApp ? 'FoorsaStudentApp FoorsaStudyApp' : 'FoorsaStudentApp';

  /// JS bridge handler name (kept identical to the team app contract).
  static const String bridgeName = 'FoorsaBridge';

  static const int brandColorValue = 0xFF183250;
}
