import 'storage_service.dart';

/// يحفظ آخر صفحة قرأها الطالب في كل ملف PDF (استئناف القراءة).
///
/// ملاحظة: اسم الصندوق والمفتاح كما هما حتى تبقى الصفحات المحفوظة سابقاً صالحة.
class PdfAnnotationStore {
  static const String _drawingsBox = 'pdf_drawings_db';

  final String pdfId;
  PdfAnnotationStore(this.pdfId);

  String _k(String suffix) => '${pdfId}_$suffix';

  Future<int> loadLastPage() async {
    final box = await StorageService.openBox(_drawingsBox);
    final v = box.get(_k('last_page'));
    return (v is int && v >= 1) ? v : 1;
  }

  Future<void> saveLastPage(int page) async {
    final box = await StorageService.openBox(_drawingsBox);
    await box.put(_k('last_page'), page);
  }
}
