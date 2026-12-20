import 'package:flutter/material.dart';

import '../api.dart';

/// Switches between day and night mode.
class ThemeButton extends StatelessWidget {
  const ThemeButton({super.key, required this.api});

  final Api api;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return IconButton(
      tooltip: dark ? 'Day mode' : 'Night mode',
      onPressed: () => api.setDarkMode(!dark),
      icon: Icon(dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
    );
  }
}
