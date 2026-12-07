import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;

/// One set of colours for the whole app (C15). No red in any of them: problems are shown in
/// gold (dark amber on the light theme) with an icon. Only the dark theme uses the teal accent.
class Palette {
  final String id;
  final Brightness brightness;
  final Color bg, card, card2, line, grid, text, dim, teal, onTeal, gold, onGold, green, navy, navyText, goldBox, sky, fig, prop;
  const Palette({
    required this.id,
    required this.brightness,
    required this.bg,
    required this.card,
    required this.card2,
    required this.line,
    required this.grid,
    required this.text,
    required this.dim,
    required this.teal,
    required this.onTeal,
    required this.gold,
    required this.onGold,
    required this.green,
    required this.navy,
    required this.navyText,
    required this.goldBox,
    required this.sky,
    required this.fig,
    required this.prop,
  });
}

/// The dark theme (the default): the colours from the mockups, unchanged.
const darkPalette = Palette(
  id: 'dark',
  brightness: Brightness.dark,
  bg: Color(0xFF0F1418),
  card: Color(0xFF182129),
  card2: Color(0xFF202C36),
  // borders and outlines: 3:1 or more on bg, card and card2 (F362; was #2C3A46, 1.2-1.6:1)
  line: Color(0xFF667C8E),
  // chart grid lines and painted bands, which should stay quiet behind the data
  grid: Color(0xFF2C3A46),
  text: Color(0xFFE8EEF2),
  dim: Color(0xFF93A4B1),
  teal: Color(0xFF3FB950), // the accent: green, not teal (owner: no teal in FightMilk)
  onTeal: Color(0xFF06240F),
  gold: Color(0xFFF2C14E),
  onGold: Color(0xFF2A1F00),
  green: Color(0xFF7BD389),
  navy: Color(0xFF1D3557),
  navyText: Color(0xFFCFE3FF),
  goldBox: Color(0xFF3B2F0B),
  sky: Color(0xFF8ECAE6),
  fig: Color(0xFFDFE7EC),
  prop: Color(0xFF5B6B77),
);

/// The light theme, for sunlight: dark text on white cards, a blue accent (no teal), dark amber
/// for problems (gold text can't be read on white). Text 4.5:1 or more on bg, card and card2.
const lightPalette = Palette(
  id: 'light',
  brightness: Brightness.light,
  bg: Color(0xFFF2F5F7),
  card: Color(0xFFFFFFFF),
  card2: Color(0xFFE3E9EE),
  line: Color(0xFF6A7B88),
  grid: Color(0xFFD3DBE1),
  text: Color(0xFF111A21),
  dim: Color(0xFF46535E),
  teal: Color(0xFF1F5FAF),
  onTeal: Color(0xFFFFFFFF),
  gold: Color(0xFF7A4F00),
  onGold: Color(0xFFFFFFFF),
  green: Color(0xFF1B6E34),
  navy: Color(0xFFDCE8F6),
  navyText: Color(0xFF16345A),
  goldBox: Color(0xFFFBEFD0),
  sky: Color(0xFF1D5C8C),
  fig: Color(0xFF2A3640),
  prop: Color(0xFF8A99A5),
);

/// The high-contrast theme, for low vision: white on black, bright colours, strong outlines,
/// a light-blue accent (no teal). Text 7:1 or more on bg, card and card2.
const contrastPalette = Palette(
  id: 'contrast',
  brightness: Brightness.dark,
  bg: Color(0xFF000000),
  card: Color(0xFF111111),
  card2: Color(0xFF1F1F1F),
  line: Color(0xFFD0D8DE),
  grid: Color(0xFF5C666E),
  text: Color(0xFFFFFFFF),
  dim: Color(0xFFDCE2E6),
  teal: Color(0xFF8CCBFF),
  onTeal: Color(0xFF000000),
  gold: Color(0xFFFFD84D),
  onGold: Color(0xFF000000),
  green: Color(0xFF8EF5A2),
  navy: Color(0xFF0B2547),
  navyText: Color(0xFFFFFFFF),
  goldBox: Color(0xFF2E2400),
  sky: Color(0xFFB5E2FF),
  fig: Color(0xFFFFFFFF),
  prop: Color(0xFFA0ACB5),
);

/// Settings → Display → Theme: the stored ids and the names shown.
const themeNames = {'dark': 'Dark', 'light': 'Light', 'contrast': 'High contrast'};

Palette paletteFor(String id) => switch (id) { 'light' => lightPalette, 'contrast' => contrastPalette, _ => darkPalette };

/// The theme in use. The app listens to it and redraws every screen when it changes.
final ValueNotifier<Palette> currentPalette = ValueNotifier(darkPalette);

/// Puts the theme with this id into effect (an unknown id gives the dark theme).
void useTheme(String id) => currentPalette.value = paletteFor(id);

/// The colours of the theme in use. Read them in build methods, never keep them in a const.
class C {
  static Palette get p => currentPalette.value;
  static Color get bg => p.bg;
  static Color get card => p.card;
  static Color get card2 => p.card2;
  static Color get line => p.line;
  static Color get grid => p.grid;
  static Color get text => p.text;
  static Color get dim => p.dim;
  static Color get teal => p.teal;
  static Color get onTeal => p.onTeal;
  static Color get gold => p.gold;
  static Color get onGold => p.onGold;
  static Color get green => p.green;
  static Color get navy => p.navy;
  static Color get navyText => p.navyText;
  static Color get goldBox => p.goldBox;
  static Color get sky => p.sky;
  static Color get fig => p.fig;
  static Color get prop => p.prop;
}

/// Text on a coloured fill (a plate, a bar): the theme's text colour, or on the light and
/// high-contrast themes whichever of text and background reads better on [fill].
Color onFill(Color fill) {
  if (identical(C.p, darkPalette)) return C.text; // the dark theme as it always was
  double ratio(Color x) {
    final a = x.computeLuminance(), f = fill.computeLuminance();
    return (math.max(a, f) + 0.05) / (math.min(a, f) + 0.05);
  }

  return ratio(C.text) >= ratio(C.bg) ? C.text : C.bg;
}

/// Marks every widget below [root] to build again and every painter to paint again, so colours
/// read from [C] follow a theme change straight away (without leaving the screen you are on).
void redrawAll(Element root) {
  void visit(Element e) {
    e.markNeedsBuild();
    final r = e.renderObject;
    if (r != null && r.attached) r.markNeedsPaint();
    e.visitChildren(visit);
  }

  root.visitChildren(visit);
}

ThemeData buildTheme() {
  final p = C.p, dark = p.brightness == Brightness.dark;
  final scheme = (dark ? ColorScheme.dark : ColorScheme.light)(
    primary: p.teal,
    onPrimary: p.onTeal,
    secondary: p.gold,
    onSecondary: p.onGold,
    surface: p.bg,
    onSurface: p.text,
    surfaceContainerHighest: p.card2,
    surfaceContainerHigh: p.card,
    surfaceContainer: p.card,
    outline: p.line,
    error: p.gold,
    onError: p.onGold,
  );
  final base = ThemeData(colorScheme: scheme, useMaterial3: true, brightness: p.brightness, fontFamily: 'Roboto');
  return base.copyWith(
    scaffoldBackgroundColor: C.bg,
    cardTheme: CardThemeData(color: C.card, elevation: 0, margin: const EdgeInsets.only(bottom: 10), shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14)))),
    // the status bar icons dark on the light theme (the dark themes keep the platform's own)
    appBarTheme: AppBarTheme(backgroundColor: C.bg, foregroundColor: C.text, elevation: 0, scrolledUnderElevation: 0, systemOverlayStyle: dark ? null : SystemUiOverlayStyle.dark),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: C.card,
      indicatorColor: C.teal.withValues(alpha: .22),
      labelTextStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 52),
        textStyle: const TextStyle(fontFamily: 'Roboto', fontSize: 16, fontWeight: FontWeight.w700),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48), foregroundColor: C.text, side: BorderSide(color: C.line), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: C.card2,
      selectedColor: C.teal,
      side: BorderSide.none,
      shape: const StadiumBorder(),
      labelStyle: const TextStyle(fontFamily: 'Roboto', fontSize: 14),
      checkmarkColor: C.onTeal,
    ),
    snackBarTheme: SnackBarThemeData(backgroundColor: C.card2, contentTextStyle: TextStyle(color: C.text), behavior: SnackBarBehavior.floating),
    inputDecorationTheme: InputDecorationTheme(filled: true, fillColor: C.card2, border: const OutlineInputBorder(borderSide: BorderSide.none, borderRadius: BorderRadius.all(Radius.circular(10)))),
    dividerTheme: DividerThemeData(color: C.line),
  );
}
