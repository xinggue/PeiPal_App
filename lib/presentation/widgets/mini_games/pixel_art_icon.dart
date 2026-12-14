import 'package:flutter/material.dart';

/// 通用点阵像素图标绘制组件（每个字符对应一个像素色值）
class PixelArtIcon extends StatelessWidget {
  final List<String> rows;
  final Map<String, Color> palette;
  final double size;
  final double borderRadius;

  const PixelArtIcon({
    super.key,
    required this.rows,
    required this.palette,
    this.size = 52,
    this.borderRadius = 13,
  });

  /// Flappy Bird 16x16 点阵像素图标
  factory PixelArtIcon.flappyBird({Key? key, double size = 52}) {
    return PixelArtIcon(
      key: key,
      size: size,
      borderRadius: size * 0.25,
      palette: const {
        '.': Color(0xFF74C7F7),
        's': Color(0xFFAEE0FC),
        'c': Color(0xFFFFFFFF),
        'k': Color(0xFF4B2E05),
        'y': Color(0xFFFFD43B),
        'g': Color(0xFFF0A500),
        'w': Color(0xFFFFFBF0),
        'b': Color(0xFF1E1E1E),
        'o': Color(0xFFFF6B35),
        'r': Color(0xFFDF4717),
        'l': Color(0xFF83D95B),
        'p': Color(0xFF56AD37),
        'e': Color(0xFFDED2A0),
        'd': Color(0xFFC9BA7E),
      },
      rows: const [
        '................',
        '..cc............',
        '.cccc.......cc..',
        '.....kkkkk......',
        '....kyyywwk.....',
        '...kyyywwbwk....',
        '..kwwwkywwbwk...',
        '.kwwwwkyyyookk..',
        '.kwwwwkyyyooook.',
        '..kgggkgggokkk..',
        '...kgggggggrrk..',
        '....kkkkkkkk....',
        'ssssssssssssssss',
        'llppllppllppllpp',
        'eeeeeeeeeeeeeeee',
        'dddeeddddeedddde',
      ],
    );
  }

  /// 跳一跳 16x16 点阵像素图标
  factory PixelArtIcon.jumpJump({Key? key, double size = 52}) {
    return PixelArtIcon(
      key: key,
      size: size,
      borderRadius: size * 0.25,
      palette: const {
        '.': Color(0xFFE8EEFA),
        'a': Color(0xFFD9E3F6),
        'k': Color(0xFF1F2540),
        'i': Color(0xFF3E4B80),
        'h': Color(0xFF7E92D6),
        'w': Color(0xFFFFFFFF),
        't': Color(0xFF8CE4BC),
        'u': Color(0xFFBDF5DB),
        'l': Color(0xFF5DBE93),
        'r': Color(0xFF3E9770),
        's': Color(0xFFBDC9E4),
      },
      rows: const [
        '................',
        '......kkk.......',
        '.....kwhik......',
        '.....khhik......',
        '......kkk.......',
        '.....khiik......',
        '.....khiik......',
        '....khiiiik.....',
        '....khiiiik.....',
        '...utkiiiktu....',
        '..utttkkktttu...',
        '.utttttttttttu..',
        '.lltttttttttrr..',
        '.lllltttttrrrr..',
        'a.llllllrrrrr..a',
        'aasllllllrrrrsaa',
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _PixelArtPainter(rows: rows, palette: palette),
        ),
      ),
    );
  }
}

class _PixelArtPainter extends CustomPainter {
  final List<String> rows;
  final Map<String, Color> palette;

  const _PixelArtPainter({required this.rows, required this.palette});

  @override
  void paint(Canvas canvas, Size size) {
    if (rows.isEmpty) return;
    final rowCount = rows.length;
    final colCount = rows.first.length;
    if (colCount == 0) return;

    final cellW = size.width / colCount;
    final cellH = size.height / rowCount;
    final paint = Paint()..isAntiAlias = false;

    for (int r = 0; r < rowCount; r++) {
      final line = rows[r];
      for (int c = 0; c < colCount && c < line.length; c++) {
        final color = palette[line[c]];
        if (color == null) continue;
        paint.color = color;
        // 轻微重叠 0.35px 消除非整数倍缩放下的细缝
        canvas.drawRect(
          Rect.fromLTWH(
            c * cellW,
            r * cellH,
            cellW + 0.35,
            cellH + 0.35,
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PixelArtPainter oldDelegate) =>
      oldDelegate.rows != rows || oldDelegate.palette != palette;
}
