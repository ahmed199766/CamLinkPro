# CamLink Pro 1.1.0 — تسليم App Store

## اللي يحتاجه الإصدار

1. اختبر أولاً ملف GitHub Actions المسمى `CamLinkPro-iOS-Unsigned-IPA` محلياً مع ويندوز 1.1.0. هذا المسار للتجربة على الجهاز. للبناء الموقّع استخدم المسار أدناه.
2. احسم الاسم قبل فتح السجل العام. الاسم الحالي **CamLink Pro** قريب من [Elgato Cam Link 4K](https://www.elgato.com/us/en/p/cam-link-4k) في فئة مشابهة. تحقّق من حقك باستخدام الاسم أو اختر اسماً مميزاً. حدّث اسم العرض والأيقونة عند الحاجة قبل تقديم لقطات المتجر.
3. انشر [سياسة الخصوصية](PRIVACY.md) على صفحة HTTPS عامة، وجهّز صفحة دعم فيها وسيلة تواصل فعلية. ضع رابطَي الخصوصية والدعم في App Store Connect. يستخدم الإصدار الموقّع رابط الخصوصية داخل التطبيق أيضاً.
4. جهّز حساب Apple Developer وسجّل Bundle ID تختاره أنت. أنشئ السجل المطابق في App Store Connect. قدّم وصفاً ولقطات حقيقية من الأجهزة المدعومة، جاوب استبيان العمر، وراجع استبيان الخصوصية بعد البناء النهائي.
5. راجع أسئلة [تصدير التشفير](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance) الخاصة بحسابك وتوزيعك. Wi-Fi الأصلي يستخدم TLS عبر أطر النظام لسرية البث. المشروع لا يضع إجابة افتراضية لاستبيان التصدير.

## البناء الموقّع من ويندوز عبر GitHub

استخدم نسخة المصدر في مستودع GitHub الذي تديره. في بيئة Actions اسمها `app-store`، اضبط المتغيرات `APPLE_TEAM_ID` و`APP_BUNDLE_ID` و`PRIVACY_POLICY_URL`، وأضف القيم التالية في قسم Secrets فقط:

- `DISTRIBUTION_P12_BASE64` لشهادة Apple Distribution ومفتاحها في ملف p12.
- `DISTRIBUTION_P12_PASSWORD` لكلمة مرور ملف الشهادة.
- `APP_STORE_PROFILE_BASE64` لملف توزيع App Store المطابق لشهادة وباقة التطبيق.

شغّل **Build signed CamLink Pro App Store archive** برقم بناء جديد. يتطلب Xcode وiOS SDK 26 على الأقل. ينتج `CamLinkPro-AppStore-IPA` عند نجاح البناء والتوقيع، وبعدها ارفع الملف إلى App Store Connect بالطريقة التي تدعمها Apple لحسابك. هذا المسار يحفظ ملف IPA فقط. [متطلبات Apple للبناء](https://developer.apple.com/support/upcoming-requirements/)

## تحقق على الأجهزة قبل المراجعة

- افحص المعاينة المحلية بدون كمبيوتر. افحص رفض إذن الكاميرا والميكروفون والشبكة ثم إعادة الإذن.
- جرّب USB على جهاز موثوق. جرّب Wi-Fi من رمز الإصدار الجديد، ثم جرّب الإلغاء وفقد الاتصال وإعادة الاقتران. اختبر شبكة IPv6، وأجهزة iPhone وiPad المدعومة.
- جرّب جلسة 1080p/30 في Zoom وكاميرا ويندوز. صوّر ساعة تعرض أجزاء الثانية من الكاميرا نفسها وصوّر المصدر والشاشة معاً لقياس التأخير الحقيقي. كرّر قبل التحديث وبعده بالإعدادات نفسها. قيمة الشبكة داخل CamLink لا تشمل التقاط الصورة وعرض Zoom.
- صوّر بطاقة عليها كتابة وسهم علوي. جرّب الكاميرا الأمامية والخلفية في الوضع العمودي والأفقي بالاتجاهين. في Zoom عطّل قلب المعاينة الذاتية عند المقارنة، وافحص الصورة من جهاز المشاهد أو من التسجيل.
- تأكّد أن الميكروفون يبدأ مطفأ، وأن إيقاف المشاركة أو الانتقال للخلفية يوقف وصول الصوت والصورة إلى اللابتوب.
- اختبر النسخة الموقّعة عبر TestFlight قبل إرسالها للمراجعة. قارن شاشة الخصوصية وإفصاحات App Store Connect مع الإصدار الذي سترفعه.

## نص لملاحظات App Review

CamLink Pro provides an on-device camera preview and streams video from an iPhone or iPad to its Windows companion app. On the first screen, tap the camera preview button and grant camera permission to test the local preview without a companion. For full end-to-end testing, install the Windows companion and open its pairing screen. In the iOS app, tap the QR button, scan the companion's current native-app QR code, and approve video sharing. Alternatively, connect a trusted iOS device by USB, then select USB video sharing in the iOS app. Microphone sharing is optional and starts off. Tap Stop Sharing to end the stream.

أرفق رابط تنزيل ويندوز الفعلي، متطلبات OBS لاختبار إخراج الكاميرا الافتراضية، وفيديو يوضح التجربة من الجهتين. [إرشادات App Review](https://developer.apple.com/app-store/review/guidelines/)
