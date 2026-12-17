
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  await WakelockPlus.enable();
  runApp(const LetreroApp());
}

class LetreroApp extends StatelessWidget {
  const LetreroApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Letrero LED',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        colorSchemeSeed: Colors.redAccent,
      ),
      home: const LedScreen(),
    );
  }
}

// ───────────────────────── Ajustes ─────────────────────────

enum Dir { izquierda, fijo, derecha }

const kPalette = <int>[
  0xFFFF1744, // rojo
  0xFFFF9100, // naranja
  0xFFFFEA00, // amarillo
  0xFF00E676, // verde
  0xFF00E5FF, // cian
  0xFF2979FF, // azul
  0xFFD500F9, // morado
  0xFFFFFFFF, // blanco
];

class LedSettings {
  LedSettings({
    this.text = 'BIENVENIDOS ✨',
    this.color = 0xFFFF1744,
    this.rainbow = false,
    this.speed = 5,
    this.rows = 36,
    this.dir = Dir.izquierda,
    this.blink = false,
  });

  String text;
  int color;
  bool rainbow;
  double speed;
  int rows;
  Dir dir;
  bool blink;

  factory LedSettings.load(SharedPreferences p) {
    final dirIndex = (p.getInt('dir') ?? 0).clamp(0, Dir.values.length - 1);
    return LedSettings(
      text: p.getString('text') ?? 'BIENVENIDOS ✨',
      color: p.getInt('color') ?? 0xFFFF1744,
      rainbow: p.getBool('rainbow') ?? false,
      speed: p.getDouble('speed') ?? 5,
      rows: p.getInt('rows2') ?? 36,
      dir: Dir.values[dirIndex],
      blink: p.getBool('blink') ?? false,
    );
  }

  Future<void> save(SharedPreferences p) async {
    await p.setString('text', text);
    await p.setInt('color', color);
    await p.setBool('rainbow', rainbow);
    await p.setDouble('speed', speed);
    await p.setInt('rows2', rows);
    await p.setInt('dir', dir.index);
    await p.setBool('blink', blink);
  }
}

// ──────────────── Máscara: qué LED se enciende ────────────────

/// data: 0 = apagado · 1 = color elegido (texto) · 0xFFRRGGBB = color propio (emoji)
class LedMask {
  const LedMask(this.width, this.rows, this.data);
  final int width;
  final int rows;
  final Uint32List data;
}

TextPainter _textPainter(String text, double fontSize, [Color color = Colors.white]) {
  return TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: FontWeight.w900,
        color: color,
        height: 1.0,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
}

Future<Uint8List> _raster(String text, double fontSize, Color color, int wPx, int hPx) async {
  final tp = _textPainter(text, fontSize, color);
  final recorder = ui.PictureRecorder();
  tp.paint(Canvas(recorder), Offset(0, (hPx - tp.height) / 2));
  final img = await recorder.endRecording().toImage(wPx, hPx);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  img.dispose();
  return bytes!.buffer.asUint8List();
}

Future<LedMask> buildMask(String raw, int rows) async {
  final text = raw.trim().isEmpty ? ' ' : raw.replaceAll('\n', ' ');
  final baseSize = rows * 0.8;
  final baseWidth = _textPainter(text, baseSize).width;
  // Escala de muestreo: más nítido en textos cortos, sin pasar ~8000 px.
  final s = (8000 / math.max(baseWidth, 1)).floor().clamp(1, 4);
  final tp = _textPainter(text, baseSize * s);

  final w = (tp.width / s).ceil() + 1;
  final wPx = w * s;
  final hPx = rows * s;

  // Dos pasadas (blanco y rojo): lo que cambia es texto, lo que no cambia es emoji.
  final a = await _raster(text, baseSize * s, Colors.white, wPx, hPx);
  final b = await _raster(text, baseSize * s, const Color(0xFFFF0000), wPx, hPx);

  final data = Uint32List(w * rows);
  final area = s * s;
  for (var r = 0; r < rows; r++) {
    for (var x = 0; x < w; x++) {
      var alpha = 0, red = 0, green = 0, blue = 0, diff = 0;
      for (var yy = r * s; yy < r * s + s; yy++) {
        for (var xx = x * s; xx < x * s + s; xx++) {
          final i = (yy * wPx + xx) * 4;
          final al = a[i + 3];
          alpha += al;
          red += a[i] * al;
          green += a[i + 1] * al;
          blue += a[i + 2] * al;
          diff += (a[i + 1] - b[i + 1]).abs() * al;
        }
      }
      if (alpha < area * 255 * 0.45) continue; // cobertura < 45 % → apagado
      if (diff / alpha > 60) {
        data[r * w + x] = 1; // texto
        continue;
      }
      final rr = red / alpha, gg = green / alpha, bb = blue / alpha;
      final mx = math.max(rr, math.max(gg, bb));
      final lum = 0.299 * rr + 0.587 * gg + 0.114 * bb;
      if (lum < 80) continue; // partes oscuras del emoji → LED apagado
      final k = math.min(1.25, 255 / mx); // un poco más vivo, sin perder contraste
      data[r * w + x] = 0xFF000000 |
          ((rr * k).toInt() & 0xF0) << 16 |
          ((gg * k).toInt() & 0xF0) << 8 |
          ((bb * k).toInt() & 0xF0);
    }
  }
  return LedMask(w, rows, data);
}

// ───────────────────────── Motor ─────────────────────────

class LedEngine extends ChangeNotifier {
  LedEngine(this.s);

  final LedSettings s;
  LedMask? mask;
  double offset = 0;
  double time = 0;

  Duration _last = Duration.zero;
  int _job = 0;
  Float32List? _offPts;
  String _offKey = '';

  Future<void> rebuildMask() async {
    final job = ++_job;
    final m = await buildMask(s.text, s.rows);
    if (job != _job) return; // llegó una versión más nueva
    final old = mask;
    if (old == null || old.width != m.width || old.rows != m.rows) offset = 0;
    mask = m;
    notifyListeners();
  }

  void tick(Duration elapsed) {
    final dt = math.min(0.1, (elapsed - _last).inMicroseconds / 1e6);
    _last = elapsed;
    time = elapsed.inMicroseconds / 1e6;
    offset += s.speed * 6 * dt;
    notifyListeners();
  }

  Float32List offPoints(String key, int cols, int rows, double dot, double ox, double oy) {
    final cached = _offPts;
    if (cached != null && key == _offKey) return cached;
    final pts = Float32List(cols * rows * 2);
    var i = 0;
    for (var c = 0; c < cols; c++) {
      for (var r = 0; r < rows; r++) {
        pts[i++] = ox + c * dot + dot / 2;
        pts[i++] = oy + r * dot + dot / 2;
      }
    }
    _offKey = key;
    _offPts = pts;
    return pts;
  }
}

// ───────────────────────── Dibujo ─────────────────────────

class LedPainter extends CustomPainter {
  LedPainter(this.e) : super(repaint: e);
  final LedEngine e;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.black);
    final m = e.mask;
    if (m == null || size.isEmpty) return;

    final s = e.s;
    final rows = m.rows;
    final gridH = math.min(size.height, size.width * 0.5);
    final dot = gridH / rows;
    final cols = (size.width / dot).ceil();
    final ox = (size.width - cols * dot) / 2;
    final oy = (size.height - gridH) / 2;
    final base = Color(s.color);

    final dotPaint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = dot * 0.9;

    // LEDs apagados
    canvas.drawRawPoints(
      ui.PointMode.points,
      e.offPoints('${size.width}x${size.height}x$rows', cols, rows, dot, ox, oy),
      dotPaint..color = (s.rainbow ? Colors.white : base).withValues(alpha: 0.10),
    );

    // Parpadeo
    if (s.blink && (e.time * 2.5).floor().isOdd) return;

    final w = m.width;
    var dir = s.speed == 0 ? Dir.fijo : s.dir;
    if (dir == Dir.fijo && w > cols && s.speed > 0) dir = Dir.izquierda;
    final pos = e.offset % (cols + w);
    final xs = switch (dir) {
      Dir.izquierda => (cols - pos).floor(),
      Dir.derecha => (-w + pos).floor(),
      Dir.fijo => math.max(0, ((cols - w) / 2).floor()),
    };
    final c0 = math.max(0, xs);
    final c1 = math.min(cols, xs + w);
    if (c1 <= c0) return;

    final emo = <int, List<double>>{};

    if (s.rainbow) {
      final col = Float32List(rows * 2);
      for (var c = c0; c < c1; c++) {
        final tx = c - xs;
        final x = ox + c * dot + dot / 2;
        var n = 0;
        for (var r = 0; r < rows; r++) {
          final v = m.data[r * w + tx];
          if (v == 0) continue;
          final y = oy + r * dot + dot / 2;
          if (v == 1) {
            col[n++] = x;
            col[n++] = y;
          } else {
            (emo[v] ??= <double>[])..add(x)..add(y);
          }
        }
        if (n == 0) continue;
        dotPaint.color = HSVColor.fromAHSV(1, (c * 8 + e.time * 120) % 360, 1, 1).toColor();
        canvas.drawRawPoints(ui.PointMode.points, Float32List.sublistView(col, 0, n), dotPaint);
      }
    } else {
      final pts = Float32List((c1 - c0) * rows * 2);
      var n = 0;
      for (var c = c0; c < c1; c++) {
        final tx = c - xs;
        final x = ox + c * dot + dot / 2;
        for (var r = 0; r < rows; r++) {
          final v = m.data[r * w + tx];
          if (v == 0) continue;
          final y = oy + r * dot + dot / 2;
          if (v == 1) {
            pts[n++] = x;
            pts[n++] = y;
          } else {
            (emo[v] ??= <double>[])..add(x)..add(y);
          }
        }
      }
      if (n > 0) {
        final lit = Float32List.sublistView(pts, 0, n);
        // Brillo (glow)
        canvas.drawRawPoints(
          ui.PointMode.points,
          lit,
          Paint()
            ..color = base.withValues(alpha: 0.55)
            ..strokeCap = StrokeCap.round
            ..strokeWidth = dot * 1.1
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, dot * 0.35),
        );
        canvas.drawRawPoints(ui.PointMode.points, lit, dotPaint..color = base);
      }
    }

    // Emojis con sus colores reales
    for (final entry in emo.entries) {
      dotPaint.color = Color(entry.key);
      canvas.drawRawPoints(ui.PointMode.points, Float32List.fromList(entry.value), dotPaint);
    }
  }

  @override
  bool shouldRepaint(covariant LedPainter oldDelegate) => true;
}

// ───────────────────────── Pantalla ─────────────────────────

class LedScreen extends StatefulWidget {
  const LedScreen({super.key});

  @override
  State<LedScreen> createState() => _LedScreenState();
}

class _LedScreenState extends State<LedScreen> with SingleTickerProviderStateMixin {
  SharedPreferences? _prefs;
  LedEngine? _engine;
  Ticker? _ticker;
  bool _hint = true;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    final engine = LedEngine(LedSettings.load(prefs));
    await engine.rebuildMask();
    if (!mounted) return;
    setState(() {
      _prefs = prefs;
      _engine = engine;
    });
    _ticker = createTicker(engine.tick)..start();
    // En web la fuente de emojis llega tarde: se vuelve a generar la máscara.
    Future.delayed(const Duration(milliseconds: 1500), engine.rebuildMask);
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) setState(() => _hint = false);
    });
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _engine?.dispose();
    super.dispose();
  }

  void _openSettings() {
    final e = _engine;
    final prefs = _prefs;
    if (e == null || prefs == null) return;
    final s = e.s;
    final ctrl = TextEditingController(text: s.text);
    setState(() => _hint = false);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: const Color(0xFF15151A),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void apply(VoidCallback change, {bool mask = false}) {
            setSheet(change);
            if (mask) {
              e.rebuildMask();
              Future.delayed(const Duration(milliseconds: 1200), e.rebuildMask);
            }
            s.save(prefs);
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: ctrl,
                    maxLength: 300,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'Texto',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => apply(() => s.text = v, mask: true),
                  ),
                  const Text('Color'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final c in kPalette)
                        GestureDetector(
                          onTap: () => apply(() {
                            s.color = c;
                            s.rainbow = false;
                          }),
                          child: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: Color(c),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: !s.rainbow && s.color == c ? Colors.white : Colors.transparent,
                                width: 3,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Arcoíris'),
                    value: s.rainbow,
                    onChanged: (v) => apply(() => s.rainbow = v),
                  ),
                  Text('Velocidad: ${s.speed.toStringAsFixed(1)}'),
                  Slider(
                    value: s.speed,
                    min: 0,
                    max: 15,
                    divisions: 30,
                    onChanged: (v) => apply(() => s.speed = v),
                  ),
                  Text('Tamaño (filas de LEDs): ${s.rows}'),
                  Slider(
                    value: s.rows.toDouble(),
                    min: 10,
                    max: 64,
                    divisions: 54,
                    onChanged: (v) => apply(() => s.rows = v.round(), mask: true),
                  ),
                  const Text('Dirección'),
                  const SizedBox(height: 8),
                  SegmentedButton<Dir>(
                    segments: const [
                      ButtonSegment(value: Dir.izquierda, label: Text('← Izq.')),
                      ButtonSegment(value: Dir.fijo, label: Text('Fijo')),
                      ButtonSegment(value: Dir.derecha, label: Text('Der. →')),
                    ],
                    selected: {s.dir},
                    onSelectionChanged: (v) => apply(() {
                      s.dir = v.first;
                      e.offset = 0;
                    }),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Parpadeo'),
                    value: s.blink,
                    onChanged: (v) => apply(() => s.blink = v),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Mostrar'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).then((_) {
      ctrl.dispose();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    });
  }

  @override
  Widget build(BuildContext context) {
    final e = _engine;
    return Scaffold(
      backgroundColor: Colors.black,
      body: e == null
          ? const SizedBox.expand()
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _openSettings,
              child: Stack(
                children: [
                  Positioned.fill(child: CustomPaint(painter: LedPainter(e))),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: _hint ? 1 : 0,
                        duration: const Duration(milliseconds: 600),
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 18),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: Colors.white24),
                          ),
                          child: const Text(
                            'Toca la pantalla para editar',
                            style: TextStyle(color: Colors.white70, fontSize: 14),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}