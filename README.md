# CamLink Pro 📷 — تطبيق ويندوز (.exe) + تطبيق آيفون (.ipa عبر GitHub)

نظام متكامل يحوّل **جميع كاميرات الآيفون** (الواسعة 0.5x، الرئيسية 1x، زووم Telephoto، الأمامية) إلى **Webcam 4K 60fps** حقيقي على ويندوز مع نقل الصوت عبر **Wi-Fi** أو **كابل USB**.

---

## 1. تثبيت تطبيق الويندوز (تطبيق حقيقي .exe)

1. افتح المجلد:
   `windows-app\dist\`
2. شغّل ملف التثبيت:
   **`CamLink Pro Setup 1.0.0.exe`**
3. اضغط Next ← Install، وسيظهر اختصار **CamLink Pro** على سطح المكتب وقائمة ابدأ كبرنامج ويندوز أصلي مع أيقونة في شريط المهام (System Tray).
4. افتح **CamLink Pro** واضغط **تشغيل Webcam الافتراضي**، ثم اختر **`OBS Virtual Camera`** في Zoom / Discord / Teams / OBS.

---

## 2. توليد ملف الـ `.ipa` للآيفون مجاناً عبر GitHub (بدون Mac)

1. أنشئ مستودع (Repository) جديد على [GitHub.com](https://github.com/new) (اجعله Public أو Private).
2. ارفع مجلدات المشروع (`.github` و `ios-app`) إلى المستودع (عبر GitHub Desktop أو رفع الملفات).
3. ادخل إلى تبويب **Actions** في مستودعك على GitHub.
4. اختر الـ Workflow المسمى **`Build CamLink Pro iOS (.ipa)`** واضغط **Run workflow**.
5. انتظر ~2-3 دقائق حتى يكتمل البناء باللون الأخضر ✅.
6. انزل إلى قسم **Artifacts** واضغط على **`CamLinkPro-iOS-IPA`** لتحميل الملف `CamLinkPro.ipa` على اللابتوب!

---

## 3. تثبيت ملف `CamLinkPro.ipa` على الآيفون من ويندوز (بدون Mac)

1. حمّل برنامج **[Sideloadly](https://sideloadly.io/)** المجاني على ويندوز (وتأكد من تثبيت **iTunes** نسخة الموقع الرسمي وليس متجر مايكروسوفت، أو **Apple Devices**).
2. صل الآيفون باللابتوب بكابل USB ووافق على **Trust / الوثوق** في الآيفون.
3. افتح Sideloadly واسحب ملف **`CamLinkPro.ipa`** بداخله.
4. أدخل حساب Apple ID الخاص بك واضغط **Start**.
5. بعد التثبيت، افتح في الآيفون:
   **الإعدادات (Settings) ← عام (General) ← VPN وإدارة الجهاز (VPN & Device Management)** ← اضغط على حسابك واختر **الوثوق (Trust)**.
6. فعّل **نمط المطور (Developer Mode)** إذا طلب الآيفون ذلك (من الإعدادات ← الخصوصية والأمن ← نمط المطور).
7. افتح تطبيق **CamLink Pro** على الآيفون واستمتع بكامل العدسات بدقة 4K 60fps عبر Wi-Fi أو كابل USB!
