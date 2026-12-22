import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'assistant.dart';
import 'cloud.dart';
import 'conversations.dart';
import 'device.dart';
import 'iat.dart';
import 'memory.dart';
import 'service_config.dart';
import 'store.dart';

part 'home.dart';
part 'history.dart';
part 'results.dart';
part 'records.dart';
part 'ledger.dart';
part 'settings.dart';
part 'config_import.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final dir = (await device.invokeMethod<String>('home'))!;
    final db = await MemoryStore.open(
      databaseFactory,
      p.join(dir, 'xiaoyi.db'),
      Directory(p.join(dir, 'media')),
    );
    final cloud = Cloud(db);
    try {
      cloud.key = await device.invokeMethod<String>('loadKey') ?? '';
    } on PlatformException {
      await db.setOption('cloud', '0');
    }
    runApp(Xiaoyi(db, cloud));
  } catch (_) {
    runApp(
      const MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: Text(
                '暂时无法打开本机资料\n请检查可用空间并重新启动，勿卸载应用。',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const teal = Color(0xff086b58),
    tint = Color(0xffe0f2e9),
    ink = Color(0xff152e2a),
    muted = Color(0xff607671);
const edge = Color(0xffdfe8e3), paper = Color(0xfff6f8f5);
const heavy = TextStyle(fontWeight: FontWeight.w700);
const small = TextStyle(fontSize: 13, height: 1.5, color: muted);
const inset = EdgeInsets.symmetric(horizontal: 20);
const space = SizedBox(height: 14);
const gap = SizedBox(width: 10);
final round = RoundedRectangleBorder(borderRadius: BorderRadius.circular(18));

class Xiaoyi extends StatelessWidget {
  final MemoryStore db;
  final Cloud cloud;
  const Xiaoyi(this.db, this.cloud, {super.key});
  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(seedColor: teal).copyWith(
      primary: teal,
      onPrimary: Colors.white,
      secondaryContainer: tint,
      onSecondaryContainer: teal,
      surface: paper,
      onSurface: ink,
      onSurfaceVariant: muted,
      outlineVariant: edge,
    );
    return MaterialApp(
      title: '小忆',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: paper,
        appBarTheme: const AppBarTheme(
          centerTitle: true,
          backgroundColor: paper,
          foregroundColor: ink,
          scrolledUnderElevation: 0,
          titleTextStyle: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            color: ink,
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: edge),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: edge),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(56, 49),
            shape: round,
            textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        listTileTheme: const ListTileThemeData(
          iconColor: teal,
          subtitleTextStyle: small,
        ),
        snackBarTheme: const SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          backgroundColor: ink,
        ),
      ),
      home: Home(db, cloud),
    );
  }
}

Widget panel(Widget child, {EdgeInsetsGeometry? padding}) => Container(
  clipBehavior: Clip.antiAlias,
  padding: padding,
  decoration: BoxDecoration(
    color: Colors.white,
    border: Border.all(color: edge),
    borderRadius: BorderRadius.circular(21),
  ),
  child: child,
);

void message(BuildContext ctx, String text, {VoidCallback? undo}) {
  if (!ctx.mounted) return;
  ScaffoldMessenger.of(ctx)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        action: undo == null
            ? null
            : SnackBarAction(
                label: '撤销',
                textColor: const Color(0xffa9efd1),
                onPressed: undo,
              ),
      ),
    );
}

Future<bool> confirm(
  BuildContext ctx,
  String title,
  String body,
  String action, {
  String cancel = '取消',
}) async =>
    await showDialog<bool>(
      context: ctx,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

class _Sprout extends CustomPainter {
  @override
  void paint(Canvas c, Size size) {
    c.scale(size.width / 36);
    final paint = Paint()..color = teal;
    c.drawPath(
      Path()
        ..moveTo(5, 33)
        ..lineTo(7, 27)
        ..cubicTo(-3, 18, 5, 5, 18, 5)
        ..cubicTo(40, 4, 37, 34, 15, 30)
        ..lineTo(5, 33)
        ..close(),
      paint,
    );
    c.drawPath(
      Path()
        ..moveTo(17, 12)
        ..quadraticBezierTo(17, 1, 30, 2)
        ..quadraticBezierTo(28, 11, 17, 12),
      paint..color = const Color(0xff79c787),
    );
    paint
      ..color = Colors.white
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (final x in [13.0, 22.0]) {
      c.drawLine(Offset(x, 17), Offset(x, 20.5), paint);
    }
  }

  @override
  bool shouldRepaint(_Sprout oldDelegate) => false;
}

Widget sprout([double size = 33]) =>
    CustomPaint(painter: _Sprout(), size: Size.square(size));
