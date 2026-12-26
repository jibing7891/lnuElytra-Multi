import 'dart:io';

import 'package:flutter/material.dart';

import 'components/toast.dart';
import 'services/android_vault.dart';
import 'services/local_vault.dart';
import 'src/rust/frb_generated.dart';
import 'views/responsive_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  // The Rust log stream is process-wide and untagged. Never mix account data.

  AccountVault? vault;
  String? storageWarning;
  try {
    if (Platform.isAndroid) {
      vault = await AndroidVault.open();
    } else if (Platform.isWindows) {
      vault = LocalVault.windows();
    }
  } on LocalVaultException catch (error) {
    storageWarning = error.message;
  }
  runApp(MyApp(vault: vault, storageWarning: storageWarning));
}

class MyApp extends StatelessWidget {
  const MyApp({super.key, this.vault, this.storageWarning});
  final AccountVault? vault;
  final String? storageWarning;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'lnuElytra · 多账号版',
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xff1561bc),
        scaffoldBackgroundColor: Colors.white,
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xff1561bc),
            minimumSize: const Size(64, 44),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          enabledBorder: OutlineInputBorder(
            borderSide: const BorderSide(color: Color(0xffb5c6dc)),
            borderRadius: BorderRadius.circular(10),
          ),
          focusedBorder: OutlineInputBorder(
            borderSide: const BorderSide(color: Color(0xff1561bc), width: 1.5),
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        fontFamily: Platform.isWindows ? '微软雅黑' : null,
      ),
      builder: (context, child) =>
          ToastOverlay(child: child ?? const SizedBox.shrink()),
      home: ResponsiveShell(vault: vault, storageWarning: storageWarning),
    );
  }
}
