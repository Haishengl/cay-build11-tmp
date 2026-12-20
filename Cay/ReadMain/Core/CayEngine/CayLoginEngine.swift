import Foundation

nonisolated struct CayLoginField: Sendable {
    var name: String
    var type: String?
    var displayName: String?
    var defaultValue: String?
    var chars: [String?]?
    var action: String?
    var longClick: String?
    var style: LoginUiStyle?

    var uiItem: LoginUiItem {
        LoginUiItem(
            name: name,
            type: type,
            displayName: displayName,
            defaultValue: defaultValue,
            chars: chars,
            action: action,
            longClick: longClick,
            style: style
        )
    }
}

nonisolated struct CayLoginInitResult: Sendable {
    var mode: String
    var rows: [LoginUiItem]
    var formValues: [String: String]
    var webViewURL: String?
    var webViewHeaders: [String: String]
}

nonisolated struct CayLoginActionResult: Sendable {
    var ok: Bool
    var exception: String?
    var openExternalURL: String?
    var rows: [LoginUiItem]?
    var formValues: [String: String]?
}

nonisolated struct CayLoginSubmitResult: Sendable {
    var ok: Bool
    var shouldDismiss: Bool
    var exception: String?
}

nonisolated struct CayLoginAuthInfo: Sendable {
    var rawLoginHeader: String?
    var headers: [String: String]
}

nonisolated enum CayLoginEngine {

    static func jsonText(_ value: JSONValue?) -> String? {
        guard let value, !value.isNull else { return nil }
        switch value {
        case .string(let s): return s
        default: return value.text
        }
    }

    static func fields(from source: BookSource) -> [CayLoginField] {
        guard let login = source.login else { return [] }
        var result: [CayLoginField] = (login.fields ?? []).map { field in
            CayLoginField(
                name: field.key,
                type: field.type,
                displayName: field.label,
                defaultValue: jsonText(field.defaultValue),
                chars: field.choices?.map { jsonText($0.value) },
                action: field.action,
                longClick: field.longClick,
                style: decodeStyle(field.style)
            )
        }
        for action in login.actions ?? [] {
            result.append(CayLoginField(
                name: action.call,
                type: "button",
                displayName: action.label,
                defaultValue: nil,
                chars: nil,
                action: action.call,
                longClick: nil,
                style: nil
            ))
        }
        return result
    }

    static func initialValues(from source: BookSource) -> [String: String] {
        var values: [String: String] = [:]
        for field in fields(from: source) where field.type?.lowercased() != "button" {
            if let def = field.defaultValue, !def.isEmpty {
                values[field.name] = def
            } else if let first = field.chars?.compactMap({ $0 }).first {
                values[field.name] = first
            }
        }
        return values
    }

    static func loginInit(source: BookSource) -> CayLoginInitResult {
        let sourceFields = source.login?.fields ?? []
        let hasForm = !sourceFields.isEmpty || !(source.login?.actions ?? []).isEmpty
        let mode = hasForm ? "form" : "webView"
        return CayLoginInitResult(
            mode: mode,
            rows: fields(from: source).map { $0.uiItem },
            formValues: initialValues(from: source),
            webViewURL: source.loginUrl,
            webViewHeaders: source.headers ?? [:]
        )
    }

    static func applyLogin(_ values: [String: String], to source: BookSource) -> [String: JSONValue] {
        var login: [String: JSONValue] = [:]
        for (key, value) in values { login[key] = .string(value) }
        return login
    }

    static func loginAction(
        source: BookSource,
        rowName: String,
        action: String?,
        isLongClick: Bool,
        formData: [String: String]
    ) async -> CayLoginActionResult {
        let call = action ?? source.login?.fields?.first { $0.key == rowName }?.action
        guard let call, !call.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return CayLoginActionResult(ok: false, exception: "登录项「\(rowName)」未配置动作", openExternalURL: nil, rows: nil, formValues: nil)
        }
        let runner = CaySourceBridge.makeRunner(source)
        runner.update(login: applyLogin(formData, to: source))
        let spec = LoginAction(label: rowName, call: call)
        do {
            let value = try await runner.runLoginAction(spec)
            var result = CayLoginActionResult(ok: true, exception: nil, openExternalURL: nil, rows: nil, formValues: nil)
            if let object = value.objectValue {
                if let url = object["openUrl"]?.text ?? object["openExternalUrl"]?.text ?? object["url"]?.text,
                   url.hasPrefix("http") {
                    result.openExternalURL = url
                }
                result.rows = parseFields(object["rows"] ?? object["fields"])
                result.formValues = parseValues(object["formValues"])
                if let ok = object["ok"]?.boolValue { result.ok = ok }
                if let message = object["exception"]?.text ?? object["message"]?.text { result.exception = message }
            } else if !value.text.isEmpty {
                let text = value.text
                result.openExternalURL = text.hasPrefix("http") ? text : nil
                if !text.hasPrefix("http") { result.exception = text }
            }
            return result
        } catch {
            return CayLoginActionResult(ok: false, exception: error.localizedDescription, openExternalURL: nil, rows: nil, formValues: nil)
        }
    }

    static func loginSubmit(source: BookSource, formData: [String: String]) async -> CayLoginSubmitResult {
        let runner = CaySourceBridge.makeRunner(source)
        runner.update(login: applyLogin(formData, to: source))
        if let action = source.login?.actions?.first {
            do {
                _ = try await runner.runLoginAction(action)
            } catch {
                return CayLoginSubmitResult(ok: false, shouldDismiss: false, exception: error.localizedDescription)
            }
        }
        guard source.login?.check != nil else {
            return CayLoginSubmitResult(ok: true, shouldDismiss: true, exception: nil)
        }
        do {
            let result = try await runner.checkLogin()
            return CayLoginSubmitResult(ok: result.loggedIn, shouldDismiss: result.loggedIn, exception: result.message)
        } catch {
            return CayLoginSubmitResult(ok: false, shouldDismiss: false, exception: error.localizedDescription)
        }
    }

    static func loginAuthInfo(
        source: BookSource,
        extraHeaders: [String: String],
        observedCookie: String
    ) -> CayLoginAuthInfo {
        let store = SourceStore(sourceId: source.id)
        let snapshot = store.snapshot()
        let header = snapshot["loginHeader"]?.text
        var headers = extraHeaders
        if let object = snapshot["loginHeaders"]?.objectValue {
            for (key, value) in object { headers[key] = value.text }
        }
        let jarCookie = CookieJar.shared.cookieString(for: URL.smart(from: source.baseUrl))
        if !jarCookie.isEmpty { headers["Cookie"] = jarCookie }
        else if !observedCookie.isEmpty { headers["Cookie"] = observedCookie }
        return CayLoginAuthInfo(rawLoginHeader: header, headers: headers)
    }

    static func loginClearAuth(source: BookSource, clearLoginInfo: Bool) {
        let store = SourceStore(sourceId: source.id)
        store.remove("loginHeader")
        store.remove("loginHeaders")
        CookieJar.shared.remove(for: source.baseUrl)
    }

    static func loginDismiss(source: BookSource, formData: [String: String], hasChange: Bool) {
        guard hasChange else { return }
        let store = SourceStore(sourceId: source.id)
        for (key, value) in formData { store.set(key, .string(value)) }
    }

    private static func decodeStyle(_ value: JSONValue?) -> LoginUiStyle? {
        guard let object = value?.objectValue else { return nil }
        return LoginUiStyle(
            layoutFlexGrow: object["layout_flexGrow"]?.doubleValue,
            layoutFlexShrink: object["layout_flexShrink"]?.doubleValue,
            layoutFlexBasisPercent: object["layout_flexBasisPercent"]?.doubleValue,
            layoutWrapBefore: object["layout_wrapBefore"]?.boolValue,
            layoutJustifySelf: object["layout_justifySelf"]?.stringValue
        )
    }

    private static func parseFields(_ value: JSONValue?) -> [LoginUiItem]? {
        guard let array = value?.arrayValue else { return nil }
        let fields = array.compactMap { item -> CayLoginField? in
            guard let object = item.objectValue else { return nil }
            return CayLoginField(
                name: object["name"]?.text ?? "",
                type: object["type"]?.text,
                displayName: object["displayName"]?.text ?? object["label"]?.text,
                defaultValue: jsonText(object["default"] ?? object["defaultValue"]),
                chars: (object["chars"]?.arrayValue ?? object["choices"]?.arrayValue)?.map { jsonText($0) },
                action: object["action"]?.text,
                longClick: object["longClick"]?.text,
                style: decodeStyle(object["style"])
            )
        }
        return fields.map { $0.uiItem }
    }

    private static func parseValues(_ value: JSONValue?) -> [String: String]? {
        guard let object = value?.objectValue else { return nil }
        var result: [String: String] = [:]
        for (key, item) in object { result[key] = jsonText(item) ?? "" }
        return result
    }
}
