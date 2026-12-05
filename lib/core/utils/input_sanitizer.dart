/// أدوات تنضيف مدخلات المستخدم من الحروف المخفية (RLM/LRM/bidi/zero-width)
/// اللي بتتضاف من الكيبورد العربي أو الـ copy-paste وبتبوّظ الإيميل (gmail.com + حروف مخفية).
///
/// ⚠️ لا تستخدمها على كلمات المرور: الباسورد لازم يتبعت زي ما هو بالظبط (بما فيه المسافات).
final RegExp _invisibleChars = RegExp(
    r'[\u00AD\u061C\u180E\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\uFEFF]');
final RegExp _nonAscii = RegExp(r'[^\x00-\x7F]');
final RegExp _whitespace = RegExp(r'\s+');

/// يشيل الحروف المخفية ويعمل trim (للـ username / phone / identifier).
String stripInvisible(String value) =>
    value.replaceAll(_invisibleChars, '').trim();

/// تنضيف كامل للإيميل: حروف مخفية + مسافات + أي حرف غير ASCII + lowercase.
String sanitizeEmail(String value) => value
    .replaceAll(_invisibleChars, '')
    .replaceAll(_whitespace, '')
    .replaceAll(_nonAscii, '')
    .toLowerCase();

/// نفس الـ regex المستخدم في الباك اند (ASCII فقط).
final RegExp emailRegex =
    RegExp(r'^[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}$');
