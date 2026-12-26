// 🔒 كاش صور بيستخدم نفس إعدادات الـ TLS Pinning بتاعة [ApiClient].
//
// ليه: CachedNetworkImage بيستخدم افتراضيًا عميل HTTP تابع للـ package نفسه
// (بيثق في شهادات Windows كلها ومن غير pinning)، وإحنا بنبعت معاه
// x-app-secret و x-device-id و Authorization. فأي CA مزروعة على جهاز الطالب
// (mitmproxy / Fiddler) كانت تقدر تقرا الـ secret من طلبات الصور بس.
//
// دلوقتي صور الامتحانات والبطاقات بتتحمّل بنفس العميل المثبّت (جذور GTS R4 و
// ISRG X1 فقط، واتصال مباشر من غير proxy) اللي بيستخدمه [ApiClient].
//
// ⚠️ لازم يُستخدم **بس** لصور بتتحمّل من دومين الـ API (courses.medaad.online).
// دومين تاني بجذر مختلف هيفشل في التحقق من الشهادة (زي الـ CDN بتاع الفيديو،
// اللي محتاج videoCdnExtraRoots).
library;

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/io_client.dart';

import 'api_client.dart';

class PinnedImageCache {
  PinnedImageCache._();

  /// مفتاح كاش مختلف عن الافتراضي (libCachedImageData) عشان الاتنين ما
  /// يتخلطوش؛ الصور بتتحمّل من جديد مرة واحدة بعد التحديث.
  static final CacheManager instance = CacheManager(
    Config(
      'medaadPinnedImages',
      stalePeriod: const Duration(days: 7),
      maxNrOfCacheObjects: 200,
      fileService: HttpFileService(
        httpClient: IOClient(ApiClient.createPinnedHttpClient()),
      ),
    ),
  );
}
