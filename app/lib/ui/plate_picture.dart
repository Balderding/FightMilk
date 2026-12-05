import 'package:flutter/material.dart';

import '../domain/exercise.dart';
import '../domain/plate_ladder.dart';
import '../domain/plates.dart' show platesText;
import '../domain/units.dart';
import 'app_state.dart';
import 'theme.dart';
import 'widgets.dart';

/// The plate loader picture (wave 3 D3): one side of the bar drawn with its plates, and the
/// whole warm-up ladder with what changes between steps.

/// A plate's colour by its size against the biggest plate (the same plain colours as the plate
/// sheet in the workout).
Color plateColour(double p, double biggest) {
  final f = biggest <= 0 ? 1.0 : p / biggest;
  if (f > 0.9) return C.navy;
  if (f > 0.7) return C.teal;
  if (f > 0.5) return C.gold;
  if (f > 0.2) return C.green;
  if (f > 0.1) return C.sky;
  return C.dim;
}

/// A plate as printed on it: 1.25 stays 1.25.
String plateNum(double v) {
  final r = (v * 100).round() / 100;
  return r == r.roundToDouble() ? r.toInt().toString() : r.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
}

/// One side of the bar: the sleeve and the plates, heaviest inside, with the number on each.
class PlateBar extends StatelessWidget {
  final List<double> stack;
  final double biggest;
  final double height;
  const PlateBar({super.key, required this.stack, required this.biggest, this.height = 56});

  @override
  Widget build(BuildContext context) => Semantics(
        label: stack.isEmpty ? 'Just the bar' : 'Each side: ${stack.map(plateNum).join(', ')}',
        child: CustomPaint(size: Size(40.0 + 20 * (stack.length < 4 ? 4 : stack.length), height), painter: _PlatePainter(stack, biggest, C.dim, C.line)),
      );
}

class _PlatePainter extends CustomPainter {
  final List<double> stack;
  final double biggest;
  final Color bar, edge;
  _PlatePainter(this.stack, this.biggest, this.bar, this.edge);

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    canvas.drawRect(Rect.fromLTWH(0, mid - 4, size.width, 8), Paint()..color = bar);
    canvas.drawRect(Rect.fromLTWH(14, mid - 9, 6, 18), Paint()..color = bar); // the collar stop
    var x = 22.0;
    for (final p in stack) {
      final h = (size.height * (0.35 + 0.65 * (biggest <= 0 ? 1 : (p / biggest).clamp(0.0, 1.0))));
      final r = RRect.fromRectAndRadius(Rect.fromLTWH(x, mid - h / 2, 17, h), const Radius.circular(3));
      final fill = plateColour(p, biggest);
      canvas.drawRRect(r, Paint()..color = fill);
      canvas.drawRRect(r, Paint()
        ..color = edge
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1);
      final tp = TextPainter(
        text: TextSpan(text: plateNum(p), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: onFill(fill))),
        textDirection: TextDirection.ltr,
      )..layout();
      canvas.save();
      canvas.translate(x + 8.5, mid);
      canvas.rotate(-1.5708);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
      canvas.restore();
      x += 19;
    }
  }

  @override
  bool shouldRepaint(covariant _PlatePainter o) => o.stack.join(',') != stack.join(',') || o.biggest != biggest;
}

/// The ladder for [workKg] on [e]: with the fewest plate changes when that setting is on.
List<LadderStep> ladderFor(AppState s, Exercise e, double workKg) {
  final u = s.unitFor(e.id);
  final ps = s.plateSetupIn(u);
  final bar = s.barOf(e);
  return s.settings.fewestPlates
      ? fewestChangeLadder(workKg, e, u, barKg: bar, plates: ps.plates, pairs: ps.pairs)
      : usualLadder(workKg, e, u, barKg: bar, plates: ps.plates, pairs: ps.pairs);
}

/// A sheet with every warm-up and the work sets drawn, and what to put on or take off between
/// them. Tap a picture to switch between "each side" and the total.
Future<void> plateLadderSheet(BuildContext context, AppState s, Exercise e, double workKg) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: C.card,
      builder: (c) => _LadderSheet(s: s, e: e, workKg: workKg),
    );

class _LadderSheet extends StatefulWidget {
  final AppState s;
  final Exercise e;
  final double workKg;
  const _LadderSheet({required this.s, required this.e, required this.workKg});
  @override
  State<_LadderSheet> createState() => _LadderSheetState();
}

class _LadderSheetState extends State<_LadderSheet> {
  bool _total = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.s, e = widget.e;
    final u = s.unitFor(e.id);
    final l = ladderFor(s, e, widget.workKg);
    final ps = s.plateSetupIn(u);
    final big = ps.plates.isEmpty ? 1.0 : ps.plates.reduce((a, b) => a > b ? a : b);
    final usual = usualLadder(widget.workKg, e, u, barKg: s.barOf(e), plates: ps.plates, pairs: ps.pairs);
    final off = platesTakenOff(l), offUsual = platesTakenOff(usual);
    String side(List<double> st) => st.isEmpty ? 'just the bar' : 'each side ${platesText(st)}';
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: .8,
      maxChildSize: .95,
      builder: (c, sc) => SafeArea(
        child: ListView(controller: sc, padding: const EdgeInsets.fromLTRB(16, 14, 16, 16), children: [
          Text('Loading the bar: ${e.name}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          Dim(
              s.settings.fewestPlates
                  ? 'Fewest plate changes is on: the warm-ups bend a little so plates go on and stay on. Plates taken off on the way up: $off (the usual warm-ups: $offUsual).'
                  : 'Plates taken off on the way up: $off. Turn on "Fewest plate changes" (Settings → Workout) and the warm-ups bend a little so plates only go on.',
              size: 12),
          const SizedBox(height: 8),
          for (var i = 0; i < l.length; i++)
            InkWell(
              key: Key('ladder-$i'),
              onTap: () => setState(() => _total = !_total),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(children: [
                  PlateBar(stack: l[i].stack, biggest: big),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(l[i].warmup ? 'Warm-up ${i + 1}: ${fmtWeight(l[i].kg, u)} ${unitLabel(u)} × ${l[i].reps}' : 'Work sets: ${fmtWeight(l[i].kg, u)} ${unitLabel(u)}',
                          style: TextStyle(fontWeight: FontWeight.w600, color: l[i].warmup ? null : C.gold)),
                      Text(_total ? '${fmtWeight(l[i].kg, u)} ${unitLabel(u)} in all' : side(l[i].stack), style: TextStyle(fontSize: 13, color: C.dim)),
                      if (i > 0) Text(plateChange(l[i - 1].stack, l[i].stack), key: Key('ladderChange-$i'), style: const TextStyle(fontSize: 13)),
                    ]),
                  ),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}
