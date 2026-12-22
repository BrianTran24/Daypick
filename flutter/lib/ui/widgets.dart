import 'package:flutter/material.dart';

import '../app_controller.dart';
import 'theme.dart';

String timeText(int n) => '${(n ~/ 60).toString().padLeft(2, '0')}:${(n % 60).toString().padLeft(2, '0')}';

class TagChip extends StatelessWidget {
  const TagChip(this.tag, {super.key, this.onRemove});
  final Json tag;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final color = context.pal.tag('${tag['color']}');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(6)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text('${tag['name']}', style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w600)),
        if (onRemove != null) ...[
          const SizedBox(width: 4),
          InkWell(onTap: onRemove, child: Icon(Icons.close, size: 12, color: color)),
        ],
      ]),
    );
  }
}

class Dot extends StatelessWidget {
  const Dot(this.color, {super.key, this.size = 10});
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) =>
      Container(width: size, height: size, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
}

class IconBtn extends StatelessWidget {
  const IconBtn(this.icon, this.tip, this.onTap, {super.key, this.color});
  final IconData icon;
  final String tip;
  final VoidCallback? onTap;
  final Color? color;
  @override
  Widget build(BuildContext context) => IconButton(
        icon: Icon(icon, size: 19, color: color ?? context.pal.sub),
        tooltip: tip,
        onPressed: onTap,
        visualDensity: VisualDensity.compact,
      );
}

/// A full-width tappable row with a title, a smaller description and a trailing icon.
class ActionRow extends StatelessWidget {
  const ActionRow(this.title, {super.key, this.desc = '', this.icon = Icons.chevron_right, required this.onTap});
  final String title, desc;
  final IconData icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: p.soft,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (desc.isNotEmpty) Text(desc, style: TextStyle(fontSize: 12, color: p.sub)),
                ]),
              ),
              Icon(icon, size: 18, color: p.sub),
            ]),
          ),
        ),
      ),
    );
  }
}

class Soft extends StatelessWidget {
  const Soft(this.label, this.onTap, {super.key, this.icon, this.danger = false, this.primary = false});
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool danger, primary;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final fg = primary ? Colors.white : (danger ? p.red : p.fg);
    return Material(
      color: primary ? p.brand : (danger ? p.red.withValues(alpha: 0.1) : p.soft),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[Icon(icon, size: 17, color: fg), const SizedBox(width: 6)],
            Text(label, style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }
}

/// A labeled dropdown.
class Choice<T> extends StatelessWidget {
  const Choice({super.key, required this.label, required this.value, required this.items, required this.onChanged});
  final String label;
  final T value;
  final Map<T, String> items;
  final ValueChanged<T> onChanged;
  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: fieldDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isDense: true,
          isExpanded: true,
          items: [for (final e in items.entries) DropdownMenuItem<T>(value: e.key, child: Text(e.value))],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}

/// The look of every text field: a soft filled box without an outline.
InputDecoration fieldDecoration({String? labelText, String? hintText, String? counterText, Widget? prefixIcon}) {
  return InputDecoration(
    labelText: labelText,
    hintText: hintText,
    counterText: counterText,
    prefixIcon: prefixIcon,
    filled: true,
    isDense: true,
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: BorderSide.none),
  );
}
