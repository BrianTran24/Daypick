import 'package:flutter/material.dart';

/// Colors from windows/app/style.css, for light and dark appearance.
class Palette {
  const Palette({
    required this.brand,
    required this.orange,
    required this.on,
    required this.bg,
    required this.side,
    required this.col,
    required this.card,
    required this.soft,
    required this.fg,
    required this.sub,
    required this.line,
    required this.green,
    required this.red,
    required this.yellow,
    required this.blue,
    required this.dark,
  });
  final Color brand, orange, on, bg, side, col, card, soft, fg, sub, line, green, red, yellow, blue;
  final bool dark;

  static const light = Palette(
    brand: Color(0xFFEE791B),
    orange: Color(0xFFC15D11),
    on: Color(0xFFFFF0DC),
    bg: Color(0xFFF8F8FA),
    side: Colors.white,
    col: Color(0xFFEFF0F3),
    card: Colors.white,
    soft: Color(0xFFF3F4F6),
    fg: Color(0xFF27282C),
    sub: Color(0xFF6C707C),
    line: Color(0xFFE5E6EB),
    green: Color(0xFF349C72),
    red: Color(0xFFDB5158),
    yellow: Color(0xFFD8A01B),
    blue: Color(0xFF5788D6),
    dark: false,
  );

  static const darkTheme = Palette(
    brand: Color(0xFFE8AB36),
    orange: Color(0xFFFFBD46),
    on: Color(0xFF443520),
    bg: Color(0xFF17181A),
    side: Color(0xFF202124),
    col: Color(0xFF202226),
    card: Color(0xFF2A2C30),
    soft: Color(0xFF303136),
    fg: Color(0xFFEFEFEF),
    sub: Color(0xFFAAAEB6),
    line: Color(0xFF393B40),
    green: Color(0xFF51BE8D),
    red: Color(0xFFF07C7D),
    yellow: Color(0xFFE6BF52),
    blue: Color(0xFF7CA6F5),
    dark: true,
  );

  /// Priority 0 = High (red), 1 = Medium (yellow), 2 = Low (green).
  Color priority(int p) => [red, yellow, green][p.clamp(0, 2).toInt()];

  Color status(int s) => [yellow, blue, green][s.clamp(0, 2).toInt()];

  Color tag(String name) {
    switch (name) {
      case 'red':
        return red;
      case 'orange':
        return orange;
      case 'yellow':
        return yellow;
      case 'green':
        return green;
      case 'teal':
        return const Color(0xFF43ABAC);
      case 'purple':
        return const Color(0xFF8B72CF);
      case 'pink':
        return const Color(0xFFD7709A);
      default:
        return blue;
    }
  }

  /// Branch dots in the sidebar and timeline: slot 0 is the brand color.
  Color branch(int slot) => [brand, const Color(0xFF8B72CF), const Color(0xFF43ABAC), const Color(0xFF528ACE), const Color(0xFFD7709A)][slot % 5];

  static const heat = [Color(0x00000000), Color(0xFFFFDAAA), Color(0xFFFFA956), Color(0xFFED7D23), Color(0xFFBE4C11)];

  ThemeData get theme {
    final scheme = ColorScheme.fromSeed(seedColor: brand, brightness: dark ? Brightness.dark : Brightness.light)
        .copyWith(primary: brand, surface: card, onSurface: fg, surfaceContainerHighest: soft);
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: bg,
      dividerColor: line,
    );
  }
}

extension PaletteContext on BuildContext {
  Palette get pal => Theme.of(this).brightness == Brightness.dark ? Palette.darkTheme : Palette.light;
}
