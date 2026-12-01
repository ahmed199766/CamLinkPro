import SwiftUI

struct PrivacyPolicyView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PrivacyPolicyContent()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("تم") { dismiss() }
                    }
                }
        }
    }
}

struct PrivacyPolicyContent: View {
    private var policyURL: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CamLinkPrivacyPolicyURL") as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("الكاميرا والميكروفون").font(.headline)
                Text("المعاينة تبقى على الآيفون إلى أن تختار المشاركة. يُرسل التطبيق الفيديو مباشرةً إلى اللابتوب الذي تختاره عبر USB أو اتصال Wi-Fi مشفّر. الميكروفون مطفأ افتراضياً ولا يُرسل صوته إلا عند تشغيله من الآيفون.")
                Text("الاحتفاظ بالبيانات").font(.headline)
                Text("يعالج CamLink Pro الصوت والصورة مؤقتاً لإيصال البث. لا يسجّل البث أو يرفعه إلى خوادم المطوّر. لا توجد حسابات أو إعلانات أو أدوات تتبّع. التطبيقات التي تختار تشغيل الكاميرا فيها، مثل Zoom، تتعامل مع البث وفق سياساتها وقد تسجله إذا طلبت منها ذلك.")
                Text("التحكّم بالمشاركة").font(.headline)
                Text("تقدر توقف مشاركة الفيديو أو الصوت من داخل التطبيق، أو تسحب أذونات الكاميرا والميكروفون والشبكة المحلية من إعدادات الآيفون. تنتهي المشاركة أيضاً عند الانتقال إلى الخلفية.")
                if let policyURL = policyURL {
                    Link("سياسة الخصوصية على الويب والتواصل", destination: policyURL)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("سياسة الخصوصية")
        .navigationBarTitleDisplayMode(.inline)
    }
}
