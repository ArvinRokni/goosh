import 'package:flutter/material.dart';

import 'src/ui/host_home_page.dart';

void main() {
  runApp(const GooshApp());
}

class GooshApp extends StatelessWidget {
  const GooshApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'گوش',
      theme: ThemeData(
        colorSchemeSeed: Colors.deepPurple,
        useMaterial3: true,
        fontFamily: 'Vazirmatn',
      ),
      builder: (context, child) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: child!,
        );
      },
      home: const HostHomePage(),
    );
  }
}
