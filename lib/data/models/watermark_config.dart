// 💧 إعدادات العلامة المائية (فيديو + PDF) كما يرسلها السيرفر في
// `get-subject-content` تحت المفتاح `watermark`.
//
// ملف Dart خالص (بدون Flutter) ليسهل اختباره. كل `fromJson` هنا دفاعي:
// أي نوع بيانات غلط أو قيمة ناقصة أو سيرفر قديم (بدون الحقل أصلاً) ⇒ تُستخدم
// القيم الافتراضية، التي تطابق السلوك القديم للتطبيق قبل هذه الميزة.
//
// ⚠️ حدود القيم (min/max) مطابقة لـ lib/content/watermarkHelper.js في السيرفر.

const List<String> kWatermarkContents = ['phone', 'username', 'both'];
const List<String> kWatermarkMotions = ['static', 'jump'];
const List<String> kWatermarkPdfLayouts = ['center', 'tiled'];

/// مكان العلامة (Alignment x,y بين -1 و 1) لكل اسم موضع.
const Map<String, List<double>> kWatermarkPositions = {
  'top_left': [-1, -1],
  'top_center': [0, -1],
  'top_right': [1, -1],
  'center_left': [-1, 0],
  'center': [0, 0],
  'center_right': [1, 0],
  'bottom_left': [-1, 1],
  'bottom_center': [0, 1],
  'bottom_right': [1, 1],
};

bool _readBool(dynamic v, bool fallback) => v is bool ? v : fallback;

double _readNum(dynamic v, double fallback, double min, double max) {
  double? n;
  if (v is num) {
    n = v.toDouble();
  } else if (v is String) {
    n = double.tryParse(v);
  }
  if (n == null || n.isNaN || n.isInfinite) return fallback;
  return n.clamp(min, max).toDouble();
}

String _readEnum(dynamic v, List<String> allowed, String fallback) =>
    (v is String && allowed.contains(v)) ? v : fallback;

class WatermarkVideoConfig {
  final bool enabled;
  final String content; // phone | username | both
  final String motion; // static | jump
  final double intervalSec; // الفاصل بين كل انتقال (jump)
  final double glideSec; // مدة انزلاق العلامة
  final String position; // مكان الثبات / مكان البداية
  final double size;
  final double opacity;
  final bool bg;

  const WatermarkVideoConfig({
    this.enabled = true,
    this.content = 'phone',
    this.motion = 'jump',
    this.intervalSec = 4,
    this.glideSec = 2,
    this.position = 'top_right',
    this.size = 12,
    this.opacity = 0.85,
    this.bg = true,
  });

  static const WatermarkVideoConfig defaults = WatermarkVideoConfig();

  factory WatermarkVideoConfig.fromJson(dynamic json) {
    if (json is! Map) return defaults;
    const d = WatermarkVideoConfig();
    return WatermarkVideoConfig(
      enabled: _readBool(json['enabled'], d.enabled),
      content: _readEnum(json['content'], kWatermarkContents, d.content),
      motion: _readEnum(json['motion'], kWatermarkMotions, d.motion),
      intervalSec: _readNum(json['interval_sec'], d.intervalSec, 2, 30),
      glideSec: _readNum(json['glide_sec'], d.glideSec, 0.5, 5),
      position:
          _readEnum(json['position'], kWatermarkPositions.keys.toList(), d.position),
      size: _readNum(json['size'], d.size, 8, 28),
      opacity: _readNum(json['opacity'], d.opacity, 0.1, 1),
      bg: _readBool(json['bg'], d.bg),
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'content': content,
        'motion': motion,
        'interval_sec': intervalSec,
        'glide_sec': glideSec,
        'position': position,
        'size': size,
        'opacity': opacity,
        'bg': bg,
      };

  /// (x, y) بين -1 و 1 لمكان البداية/الثبات.
  List<double> get alignmentXY =>
      kWatermarkPositions[position] ?? kWatermarkPositions['top_right']!;

  @override
  bool operator ==(Object other) =>
      other is WatermarkVideoConfig &&
      other.enabled == enabled &&
      other.content == content &&
      other.motion == motion &&
      other.intervalSec == intervalSec &&
      other.glideSec == glideSec &&
      other.position == position &&
      other.size == size &&
      other.opacity == opacity &&
      other.bg == bg;

  @override
  int get hashCode => Object.hash(
      enabled, content, motion, intervalSec, glideSec, position, size, opacity, bg);
}

class WatermarkPdfConfig {
  final bool enabled;
  final String content; // phone | username | both
  final String layout; // center | tiled
  final int count; // عدد النصوص (center)
  final double size;
  final double opacity;
  final double angle; // بالدرجات

  const WatermarkPdfConfig({
    this.enabled = true,
    this.content = 'phone',
    this.layout = 'center',
    this.count = 2,
    this.size = 16,
    this.opacity = 0.22,
    this.angle = -28.65, // = -0.5 راديان (القيمة القديمة)
  });

  static const WatermarkPdfConfig defaults = WatermarkPdfConfig();

  factory WatermarkPdfConfig.fromJson(dynamic json) {
    if (json is! Map) return defaults;
    const d = WatermarkPdfConfig();
    return WatermarkPdfConfig(
      enabled: _readBool(json['enabled'], d.enabled),
      content: _readEnum(json['content'], kWatermarkContents, d.content),
      layout: _readEnum(json['layout'], kWatermarkPdfLayouts, d.layout),
      count: _readNum(json['count'], d.count.toDouble(), 1, 4).round(),
      size: _readNum(json['size'], d.size, 10, 40),
      opacity: _readNum(json['opacity'], d.opacity, 0.05, 0.6),
      angle: _readNum(json['angle'], d.angle, -60, 60),
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'content': content,
        'layout': layout,
        'count': count,
        'size': size,
        'opacity': opacity,
        'angle': angle,
      };

  @override
  bool operator ==(Object other) =>
      other is WatermarkPdfConfig &&
      other.enabled == enabled &&
      other.content == content &&
      other.layout == layout &&
      other.count == count &&
      other.size == size &&
      other.opacity == opacity &&
      other.angle == angle;

  @override
  int get hashCode =>
      Object.hash(enabled, content, layout, count, size, opacity, angle);
}

class WatermarkConfig {
  final WatermarkVideoConfig video;
  final WatermarkPdfConfig pdf;

  const WatermarkConfig({
    this.video = WatermarkVideoConfig.defaults,
    this.pdf = WatermarkPdfConfig.defaults,
  });

  static const WatermarkConfig defaults = WatermarkConfig();

  /// يقبل الرد القادم من السيرفر (Map) أو أي قيمة أخرى (⇒ الافتراضي).
  factory WatermarkConfig.fromJson(dynamic json) {
    if (json is! Map) return defaults;
    return WatermarkConfig(
      video: WatermarkVideoConfig.fromJson(json['video']),
      pdf: WatermarkPdfConfig.fromJson(json['pdf']),
    );
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'video': video.toJson(),
        'pdf': pdf.toJson(),
      };
}

/// يبني نص العلامة المائية حسب [content] مع سلسلة fallback تحفظ السلوك القديم
/// (الرقم ثم الاسم ثم الإيميل ثم اليوزرنيم ... ثم "Unknown User").
///   phone    : phone → name → email → username
///   username : username → phone → name → email
///   both     : سطران (username ثم phone)، وإن غاب كلاهما نرجع لسلسلة fallback
String buildWatermarkText({
  required String content,
  String phone = '',
  String username = '',
  String name = '',
  String email = '',
}) {
  String firstNonEmpty(List<String> values) {
    for (final v in values) {
      final t = v.trim();
      if (t.isNotEmpty) return t;
    }
    return '';
  }

  String text;
  switch (content) {
    case 'username':
      text = firstNonEmpty([username, phone, name, email]);
      break;
    case 'both':
      final parts = <String>[];
      for (final v in [username, phone]) {
        final t = v.trim();
        if (t.isNotEmpty && !parts.contains(t)) parts.add(t);
      }
      text = parts.isNotEmpty
          ? parts.join('\n')
          : firstNonEmpty([name, email]);
      break;
    case 'phone':
    default:
      text = firstNonEmpty([phone, name, email, username]);
  }
  return text.isNotEmpty ? text : 'Unknown User';
}
