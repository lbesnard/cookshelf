import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'downloads.dart';
import 'screens/library_screen.dart';
import 'screens/login_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  pdfrxFlutterInitialize();
  runApp(CookShelfApp(api: Api(await SharedPreferences.getInstance())));
}

class CookShelfApp extends StatelessWidget {
  const CookShelfApp({super.key, required this.api});

  final Api api;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: api,
      builder: (context, _) => MaterialApp(
        // A new navigator on login/logout, so no old screen stays on top.
        key: ValueKey(api.loggedIn),
        title: 'CookShelf',
        scaffoldMessengerKey: messengerKey,
        theme: ThemeData(colorSchemeSeed: const Color(0xFFB5651D)),
        darkTheme: ThemeData(
          colorSchemeSeed: const Color(0xFFB5651D),
          brightness: Brightness.dark,
        ),
        themeMode: api.themeMode,
        home: api.loggedIn ? LibraryScreen(api: api) : LoginScreen(api: api),
      ),
    );
  }
}
