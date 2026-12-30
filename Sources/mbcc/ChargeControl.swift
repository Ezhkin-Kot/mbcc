import Darwin
import Foundation
import ObjectiveC

private let notifyStatusOK: UInt32 = 0
@_silgen_name("notify_register_check")
private func notifyRegisterCheck(_ name: UnsafePointer<CChar>, _ token: UnsafeMutablePointer<Int32>) -> UInt32
@_silgen_name("notify_get_state")
private func notifyGetState(_ token: Int32, _ state: UnsafeMutablePointer<UInt64>) -> UInt32
@_silgen_name("notify_cancel")
private func notifyCancel(_ token: Int32) -> UInt32

struct ChargeConfiguration: Encodable, Equatable, Sendable {
    let limit: Int?
    let availableLimits: [Int]
    let overrideActive: Bool
    let canChargeToFull: Bool
}

// Serializes calls to the system service and keeps synchronous IPC off the UI thread.
actor ChargeControl {
    static let shared = ChargeControl()
    private var client: NSObject?
    private var unsupported = false
    private let topUpKey = "mbcc.pendingTopUp"

    private var pendingTopUp: TopUpCycle? {
        get {
            guard let data = UserDefaults.standard.data(forKey: topUpKey) else { return nil }
            return try? JSONDecoder().decode(TopUpCycle.self, from: data)
        }
        set {
            UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: topUpKey)
        }
    }

    func hasPendingTopUp() -> Bool { pendingTopUp != nil }

    func finishTopUpIfNeeded() throws {
        guard var cycle = pendingTopUp else { return }
        if !cycle.shouldRestore {
            let state = try read()
            cycle.observe(BatteryStatus.read())
            // An already restored cap or another lower cap selected in Settings wins.
            if !state.overrideActive && state.limit != 100 {
                pendingTopUp = nil
                return
            }
            guard cycle.shouldRestore else { return }
            pendingTopUp = cycle
        }
        _ = try restoreChargeLimit(cycle.limit)
        pendingTopUp = nil
    }

    // Keep the Objective-C framework loaded for the lifetime of the process.
    private static let frameworkLoaded = dlopen(
        "/System/Library/PrivateFrameworks/PowerUI.framework/Versions/A/PowerUI", RTLD_NOW
    ) != nil

    enum Failure: LocalizedError {
        case unavailable, invalidState, rejected(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: "Charge controls are unavailable on this Mac or macOS version."
            case .invalidState: "macOS returned an unrecognized charge setting."
            case .rejected(let message): message
            }
        }
    }

    func read() throws -> ChargeConfiguration {
        let client = try connection()
        let limits = try availableLimits(client)
        let target = Int(try scalar(client, "getMCLLimitWithError:", "C24@0:8^@16", as: UInt8.self))
        let mode = try scalar(client, "isMCLCurrentlyEnabled:", "Q24@0:8^@16", as: UInt64.self)
        let override = try fullChargeOverride()
        // macOS 27.3 reports mode 3 and the effective target (100%) during
        // temporarilyDisableMCL. Do not present that target as the saved limit.
        let overrideActive = override || mode == 2 || mode == 3
        let limit: Int? = overrideActive && target == 100 ? nil : (mode == 0 ? 100 : target)
        guard mode <= 3, limit.map(limits.contains) != false else { throw Failure.invalidState }

        // The system menu's visibility flag can be false above the cap even when the
        // charge service accepts a one-time charge. Let the service decide on submit.
        return ChargeConfiguration(limit: limit, availableLimits: limits,
                                   overrideActive: overrideActive,
                                   canChargeToFull: mode == 1 && !overrideActive && target < 100)
    }

    func setLimit(_ limit: Int) throws -> ChargeConfiguration {
        let state = try writeLimit(limit)
        pendingTopUp = nil
        return state
    }

    private func writeLimit(_ limit: Int) throws -> ChargeConfiguration {
        let before = try read()
        guard before.availableLimits.contains(limit), !before.overrideActive else { throw Failure.invalidState }
        if limit == before.limit { return before }
        let client = try connection()
        try command(client, "setMCLLimit:error:", value: UInt8(limit), operation: "Set charge limit")
        let after = try read()
        guard after.limit == limit else { throw Failure.rejected("macOS did not apply the requested charge limit.") }
        return after
    }

    func chargeToFull() throws -> ChargeConfiguration {
        let before = try read()
        guard before.canChargeToFull, let limit = before.limit else {
            throw Failure.rejected("macOS does not currently offer a one-time full charge.")
        }
        // Save before changing the system policy so a restart can't lose the old cap.
        pendingTopUp = TopUpCycle(limit: limit)
        do {
            try toggleManualLimit("temporarilyDisableMCL:", operation: "Charge to full")
        } catch {
            if (try? read().overrideActive) == false { pendingTopUp = nil }
            throw error
        }
        let after = try read()
        guard after.overrideActive else {
            throw Failure.rejected("macOS did not confirm the temporary full charge.")
        }
        return after
    }

    func cancelFullCharge() throws -> ChargeConfiguration {
        let after = try restoreChargeLimit(pendingTopUp?.limit)
        pendingTopUp = nil
        return after
    }

    private func restoreChargeLimit(_ savedLimit: Int?) throws -> ChargeConfiguration {
        var state = try read()
        if state.overrideActive {
            try toggleManualLimit("enableMCL:", operation: "Restore charge limit")
            state = try read()
        } else if savedLimit == nil {
            return state
        }
        guard !state.overrideActive else {
            throw Failure.rejected("macOS has not ended the temporary full charge.")
        }
        if let savedLimit, state.limit != savedLimit {
            state = try writeLimit(savedLimit)
        }
        guard let limit = state.limit, limit < 100 else {
            throw Failure.rejected("macOS did not confirm that the charge limit was restored.")
        }
        return state
    }

    private typealias ErrorPointer = UnsafeMutablePointer<Unmanaged<NSError>?>

    private func toggleManualLimit(_ name: String, operation: String) throws {
        let client = try connection()
        let (selector, imp) = try method(client, name, "B24@0:8^@16")
        typealias Action = @convention(c) (AnyObject, Selector, ErrorPointer) -> Bool
        try check(operation) { error in
            unsafeBitCast(imp, to: Action.self)(client, selector, error)
        }
    }

    private func connection() throws -> NSObject {
        if let client { return client }
        guard !unsupported else { throw Failure.unavailable }
        guard #available(macOS 27, *), Self.frameworkLoaded,
              let cls = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type else {
            unsupported = true
            throw Failure.unavailable
        }
        let initSelector = NSSelectorFromString("initWithClientName:")
        guard let initializer = class_getInstanceMethod(cls, initSelector), matches(initializer, "@24@0:8@16"),
              let raw = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
              let candidate = raw.perform(initSelector, with: "mbcc" as NSString)?.takeRetainedValue() as? NSObject
        else { throw Failure.unavailable }
        let (selector, imp) = try method(candidate, "isMCLSupported", "B16@0:8")
        typealias Supported = @convention(c) (AnyObject, Selector) -> Bool
        guard unsafeBitCast(imp, to: Supported.self)(candidate, selector) else {
            unsupported = true
            throw Failure.unavailable
        }
        client = candidate
        return candidate
    }

    private func availableLimits(_ client: NSObject) throws -> [Int] {
        let (selector, imp) = try method(client, "availableChargeLimitsWithError:", "@24@0:8^@16")
        typealias Available = @convention(c) (AnyObject, Selector, ErrorPointer) -> Unmanaged<NSArray>?
        var error: Unmanaged<NSError>?
        let values = unsafeBitCast(imp, to: Available.self)(client, selector, &error)?.takeUnretainedValue()
        if let error { throw error.takeUnretainedValue() }
        guard let numbers = values as? [Int] else { throw Failure.invalidState }
        let limits = Set(numbers.filter { (80...100).contains($0) }).sorted()
        guard limits.contains(100), limits.count > 1 else { throw Failure.unavailable }
        return limits
    }

    private func scalar<T>(_ client: NSObject, _ name: String, _ signature: String, as type: T.Type) throws -> T {
        let (selector, imp) = try method(client, name, signature)
        var error: Unmanaged<NSError>?
        let value: Any
        switch type {
        case is UInt8.Type:
            typealias Read = @convention(c) (AnyObject, Selector, ErrorPointer) -> UInt8
            value = unsafeBitCast(imp, to: Read.self)(client, selector, &error)
        case is UInt64.Type:
            typealias Read = @convention(c) (AnyObject, Selector, ErrorPointer) -> UInt64
            value = unsafeBitCast(imp, to: Read.self)(client, selector, &error)
        default: throw Failure.invalidState
        }
        if let error { throw error.takeUnretainedValue() }
        guard let result = value as? T else { throw Failure.invalidState }
        return result
    }

    private func command(_ client: NSObject, _ name: String, value: UInt8, operation: String) throws {
        let (selector, imp) = try method(client, name, "B28@0:8C16^@20")
        typealias Write = @convention(c) (AnyObject, Selector, UInt8, ErrorPointer) -> Bool
        try check(operation) { error in
            unsafeBitCast(imp, to: Write.self)(client, selector, value, error)
        }
    }

    private func check(_ operation: String, _ call: (ErrorPointer) -> Bool) throws {
        var error: Unmanaged<NSError>?
        let accepted = call(&error)
        if let error { throw error.takeUnretainedValue() }
        guard accepted else { throw Failure.rejected("\(operation): macOS rejected the request.") }
    }

    private func method(_ client: NSObject, _ name: String, _ signature: String) throws -> (Selector, IMP) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: client), selector), matches(method, signature)
        else { throw Failure.unavailable }
        return (selector, method_getImplementation(method))
    }

    private func matches(_ method: Method, _ signature: String) -> Bool {
        method_getTypeEncoding(method).map { String(cString: $0) == signature } == true
    }

    private func fullChargeOverride() throws -> Bool {
        var token: Int32 = 0
        let name = "com.apple.system.powersources.chargingtofulloverride"
        let result = name.withCString { notifyRegisterCheck($0, &token) }
        guard result == notifyStatusOK else { throw Failure.unavailable }
        defer { _ = notifyCancel(token) }
        var state: UInt64 = 0
        guard notifyGetState(token, &state) == notifyStatusOK else { throw Failure.unavailable }
        return state != 0
    }
}
