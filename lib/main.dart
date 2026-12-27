import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device_services.dart';
import 'home.dart';
import 'items.dart';
import 'settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = AppPreferences(await SharedPreferences.getInstance());
  runApp(MyApp(store: ItemStore(), prefs: prefs, device: DeviceServices()));
}

class MyApp extends StatelessWidget {
  const MyApp({
    super.key,
    required this.store,
    required this.prefs,
    required this.device,
  });
  final ItemStore store;
  final AppPreferences prefs;
  final DeviceServices device;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: prefs,
    builder: (context, _) => MaterialApp(
      title: 'SnapPlan',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'TW'),
      supportedLocales: const [Locale('zh', 'TW')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: prefs.color.seed,
          surface: const Color(0xfff7f8f5),
        ),
        scaffoldBackgroundColor: const Color(0xfff7f8f5),
        useMaterial3: true,
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xfff7f8f5),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          centerTitle: false,
        ),
        cardTheme: CardThemeData(
          color: Colors.white,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          margin: const EdgeInsets.only(bottom: 9),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        ),
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: prefs.color.seed,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            textScaler: prefs.font == AppFont.medium
                ? media.textScaler
                : TextScaler.linear(
                    media.textScaler.scale(16) / 16 * prefs.font.scale,
                  ),
          ),
          child: child!,
        );
      },
      home: SnapHome(store: store, prefs: prefs, device: device),
    ),
  );
}
