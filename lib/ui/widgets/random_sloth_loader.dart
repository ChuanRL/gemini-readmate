import 'dart:math';
import 'package:flutter/material.dart';

/// 隨機微彩蛋場景定義
enum SlothScene { hanging, onMother, pokingApple }

/// 全原生繪製的隨機小樹懶讀取動畫
class RandomSlothLoader extends StatefulWidget {
  final SlothScene? fixedScene;
  const RandomSlothLoader({super.key, this.fixedScene});

  @override
  State<RandomSlothLoader> createState() => _RandomSlothLoaderState();
}

class _RandomSlothLoaderState extends State<RandomSlothLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _animation;
  late final SlothScene _scene;

  @override
  void initState() {
    super.initState();
    if (widget.fixedScene != null) {
      _scene = widget.fixedScene!;
    } else {
      final randomInt = Random().nextInt(3);
      _scene = switch (randomInt) {
        0 => SlothScene.hanging,
        1 => SlothScene.onMother,
        _ => SlothScene.pokingApple,
      };
    }

    // 8 秒極度平滑緩慢的動畫，展現不斷努力伸手的過程
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 8),
    );
    
    _animation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeInOutSine,
    );
    
    _controller.repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 2.0, // 確保平板與手機比例一致不變形
      child: AnimatedBuilder(
        animation: _animation,
        builder: (context, child) {
          // 根據場景動態分發 Painter
          final painter = switch (_scene) {
            SlothScene.hanging => _HangingPainter(_animation.value),
            SlothScene.onMother => _OnMotherPainter(_animation.value),
            SlothScene.pokingApple => _PokingApplePainter(_animation.value),
          };
          return CustomPaint(painter: painter);
        },
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 共用繪圖樣式
// -----------------------------------------------------------------------------
const Color _slothColor = Color(0xFF795548);

Paint _getFillPaint() => Paint()
  ..color = _slothColor
  ..style = PaintingStyle.fill;

Paint _getStrokePaint(double strokeWidth) => Paint()
  ..color = _slothColor
  ..style = PaintingStyle.stroke
  ..strokeWidth = strokeWidth
  ..strokeCap = StrokeCap.round;

// -----------------------------------------------------------------------------
// 場景 0：樹枝懸掛 (Hanging)
// -----------------------------------------------------------------------------
class _HangingPainter extends CustomPainter {
  final double progress;
  _HangingPainter(this.progress);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // 1. 樹枝 (上方水平粗線)
    final branchY = h * 0.25;
    canvas.drawLine(
      Offset(w * 0.1, branchY),
      Offset(w * 0.9, branchY),
      _getStrokePaint(h * 0.08),
    );

    // 2. 身體 (下方一個半橢圓)
    final bodyRect = Rect.fromCenter(center: Offset(w * 0.5, branchY), width: w * 0.4, height: h * 0.7);
    canvas.drawArc(bodyRect, 0, pi, true, _getFillPaint()); // 畫下半部

    // 3. 頭部 (左側小圓)
    final headCenter = Offset(w * 0.35, branchY + h * 0.15);
    canvas.drawCircle(headCenter, h * 0.18, _getFillPaint());

    // 4. 動畫手臂
    final shoulder = Offset(w * 0.42, branchY + h * 0.15);
    canvas.save();
    canvas.translate(shoulder.dx, shoulder.dy);
    // 以肩膀為錨點，向樹枝微幅抬起
    final angle = -pi / 6 + (progress * pi / 16);
    canvas.rotate(angle);
    canvas.drawLine(
      Offset.zero,
      Offset(w * 0.18, 0),
      _getStrokePaint(h * 0.06),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HangingPainter old) => progress != old.progress;
}

// -----------------------------------------------------------------------------
// 場景 1：媽媽背上 (On Mother)
// -----------------------------------------------------------------------------
class _OnMotherPainter extends CustomPainter {
  final double progress;
  _OnMotherPainter(this.progress);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // 1. 媽媽的背 (巨大平緩圓弧)
    final momRect = Rect.fromCenter(center: Offset(w * 0.5, h * 1.05), width: w * 0.95, height: h * 1.3);
    canvas.drawArc(momRect, -pi, pi, true, _getFillPaint());

    // 2. 小樹懶身體 (上方小半橢圓)
    final babyRect = Rect.fromCenter(center: Offset(w * 0.45, h * 0.45), width: w * 0.25, height: h * 0.3);
    canvas.drawArc(babyRect, -pi, pi, true, _getFillPaint()); // 畫上半部

    // 3. 小樹懶頭部
    final headCenter = Offset(w * 0.35, h * 0.38);
    canvas.drawCircle(headCenter, h * 0.1, _getFillPaint());

    // 4. 動畫手臂
    final shoulder = Offset(w * 0.45, h * 0.45);
    canvas.save();
    canvas.translate(shoulder.dx, shoulder.dy);
    // 手臂緩慢向上方伸展
    final angle = -pi / 2.2 + (progress * pi / 20);
    canvas.rotate(angle);
    canvas.drawLine(
      Offset.zero,
      Offset(w * 0.15, 0),
      _getStrokePaint(h * 0.04),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OnMotherPainter old) => progress != old.progress;
}

// -----------------------------------------------------------------------------
// 場景 2：蘋果撥弄 (Poking Apple)
// -----------------------------------------------------------------------------
class _PokingApplePainter extends CustomPainter {
  final double progress;
  _PokingApplePainter(this.progress);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // 1. 地面 (下方水平細線)
    final groundY = h * 0.85;
    canvas.drawLine(
      Offset(w * 0.05, groundY),
      Offset(w * 0.95, groundY),
      _getStrokePaint(h * 0.03),
    );

    // 2. 身體 (左側半橢圓)
    final bodyRect = Rect.fromCenter(center: Offset(w * 0.35, groundY), width: w * 0.35, height: h * 0.5);
    canvas.drawArc(bodyRect, -pi, pi, true, _getFillPaint());

    // 3. 頭部
    final headCenter = Offset(w * 0.25, groundY - h * 0.2);
    canvas.drawCircle(headCenter, h * 0.12, _getFillPaint());

    // 4. 蘋果 (右側小圓)
    final appleCenter = Offset(w * 0.75, groundY - h * 0.08);
    canvas.drawCircle(appleCenter, h * 0.08, _getFillPaint());

    // 5. 動畫手臂
    final shoulder = Offset(w * 0.4, groundY - h * 0.15);
    canvas.save();
    canvas.translate(shoulder.dx, shoulder.dy);
    // 朝向右側蘋果，做極小幅度的伸出與縮回 (長度微調)
    final angle = pi / 12; // 稍微向下指
    canvas.rotate(angle);
    
    // 長度隨 progress 變化產生「撥弄」感
    final armLength = w * 0.18 + (progress * w * 0.05);
    canvas.drawLine(
      Offset.zero,
      Offset(armLength, 0),
      _getStrokePaint(h * 0.05),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PokingApplePainter old) => progress != old.progress;
}
