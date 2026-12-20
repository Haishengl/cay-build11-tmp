import Foundation
import JavaScriptCore
import Darwin












nonisolated enum JSSandbox {
    typealias ShouldTerminate = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?) -> Bool
    typealias SetTimeLimit = @convention(c) (OpaquePointer?, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void
    typealias GetGroup = @convention(c) (OpaquePointer?) -> OpaquePointer?

    nonisolated(unsafe) private static let frameworkHandle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore",
        RTLD_NOW | RTLD_LOCAL
    )

    private static let setTimeLimit: SetTimeLimit? = {
        guard let frameworkHandle,
              let symbol = dlsym(frameworkHandle, "JSContextGroupSetExecutionTimeLimit") else { return nil }
        return unsafeBitCast(symbol, to: SetTimeLimit.self)
    }()

    private static let getGroup: GetGroup? = {
        guard let frameworkHandle,
              let symbol = dlsym(frameworkHandle, "JSContextGetGroup") else { return nil }
        return unsafeBitCast(symbol, to: GetGroup.self)
    }()

    
    private static let terminateCallback: ShouldTerminate = { _, _ in true }

    
    static var isAvailable: Bool { setTimeLimit != nil && getGroup != nil }

    
    
    
    
    
    
    
    
    @discardableResult
    static func arm(_ context: JSContext, seconds: TimeInterval) -> Bool {
        guard let setTimeLimit, let getGroup,
              let group = getGroup(context.jsGlobalContextRef) else { return false }
        
        setTimeLimit(group, max(seconds, 0.05), terminateCallback, nil)
        return true
    }

    
    
    
    static func isTerminationMessage(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("terminated execution")
            || lowered.contains("execution terminated")
            || lowered.contains("terminatedexecutionexception")
    }
}
