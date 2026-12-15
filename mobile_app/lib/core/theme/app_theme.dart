import 'package:flutter/material.dart';

/// Palet warna dan konfigurasi tema utama aplikasi bertema Cobalt Blue.
class AppTheme {
  AppTheme._();

  /// Warna aksen utama Cobalt Blue.
  static const Color cobaltBlue = Color(0xFF0047AB);
  static const Color cobaltLight = Color(0xFF3B82F6);
  static const Color cobaltSoft = Color(0xFF1E3A8A);

  /// Warna latar dan permukaan mode gelap.
  static const Color backgroundDark = Color(0xFF0A0F1E);
  static const Color surfaceDark = Color(0xFF111827);
  static const Color surfaceElevated = Color(0xFF1B2438);
  static const Color borderDark = Color(0xFF28354D);

  /// Warna status koneksi dan indikator.
  static const Color statusConnected = Color(0xFF22C55E);
  static const Color statusConnecting = Color(0xFFF59E0B);
  static const Color statusDisconnected = Color(0xFFEF4444);

  /// Tema gelap default aplikasi.
  static ThemeData get darkTheme {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: cobaltBlue,
      brightness: Brightness.dark,
      primary: cobaltLight,
      onPrimary: Colors.white,
      secondary: cobaltBlue,
      onSecondary: Colors.white,
      surface: surfaceDark,
      onSurface: const Color(0xFFF1F5F9),
      error: statusDisconnected,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: backgroundDark,
      appBarTheme: const AppBarTheme(
        backgroundColor: backgroundDark,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: false,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: surfaceDark,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: borderDark),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surfaceDark,
        indicatorColor: cobaltBlue.withValues(alpha: 0.35),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final isSelected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
            color: isSelected ? Colors.white : const Color(0xFF94A3B8),
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final isSelected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: isSelected ? cobaltLight : const Color(0xFF94A3B8),
          );
        }),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfaceElevated,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: borderDark),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: borderDark),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: cobaltLight, width: 1.5),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: cobaltBlue,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: surfaceElevated,
        contentTextStyle: const TextStyle(color: Colors.white),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
