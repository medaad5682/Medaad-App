import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/services/app_state.dart';
import '../../../core/services/teacher_service.dart';
import '../../../data/models/watermark_config.dart';
import '../../widgets/watermark/pdf_watermark_overlay.dart';
import '../../widgets/watermark/video_watermark_overlay.dart';

/// 💧 شاشة تحكم المدرس في العلامة المائية للطلاب (فيديو + PDF) من التطبيق.
///
/// - [level] = 'course' أو 'subject'، و[id] معرّف الكورس/المادة.
/// - لكل نوع (فيديو / PDF) إعداد مستقل. في المادة: مفتاح "اتبع الكورس" لكل نوع.
///   التجاوز "بلوك كامل": عند إلغاء الاتباع تبدأ الحقول بقيم الأب الحالية
///   ولا يتم دمج أي حقل منه بعد ذلك.
/// - المعاينة تستخدم نفس ودجتات الطالب (VideoWatermarkOverlay / PdfWatermarkOverlay)
///   فهي مطابقة لما سيراه الطالب.
/// - نفس عقد لوحة الويب: GET/POST على /teacher/watermark.
class WatermarkSettingsScreen extends StatefulWidget {
  final String level; // 'course' | 'subject'
  final String id;
  final String title;

  const WatermarkSettingsScreen({
    super.key,
    required this.level,
    required this.id,
    required this.title,
  });

  @override
  State<WatermarkSettingsScreen> createState() => _WatermarkSettingsScreenState();
}

class _WatermarkSettingsScreenState extends State<WatermarkSettingsScreen> {
  final TeacherService _service = TeacherService();

  bool _loading = true;
  bool _saving = false;
  String? _error;

  Map<String, dynamic> _payload = {};

  // لكل نوع ('video' / 'pdf')
  final Map<String, bool> _hadOwn = {'video': false, 'pdf': false};
  final Map<String, bool> _follow = {'video': false, 'pdf': false}; // للمادة
  final Map<String, bool> _reset = {'video': false, 'pdf': false}; // للكورس
  final Map<String, bool> _dirty = {'video': false, 'pdf': false};
  final Map<String, Map<String, dynamic>> _form = {'video': {}, 'pdf': {}};

  bool get _isSubject => widget.level == 'subject';
  bool get _ar => AppState.isArabic;
  String _t(String ar, String en) => _ar ? ar : en;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // ───────────────────────── تحميل / تهيئة ─────────────────────────

  Map<String, dynamic> _stripSource(dynamic block) {
    final m = Map<String, dynamic>.from(block is Map ? block : {});
    m.remove('source');
    return m;
  }

  void _applyPayload(Map<String, dynamic> payload) {
    _payload = payload;
    final own = payload['own'] is Map ? Map<String, dynamic>.from(payload['own']) : <String, dynamic>{};
    final parent = payload['parent'] is Map ? Map<String, dynamic>.from(payload['parent']) : <String, dynamic>{};
    final defaults = WatermarkConfig.defaults.toJson();

    for (final kind in ['video', 'pdf']) {
      final hasOwn = own[kind] is Map;
      _hadOwn[kind] = hasOwn;
      _follow[kind] = _isSubject ? !hasOwn : false;
      _reset[kind] = false;
      _dirty[kind] = false;
      _form[kind] = _stripSource(hasOwn ? own[kind] : (parent[kind] ?? defaults[kind]));
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _service.getWatermark(widget.level, widget.id);
      if (!mounted) return;
      setState(() {
        _applyPayload(data);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  // ───────────────────────── القيم المعروضة ─────────────────────────

  Map<String, dynamic> _parentBlock(String kind) {
    final parent = _payload['parent'];
    if (parent is Map && parent[kind] is Map) return _stripSource(parent[kind]);
    return Map<String, dynamic>.from(WatermarkConfig.defaults.toJson()[kind] as Map);
  }

  String _parentLabel(String kind) {
    final parent = _payload['parent'];
    final src = (parent is Map && parent[kind] is Map) ? parent[kind]['source'] : null;
    return src == 'course'
        ? _t('إعدادات الكورس', 'the course settings')
        : _t('الإعدادات الافتراضية', 'the default settings');
  }

  /// القيم الفعلية المعروضة (لو "اتبع الأب" نعرض قيم الأب للقراءة فقط)
  Map<String, dynamic> _view(String kind) {
    if (_follow[kind] == true) return _parentBlock(kind);
    if (_reset[kind] == true) {
      return Map<String, dynamic>.from(WatermarkConfig.defaults.toJson()[kind] as Map);
    }
    return _form[kind]!;
  }

  bool _readOnly(String kind) => _isSubject && _follow[kind] == true;

  void _setField(String kind, String field, dynamic value) {
    setState(() {
      final base = _reset[kind] == true
          ? Map<String, dynamic>.from(WatermarkConfig.defaults.toJson()[kind] as Map)
          : _form[kind]!;
      _reset[kind] = false;
      _dirty[kind] = true;
      _form[kind] = {...base, field: value};
    });
  }

  void _toggleFollow(String kind, bool value) {
    setState(() {
      _follow[kind] = value;
      if (!value) {
        // عند إلغاء "اتبع الكورس": نبدأ بقيم الأب الحالية (بلوك كامل)
        if (!(_hadOwn[kind] ?? false)) _form[kind] = _parentBlock(kind);
        _dirty[kind] = true;
      }
    });
  }

  void _doReset(String kind) {
    setState(() {
      _reset[kind] = true;
      _form[kind] = Map<String, dynamic>.from(WatermarkConfig.defaults.toJson()[kind] as Map);
    });
  }

  // ───────────────────────── الحفظ ─────────────────────────

  Future<void> _save() async {
    final settings = <String, dynamic>{};
    for (final kind in ['video', 'pdf']) {
      if (_isSubject) {
        if (_follow[kind] == true) {
          if (_hadOwn[kind] == true) settings[kind] = null; // رجوع لاتباع الكورس
        } else {
          settings[kind] = _view(kind);
        }
      } else if (_reset[kind] == true) {
        if (_hadOwn[kind] == true) settings[kind] = null; // رجوع للافتراضي
      } else if (_dirty[kind] == true || _hadOwn[kind] == true) {
        settings[kind] = _view(kind);
      }
    }

    if (settings.isEmpty) {
      Navigator.pop(context, false);
      return;
    }

    setState(() => _saving = true);
    try {
      await _service.saveWatermark(widget.level, widget.id, settings);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_t('تم حفظ إعدادات العلامة المائية', 'Watermark settings saved')),
          backgroundColor: AppColors.success,
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  // ───────────────────────── مساعدات الواجهة ─────────────────────────

  /// مدى حقل رقمي من limits السيرفر (مع fallback)
  List<double> _range(String kind, String field, double min, double max) {
    final limits = _payload['limits'];
    if (limits is Map && limits[kind] is Map && limits[kind][field] is List) {
      final l = limits[kind][field] as List;
      if (l.length == 2 && l[0] is num && l[1] is num) {
        return [(l[0] as num).toDouble(), (l[1] as num).toDouble()];
      }
    }
    return [min, max];
  }

  double _num(Map<String, dynamic> m, String key, double fallback) {
    final v = m[key];
    return v is num ? v.toDouble() : fallback;
  }

  Widget _slider({
    required String kind,
    required String field,
    required String label,
    required double fallbackMin,
    required double fallbackMax,
    required double fallbackValue,
    required int divisions,
    String unit = '',
    int decimals = 0,
    bool isInt = false,
  }) {
    final v = _view(kind);
    final r = _range(kind, field, fallbackMin, fallbackMax);
    final value = _num(v, field, fallbackValue).clamp(r[0], r[1]).toDouble();
    final disabled = _readOnly(kind);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label, style: TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.bold, fontSize: 13)),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text('${value.toStringAsFixed(decimals)}$unit',
                    style: TextStyle(color: AppColors.accentYellow, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
          Slider(
            value: value,
            min: r[0],
            max: r[1],
            divisions: divisions,
            activeColor: AppColors.accentYellow,
            onChanged: disabled
                ? null
                : (x) => _setField(kind, field, isInt ? x.round() : double.parse(x.toStringAsFixed(2))),
          ),
        ],
      ),
    );
  }

  Widget _dropdown({
    required String kind,
    required String field,
    required String label,
    required Map<String, String> options,
  }) {
    final v = _view(kind);
    final current = options.containsKey(v[field]) ? v[field] as String : options.keys.first;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.bold, fontSize: 13)),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: AppColors.backgroundSecondary,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.textSecondary.withOpacity(0.2)),
            ),
            child: DropdownButton<String>(
              value: current,
              isExpanded: true,
              underline: const SizedBox.shrink(),
              dropdownColor: AppColors.backgroundSecondary,
              style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
              items: options.entries
                  .map((e) => DropdownMenuItem<String>(value: e.key, child: Text(e.value)))
                  .toList(),
              onChanged: _readOnly(kind) ? null : (x) => _setField(kind, field, x),
            ),
          ),
        ],
      ),
    );
  }

  Widget _switch(String kind, String field, String label) {
    final v = _view(kind);
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      activeColor: AppColors.accentYellow,
      title: Text(label, style: TextStyle(color: AppColors.textPrimary, fontSize: 14, fontWeight: FontWeight.bold)),
      value: v[field] == true,
      onChanged: _readOnly(kind) ? null : (x) => _setField(kind, field, x),
    );
  }

  Widget _positionGrid(String kind) {
    final v = _view(kind);
    final selected = v['position'] as String? ?? 'top_right';
    const rows = [
      ['top_left', 'top_center', 'top_right'],
      ['center_left', 'center', 'center_right'],
      ['bottom_left', 'bottom_center', 'bottom_right'],
    ];
    final disabled = _readOnly(kind);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: [
          for (final row in rows)
            Row(
              mainAxisAlignment: MainAxisAlignment.start,
              children: [
                for (final pos in row)
                  Padding(
                    padding: const EdgeInsets.only(right: 6, bottom: 6),
                    child: InkWell(
                      onTap: disabled ? null : () => _setField(kind, 'position', pos),
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        width: 38,
                        height: 28,
                        decoration: BoxDecoration(
                          color: selected == pos ? AppColors.accentYellow : AppColors.backgroundSecondary,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: AppColors.textSecondary.withOpacity(0.25)),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _followHeader(String kind) {
    if (_isSubject) {
      final follow = _follow[kind] == true;
      return Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: AppColors.accentYellow.withOpacity(0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.accentYellow.withOpacity(0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              activeColor: AppColors.accentYellow,
              title: Text(
                _t('اتبع ${_parentLabel(kind)}', 'Follow ${_parentLabel(kind)}'),
                style: TextStyle(color: AppColors.textPrimary, fontSize: 14, fontWeight: FontWeight.bold),
              ),
              value: follow,
              onChanged: (x) => _toggleFollow(kind, x),
            ),
            if (follow)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  _t('القيم المعروضة للقراءة فقط — ألغِ الاتباع لتخصيصها لهذه المادة.',
                      'Values are read-only — turn off "follow" to customize them for this subject.'),
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
              ),
          ],
        ),
      );
    }
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        onPressed: () => _doReset(kind),
        icon: Icon(Icons.restart_alt, color: AppColors.accentYellow, size: 18),
        label: Text(_t('استرجاع الافتراضي', 'Restore defaults'),
            style: TextStyle(color: AppColors.accentYellow, fontWeight: FontWeight.bold)),
      ),
    );
  }

  // ───────────────────────── المعاينة ─────────────────────────

  static const String _samplePhone = '01012345678';
  static const String _sampleUsername = 'student_name';

  Widget _videoPreview() {
    final cfg = WatermarkVideoConfig.fromJson(_view('video'));
    final text = buildWatermarkText(content: cfg.content, phone: _samplePhone, username: _sampleUsername);
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Container(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(
                child: Icon(Icons.play_circle_outline, color: Colors.white.withOpacity(0.18), size: 54),
              ),
              if (!cfg.enabled)
                Center(
                  child: Text(_t('العلامة المائية مخفية', 'Watermark hidden'),
                      style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ),
              VideoWatermarkOverlay(config: cfg, text: text, scale: 0.9),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pdfPreview() {
    final cfg = WatermarkPdfConfig.fromJson(_view('pdf'));
    final text = buildWatermarkText(content: cfg.content, phone: _samplePhone, username: _sampleUsername);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 360),
        child: AspectRatio(
          aspectRatio: 1 / 1.3,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(6),
              boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8)],
            ),
            padding: const EdgeInsets.all(16),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Column(
                  children: [
                    for (var i = 0; i < 10; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: FractionallySizedBox(
                            widthFactor: (60 + ((i * 17) % 35)) / 100,
                            child: Container(
                              height: 7,
                              decoration: BoxDecoration(
                                color: const Color(0xFFE3E3E3),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                if (!cfg.enabled)
                  Center(
                    child: Text(_t('العلامة المائية مخفية', 'Watermark hidden'),
                        style: const TextStyle(color: Colors.black45, fontSize: 12)),
                  ),
                PdfWatermarkOverlay(config: cfg, text: text),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ───────────────────────── تبويب الفيديو / الـ PDF ─────────────────────────

  Map<String, String> get _contentOptions => {
        'phone': _t('رقم التليفون', 'Phone number'),
        'username': _t('اسم المستخدم (Username)', 'Username'),
        'both': _t('الاثنان معاً', 'Both'),
      };

  Widget _videoTab() {
    final v = _view('video');
    final isJump = v['motion'] == 'jump';
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _videoPreview(),
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 12),
          child: Text(
            _t('المعاينة تقريبية؛ الشكل النهائي يظهر للطالب داخل المشغل.',
                'Preview is approximate; students see the final look inside the player.'),
            style: TextStyle(color: AppColors.textSecondary, fontSize: 11),
          ),
        ),
        _followHeader('video'),
        _switch('video', 'enabled', _t('إظهار العلامة المائية للطلاب', 'Show watermark to students')),
        _dropdown(kind: 'video', field: 'content', label: _t('المحتوى المعروض', 'Displayed content'), options: _contentOptions),
        _dropdown(
          kind: 'video',
          field: 'motion',
          label: _t('الحركة', 'Motion'),
          options: {
            'jump': _t('متنقلة (تتحرك بشكل عشوائي)', 'Moving (jumps randomly)'),
            'static': _t('ثابتة في مكان محدد', 'Fixed position'),
          },
        ),
        if (isJump) ...[
          _slider(kind: 'video', field: 'interval_sec', label: _t('الانتقال كل', 'Move every'), unit: _t(' ث', ' s'), fallbackMin: 2, fallbackMax: 30, fallbackValue: 4, divisions: 28, isInt: true),
          _slider(kind: 'video', field: 'glide_sec', label: _t('مدة الانزلاق', 'Glide duration'), unit: _t(' ث', ' s'), fallbackMin: 0.5, fallbackMax: 5, fallbackValue: 2, divisions: 9, decimals: 1),
        ],
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 6),
          child: Text(
            isJump ? _t('مكان البداية', 'Starting position') : _t('مكان العلامة', 'Position'),
            style: TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.bold, fontSize: 13),
          ),
        ),
        _positionGrid('video'),
        _slider(kind: 'video', field: 'size', label: _t('حجم الخط', 'Font size'), fallbackMin: 8, fallbackMax: 28, fallbackValue: 12, divisions: 20, isInt: true),
        _slider(kind: 'video', field: 'opacity', label: _t('الشفافية', 'Opacity'), fallbackMin: 0.1, fallbackMax: 1, fallbackValue: 0.85, divisions: 18, decimals: 2),
        _switch('video', 'bg', _t('خلفية سوداء خلف النص', 'Dark background behind text')),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _pdfTab() {
    final v = _view('pdf');
    final isCenter = v['layout'] != 'tiled';
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _pdfPreview(),
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 12),
          child: Text(
            _t('المعاينة تقريبية؛ الشكل النهائي يظهر للطالب داخل عارض الـ PDF.',
                'Preview is approximate; students see the final look inside the PDF viewer.'),
            style: TextStyle(color: AppColors.textSecondary, fontSize: 11),
          ),
        ),
        _followHeader('pdf'),
        _switch('pdf', 'enabled', _t('إظهار العلامة المائية للطلاب', 'Show watermark to students')),
        _dropdown(kind: 'pdf', field: 'content', label: _t('المحتوى المعروض', 'Displayed content'), options: _contentOptions),
        _dropdown(
          kind: 'pdf',
          field: 'layout',
          label: _t('التخطيط', 'Layout'),
          options: {
            'center': _t('نصوص في منتصف الصفحة', 'Texts in the middle of the page'),
            'tiled': _t('مكررة على كامل الصفحة', 'Tiled across the page'),
          },
        ),
        if (isCenter)
          _slider(kind: 'pdf', field: 'count', label: _t('عدد النصوص', 'Number of texts'), fallbackMin: 1, fallbackMax: 4, fallbackValue: 2, divisions: 3, isInt: true),
        _slider(kind: 'pdf', field: 'size', label: _t('حجم الخط', 'Font size'), fallbackMin: 10, fallbackMax: 40, fallbackValue: 16, divisions: 30, isInt: true),
        _slider(kind: 'pdf', field: 'opacity', label: _t('الشفافية', 'Opacity'), fallbackMin: 0.05, fallbackMax: 0.6, fallbackValue: 0.22, divisions: 55, decimals: 2),
        _slider(kind: 'pdf', field: 'angle', label: _t('زاوية الميل', 'Tilt angle'), unit: '°', fallbackMin: -60, fallbackMax: 60, fallbackValue: -28.65, divisions: 120),
        const SizedBox(height: 24),
      ],
    );
  }

  // ───────────────────────── build ─────────────────────────

  @override
  Widget build(BuildContext context) {
    final levelLabel = _isSubject ? _t('المادة', 'Subject') : _t('الكورس', 'Course');

    Widget body;
    if (_loading) {
      body = Center(child: CircularProgressIndicator(color: AppColors.accentYellow));
    } else if (_error != null && _payload.isEmpty) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: AppColors.error)),
              const SizedBox(height: 12),
              ElevatedButton(onPressed: _load, child: Text(_t('إعادة المحاولة', 'Retry'))),
            ],
          ),
        ),
      );
    } else {
      body = Column(
        children: [
          Expanded(
            child: TabBarView(children: [_videoTab(), _pdfTab()]),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _saving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    backgroundColor: AppColors.accentYellow,
                    foregroundColor: AppColors.backgroundPrimary,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  ),
                  child: _saving
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(_t('حفظ', 'Save'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: AppColors.backgroundPrimary,
        appBar: AppBar(
          backgroundColor: AppColors.backgroundPrimary,
          iconTheme: IconThemeData(color: AppColors.textPrimary),
          title: Text(
            '${_t('العلامة المائية', 'Watermark')} — $levelLabel: ${widget.title}',
            style: TextStyle(color: AppColors.textPrimary, fontSize: 15, fontWeight: FontWeight.bold),
            overflow: TextOverflow.ellipsis,
          ),
          bottom: TabBar(
            indicatorColor: AppColors.accentYellow,
            labelColor: AppColors.accentYellow,
            unselectedLabelColor: AppColors.textSecondary,
            tabs: [
              Tab(text: _t('الفيديو', 'Video')),
              Tab(text: _t('ملفات PDF', 'PDF files')),
            ],
          ),
        ),
        body: body,
      ),
    );
  }
}
