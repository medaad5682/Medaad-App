// أداة توليد قيمة x-app-secret المُعمّاة لنسخة Windows.
//
// التشغيل (مرة واحدة، محليًا على جهازك فقط — أبدًا على أي سيرفر أو CI):
//   dart run tool/encode_secret.dart "القيمة الحقيقية للـ secret"
//
// الناتج (hex) هو اللي يتحط في GitHub Secret باسم WINDOWS_APP_SECRET بدل
// الـ secret الصريح. فك التعمية بيحصل native في
// windows/runner/app_secret_channel.cpp — المفتاح هنا لازم يكون **مطابق
// حرفيًا** لمفتاح kXorKey هناك. لو غيّرت واحد غيّر التاني فورًا.
//
// تذكير: هذا obfuscation (يمنع ظهور القيمة في `strings`) وليس تشفيرًا حقيقيًا.
//
// 🔒 [الجزء 1] الأداة دي بقت للبناء المحلي فقط (flutter run / build على جهازك).
// بناء GitHub Actions بقى يولّد مفتاح XOR عشوائي لكل إصدار بنفسه (راجع
// .github/workflows/windows_build.yml) ومبيستخدمش المفتاح الثابت اللي هنا.

import 'dart:convert';
import 'dart:io';

// 🪟 لازم يطابق kXorKey في windows/runner/app_secret_channel.cpp بالظبط.
const List<int> _xorKey = [
  0x4D, 0x65, 0x64, 0x61, 0x61, 0x64, 0x57, 0x69, //
  0x6E, 0x53, 0x65, 0x63, 0x32, 0x30, 0x32, 0x36, //
];

void main(List<String> args) {
  if (args.isEmpty || args.first.trim().isEmpty) {
    stderr.writeln(
        'الاستخدام: dart run tool/encode_secret.dart "<القيمة الحقيقية>"');
    exit(1);
  }

  final plainBytes = utf8.encode(args.first);
  final encoded = List<int>.generate(
    plainBytes.length,
    (i) => plainBytes[i] ^ _xorKey[i % _xorKey.length],
  );
  final hex = encoded.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  stdout.writeln('ضع القيمة دي في GitHub Secret باسم WINDOWS_APP_SECRET:');
  stdout.writeln(hex);
}
