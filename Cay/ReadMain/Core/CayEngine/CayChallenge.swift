import Foundation









nonisolated enum CayChallengeKind: String {
    case cloudflare = "Cloudflare 验证"
    case captcha = "验证码"
    case blocked = "访问被拦截"
}

nonisolated enum CayChallengeDetector {

    
    static func detect(status: Int, headers: [String: String], body: String) -> CayChallengeKind? {
        
        let size = body.utf8.count
        let head = String(body.prefix(6000))
        let lower = head.lowercased()

        
        if headers["cf-mitigated"]?.lowercased() == "challenge" { return .cloudflare }
        
        
        let strongMarkers = ["just a moment", "checking your browser", "cf-browser-verification",
                             "enable javascript and cookies to continue", "attention required! | cloudflare",
                             "_cf_chl_opt", "cf_chl_"]
        let weakMarkers = ["cf-chl", "challenge-platform"]
        if size < 120_000, [200, 403, 429, 503].contains(status) {
            let strong = strongMarkers.contains { lower.contains($0) }
            let weak = weakMarkers.contains { lower.contains($0) }
            
            let cfTrait = lower.contains("cloudflare") || lower.contains("cf_chl") || lower.contains("cf-browser")
            if strong && (status != 200 || cfTrait) { return .cloudflare }
            if weak && status != 200 { return .cloudflare }
        }

        
        if status == 403 || status == 429 || status == 503 || status == 405 || status == 200 {
            if size < 60_000 {
                let captchaMarkers = ["geetest", "hcaptcha", "g-recaptcha", "turnstile", "captcha-container",
                                      "ddos-guard", "waf_captcha", "aliyun_waf", "nc_wrapper", "tcaptcha",
                                      "slide-verify", "verify.html"]
                let zhMarkers = ["人机验证", "安全验证", "请完成验证", "请输入验证码", "滑动验证",
                                 "访问验证", "系统检测到异常", "访问过于频繁", "异常流量", "请点击验证", "拖动滑块"]
                if captchaMarkers.contains(where: { lower.contains($0) }) && status != 200 { return .captcha }
                let zhHit = zhMarkers.filter { head.contains($0) }.count
                if zhHit >= 1 && status != 200 { return .captcha }
                
                if zhHit >= 1 && size < 8_000 && captchaMarkers.contains(where: { lower.contains($0) }) { return .captcha }
            }
        }
        if status == 403 && size < 2_000 && lower.contains("access denied") { return .blocked }
        return nil
    }

    
    static func isChallengePage(title: String, text: String) -> Bool {
        let t = title.lowercased()
        let x = String(text.prefix(1500)).lowercased()
        if t.contains("just a moment") || t.contains("attention required") || t.contains("请稍候")
            || t.contains("安全验证") || t.contains("人机验证") || t.contains("verify") && t.contains("human") { return true }
        if x.contains("checking your browser") || x.contains("verify you are human")
            || x.contains("正在验证您是否是真人") || x.contains("请完成以下验证") || x.contains("拖动滑块")
            || x.contains("请完成安全验证") || x.contains("enable javascript and cookies") { return true }
        return false
    }
}

nonisolated enum CayChallengeError: LocalizedError {
    case needsVerification(host: String, kind: CayChallengeKind)
    case cancelled(host: String)
    var errorDescription: String? {
        switch self {
        case .needsVerification(let host, let kind):
            return "\(host) 触发了\(kind.rawValue)，需要先在内置浏览器里完成验证"
        case .cancelled(let host):
            return "\(host) 的人机验证已取消"
        }
    }
}

nonisolated enum CayChallenge {
    
    @TaskLocal static var interactive: Bool = true

    
    nonisolated(unsafe) static weak var host: CayChallengeHost?

    static let enabledKey = "cay.challenge.auto"
    static var enabled: Bool {
        get { (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }
}


protocol CayChallengeHost: AnyObject {
    func presentChallenge(url: String, userAgent: String?) async throws -> Bool
}

actor CayChallengeSolver {
    static let shared = CayChallengeSolver()
    private var inflight: [String: Task<Bool, Never>] = [:]
    private var coolDown: [String: Date] = [:]
    
    private let coolDownSeconds: TimeInterval = 60

    func isCoolingDown(host key: String) -> Bool {
        if let until = coolDown[key], until > Date() { return true }
        return false
    }

    func clearCoolDown(host key: String) { coolDown[key] = nil }

    
    func solve(url: String, userAgent: String?) async -> Bool {
        guard CayChallenge.host != nil else { return false }
        let key = URL(string: url)?.host ?? url
        if let t = inflight[key] { return await t.value }
        if isCoolingDown(host: key) { return false }
        let task = Task<Bool, Never> {
            guard let host = CayChallenge.host else { return false }
            do { return try await host.presentChallenge(url: url, userAgent: userAgent) }
            catch { return false }
        }
        inflight[key] = task
        let ok = await task.value
        inflight[key] = nil
        if !ok { coolDown[key] = Date().addingTimeInterval(coolDownSeconds) }
        return ok
    }
}
