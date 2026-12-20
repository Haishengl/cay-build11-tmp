import Foundation

#if DEBUG

nonisolated enum CayTTSFormatProbe {

    /// 用真实 TTS 求值路径验证 cay 短名 API 是否可用。
    /// 返回形如 "md5=ok urlEncode=ok urlEncodeURI=ok base64=ok log=ok" 的摘要。
    nonisolated static func run() -> String {
        let source = TtsSource(
            cay: 1,
            id: "cay-format-probe",
            name: "probe",
            url: "https://example.com/probe",
            contentType: nil,
            concurrentRate: nil,
            enabledCookieJar: nil,
            header: nil,
            loginCheckJs: nil,
            jsLib: nil,
            loginUi: nil,
            values: nil,
            enabled: true
        )

        var results: [String] = []

        func check(_ label: String, _ script: String, expected: String) {
            do {
                let value = try TtsUrlBuilder.evaluateJS(script: script, source: source, text: "测试", speed: 10)
                if value == expected {
                    results.append("\(label)=ok")
                } else {
                    results.append("\(label)=mismatch(\(value))")
                }
            } catch {
                results.append("\(label)=fail(\(error.localizedDescription))")
            }
        }

        check("md5Encode", "cay.md5Encode('cay')", expected: "285d7b6cf94d8fdc657edaa73c2f07f3")
        check("encodeURIComponent", "cay.encodeURIComponent('a b&c')", expected: "a%20b%26c")
        check("encodeURI", "cay.encodeURI('a b&c')", expected: "a+b%26c")
        check("base64Encode", "cay.base64Encode('cay')", expected: "Y2F5")
        check("log", "cay.log('probe'); 'ok'", expected: "ok")
        check("noJavaNamespace", "typeof java === 'undefined' ? 'absent' : 'present'", expected: "absent")

        return results.joined(separator: " ")
    }
}

#endif
