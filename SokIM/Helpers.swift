import os
import Darwin
import IOKit.hid
import Foundation
import Carbon.HIToolbox

// MARK: - Logger

func debug(_ message: String = "",
           fileID: String = #fileID,
           function: String = #function) {
    if Preferences.debug {
        Logger().debug("\(fileID, privacy: .public): \(function, privacy: .public) \(message, privacy: .public)")
    }
}

func notice(_ message: String = "",
            fileID: String = #fileID,
            function: String = #function) {
    Logger().notice("\(fileID, privacy: .public): \(function, privacy: .public) \(message, privacy: .public)")
}

func warning(_ message: String = "",
             fileID: String = #fileID,
             function: String = #function) {
    Logger().warning("\(fileID, privacy: .public): \(function, privacy: .public) \(message, privacy: .public)")
}

// MARK: - Array & Dictionary

@inlinable func flip<T>(_ array: [T]) -> [T: Int] { Dictionary(uniqueKeysWithValues: zip(array, 0..<array.count)) }
@inlinable func flip<T, U>(_ dictionary: [T: U]) -> [U: T] { dictionary.reduce(into: [:]) { $0[$1.value] = $1.key } }

// MARK: - OS AbsoluteTime

// https://developer.apple.com/library/archive/qa/qa1398/
private var sTimebaseInfo = mach_timebase_info()
func ms(since: UInt64) -> Int64 {
    debug("\(since)")

    let current = mach_absolute_time()

    if sTimebaseInfo.denom == 0 {
        guard mach_timebase_info(&sTimebaseInfo) == KERN_SUCCESS else {
            return 0
        }
    }

    let diff = Int64(current) - Int64(since)
    let nsec = diff * Int64(sTimebaseInfo.numer) / Int64(sTimebaseInfo.denom)

    return nsec / Int64(NSEC_PER_MSEC)
}

func ms(absolute: UInt64) -> UInt64 {
    debug("\(absolute)")

    if sTimebaseInfo.denom == 0 {
        guard mach_timebase_info(&sTimebaseInfo) == KERN_SUCCESS else {
            return 0
        }
    }

    let nsec = UInt64(absolute) * UInt64(sTimebaseInfo.numer) / UInt64(sTimebaseInfo.denom)

    return nsec / UInt64(NSEC_PER_MSEC)
}

// MARK: - Modifier Mapping

private func getModifierMappingPairs_Registry(_ device: IOHIDDevice) -> [[String: UInt64]]? {
    debug()

    var entry = IOHIDDeviceGetService(device)
    var children: Set<io_registry_entry_t> = []
    defer { children.filter { $0 != 0 }.forEach { IOObjectRelease($0) } }

    while entry != 0 {
        if let properties = IORegistryEntryCreateCFProperty(
            entry,
            "HIDEventServiceProperties" as CFString,
            kCFAllocatorDefault,
            .zero
        )?.takeRetainedValue() as? [String: Any],
           let maps = properties["HIDKeyboardModifierMappingPairs"] as? [[String: UInt64]] {
            return maps
        }

        var child: io_registry_entry_t = 0
        IORegistryEntryGetChildEntry(entry, kIOServicePlane, &child)
        children.insert(child)
        entry = child
    }

    warning("HIDKeyboardModifierMappingPairs 없음")
    return nil
}

private func getModifierMappingPairs_UserDefaults(_ device: IOHIDDevice) -> [[String: UInt64]]? {
    debug()

    guard let vendor = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int,
          let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int else {
        warning("VendorID 또는 ProductID 없음")
        return nil
    }

    let key = "com.apple.keyboard.modifiermapping.\(vendor)-\(product)-0"
    let maps = UserDefaults.standard.object(forKey: key) as? [[String: UInt64]]

    guard let maps else {
        warning("com.apple.keyboard.modifiermapping 없음")
        return nil
    }

    return maps
}

/**
 "보조 키(Modifier Keys)" 매핑 설정에 맞는 usage 값 반환
 - [Remapping Keys in macOS 10.12 Sierra](https://developer.apple.com/library/archive/technotes/tn2450/)
 - [Stack Overflow](https://stackoverflow.com/a/37648516)
 */
func getMappedModifierUsage(_ usage: UInt32, _ device: IOHIDDevice) -> UInt32 {
    debug("\(usage) \(device)")

    guard let maps = getModifierMappingPairs_Registry(device) ?? getModifierMappingPairs_UserDefaults(device) else {
        warning("보조 키 매핑이 없음")
        return usage
    }

    for map in maps {
        guard let src = map["HIDKeyboardModifierMappingSrc"],
              let dst = map["HIDKeyboardModifierMappingDst"] else {
            continue
        }

        // 설정에 매핑되어 있으면 맞는 값 반환
        if src & 0xFF == usage {
            debug("\(String(format: "0x%X", src)) -> \(String(format: "0x%X", dst))")

            return UInt32(dst & 0xFF)
        }
    }

    // 설정은 있으나 매핑이 없으면 그대로 반환
    return usage
}

// MARK: - 현재 입력 소스

func currentInputSourceIDs() -> [String] {
    guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
        notice("TIS current 없음")
        return []
    }

    var ids: [String] = []
    if let opaque = TISGetInputSourceProperty(current, kTISPropertyInputSourceID) {
        ids.append(Unmanaged<CFString>.fromOpaque(opaque).takeUnretainedValue() as String)
    }
    if let opaque = TISGetInputSourceProperty(current, kTISPropertyInputModeID) {
        ids.append(Unmanaged<CFString>.fromOpaque(opaque).takeUnretainedValue() as String)
    }
    if let opaque = TISGetInputSourceProperty(current, kTISPropertyBundleID) {
        ids.append(Unmanaged<CFString>.fromOpaque(opaque).takeUnretainedValue() as String)
    }
    return ids
}

func isAppleKoreanInputSource() -> Bool {
    currentInputSourceIDs().contains { $0.contains("com.apple.inputmethod.Korean") }
}

func isSokIMCurrentInputSource() -> Bool {
    let ids = currentInputSourceIDs()
    notice("current input: \(ids.joined(separator: ", "))")
    if ids.contains(where: { $0.contains("kiding.inputmethod.sok") }) {
        return true
    }
    // ABC/애플 두벌식이면 속이 아니다. isIMEActive만으로 참으로 보면
    // 영어 모드인데도 한/A·조합을 속이 계속 가져간다.
    if ids.contains(where: { $0.contains("keylayout") || $0.contains("com.apple.inputmethod.Korean") }) {
        return false
    }
    return appDelegate()?.isIMEActive == true
}

func containsHangul(_ text: String?) -> Bool {
    guard let text else { return false }
    return text.unicodeScalars.contains { scalar in
        (0x1100...0x11FF).contains(scalar.value)
            || (0x3130...0x318F).contains(scalar.value)
            || (0xAC00...0xD7AF).contains(scalar.value)
    }
}

// MARK: - 포커스 앱에 입력 소스 선택 요청

/*
 속이 스스로 TISSelectInputSource로 속을 고르면 메뉴 막대만 속으로 바뀌고,
 포커스 앱은 다시 포커스될 때까지 이전 소스(ABC)로 입력한다.
 입력 메뉴는 키보드 포커스를 가진 앱의 TSM 포트에 선택을 요청하고, 앱이 스스로 전환한다.
 여기서도 같은 요청을 보낸다. https://github.com/laishulu/macism/blob/master/TSMUtils.swift

 비공개 심볼이라 런타임에 찾는다. 없으면 요청하지 못하고, 부른 쪽이 TISSelectInputSource로 대신한다.
 */

private typealias KeyFocusProcessFn = @convention(c) (
    UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<DarwinBoolean>
) -> Int32
private typealias ProcessPIDFn = @convention(c) (
    UnsafePointer<ProcessSerialNumber>, UnsafeMutablePointer<pid_t>
) -> OSStatus
private typealias PerProcessRemotePortFn = @convention(c) (
    CFAllocator?, CFString, pid_t
) -> Unmanaged<CFMessagePort>?
private typealias FlattenInputSourceFn = @convention(c) (
    TISInputSource, UnsafeMutablePointer<Unmanaged<AnyObject>?>
) -> DarwinBoolean

private func privateSymbol<T>(_ name: String, as type: T.Type) -> T? {
    let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    return dlsym(rtldDefault, name).map { unsafeBitCast($0, to: type) }
}

/** 글쇠를 받는 프로세스. Spotlight 같은 비활성 패널이 포커스를 가지면 프런트 앱과 다르다. */
func keyFocusProcessID() -> pid_t? {
    guard let keyFocusProcess = privateSymbol("CPSGetKeyFocusProcess", as: KeyFocusProcessFn.self),
          let processPID = privateSymbol("GetProcessPID", as: ProcessPIDFn.self) else {
        return nil
    }

    var psn = ProcessSerialNumber()
    var ignored: DarwinBoolean = false
    var pid: pid_t = -1
    guard keyFocusProcess(&psn, &ignored) == 0, processPID(&psn, &pid) == noErr, pid > 0 else {
        return nil
    }

    return pid
}

enum InputSourceRequestResult {
    /** 앱이 요청을 받았다. 실제로 바꿨는지는 현재 입력 소스로 확인한다. */
    case accepted
    /** 요청은 앱의 포트에 들어갔지만 제때 답이 없었다. 앱이 뒤늦게 처리할 수 있다. */
    case pending
    /** 요청하지 못했다. */
    case failed
}

private let tsmPortName = "com.apple.tsm.portname"
/** 입력 메뉴가 입력 소스를 고를 때 보내는 메시지 */
private let tsmSelectInputSourceMessageID: Int32 = 7
private let tsmSelectedInputSourceKey = "tsmInputSourceSelectedInpSrcKey"
private let tsmReplyErrorKey = "tsmInputModeReplyToServerErrorKey"
private let tsmRequestTimeout: CFTimeInterval = 0.3
private let tsmRequestQueue = DispatchQueue(label: "com.kiding.inputmethod.sok.tsmRequest")

/**
 pid 프로세스의 TSM 포트에 source 선택을 요청한다. 메인 스레드에서 부른다.
 completion은 메인 스레드에서 불린다. 요청을 보내지 못하면 돌아오기 전에 불린다.
 */
func requestInputSourceSelection(
    _ source: TISInputSource,
    inProcess pid: pid_t,
    completion: @escaping (InputSourceRequestResult) -> Void
) {
    guard let makeRemotePort = privateSymbol("CFMessagePortCreatePerProcessRemote", as: PerProcessRemotePortFn.self),
          let flatten = privateSymbol("_CreateFlattenedInputSource", as: FlattenInputSourceFn.self) else {
        completion(.failed)
        return
    }

    var flattened: Unmanaged<AnyObject>?
    guard flatten(source, &flattened).boolValue,
          let flat = flattened?.takeRetainedValue(),
          let data = CFPropertyListCreateData(
            kCFAllocatorDefault, [tsmSelectedInputSourceKey: flat] as CFDictionary, .xmlFormat_v1_0, 0, nil
          )?.takeRetainedValue(),
          let port = makeRemotePort(kCFAllocatorDefault, tsmPortName as CFString, pid)?.takeRetainedValue() else {
        completion(.failed)
        return
    }

    // 앱은 전환하면서 속(IMK 서버)의 메인 스레드를 부른다. 메인 스레드를 막고 기다리지 않는다.
    tsmRequestQueue.async {
        var reply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(
            port, tsmSelectInputSourceMessageID, data,
            tsmRequestTimeout, tsmRequestTimeout, CFRunLoopMode.defaultMode.rawValue, &reply
        )
        let replyData = reply?.takeRetainedValue()

        var result: InputSourceRequestResult
        switch status {
        case kCFMessagePortSuccess: result = .accepted
        case kCFMessagePortReceiveTimeout: result = .pending
        default: result = .failed
        }

        if result == .accepted, let replyData,
           let plist = CFPropertyListCreateWithData(kCFAllocatorDefault, replyData, 0, nil, nil)?
            .takeRetainedValue() as? [String: Any],
           let error = plist[tsmReplyErrorKey] as? Int, error != 0 {
            result = .failed
        }

        DispatchQueue.main.async { completion(result) }
    }
}

// MARK: - 물리 키보드 Caps Lock 상태

private var state: Bool = false
private var block1 = DispatchWorkItem { }
private var block2 = DispatchWorkItem { }
private let hidQueue = DispatchQueue(label: "com.kiding.inputmethod.sok.capsLockHID")
private var hidManager: IOHIDManager?
private var hidFailureCount = 0

private func makeHIDManager() -> IOHIDManager? {
    let hid = IOHIDManagerCreate(kCFAllocatorDefault, 0)
    IOHIDManagerSetDeviceMatching(hid, [
        kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, // Generic Desktop Page (0x01)
        kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard        // Keyboard (0x06, Collection Application)
    ] as CFDictionary)

    if IOHIDManagerOpen(hid, 0) != kIOReturnSuccess {
        warning("IOHIDManagerOpen 실패")
        return nil
    }

    return hid
}

func setKeyboardCapsLock(enabled: Bool) {
    debug("enabled: \(enabled) (state: \(state))")

    state = enabled

    /** HIS_XPC: Caps Lock 상태는 늘 false */
    block1.cancel()
    block1 = DispatchWorkItem {
        debug("HIS_XPC_SetCapsLockModifierState")
        HIS_XPC_SetCapsLockModifierState(false)
    }

    /** HIS_XPC: Sonoma 이후 커서 밑에 생기는 "버블"/HUD/Indicator/Accessory 방지 */
    for delay in [0, 50, 100] {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: block1)
    }

    block2.cancel()
    block2 = DispatchWorkItem {
        applyKeyboardCapsLockHID(enabled: enabled)
    }
    hidQueue.asyncAfter(deadline: .now() + .milliseconds(30), execute: block2)
}

private func applyKeyboardCapsLockHID(enabled: Bool) {
    if hidManager == nil { hidManager = makeHIDManager() }
    guard let manager = hidManager,
          let devs = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
        warning("IOHIDManagerCopyDevices 실패")
        hidManager = nil
        return
    }

    var wroteLED = false
    for dev in devs {
        /** HID: Caps Lock 상태는 늘 false */
        let serv = IOHIDDeviceGetService(dev)
        var conn: io_connect_t = 0

        guard IOServiceOpen(serv, mach_task_self_, UInt32(kIOHIDParamConnectType), &conn) == KERN_SUCCESS else {
            warning("IOServiceOpen 실패: \(serv)")
            continue
        }
        defer { IOServiceClose(conn) }

        guard IOHIDSetModifierLockState(conn, Int32(kIOHIDCapsLockState), false) == KERN_SUCCESS else {
            warning("IOHIDSetModifierLockState 실패: \(conn)")
            continue
        }

        debug("IOHIDSetModifierLockState 성공: \(dev)")

        /** HID: Caps Lock LED. 일부 내장 키보드 요소는 쓰기가 거절되며 한/A 전환과 무관하다. */
        guard let elems = IOHIDDeviceCopyMatchingElements(dev, [
            kIOHIDElementUsagePageKey: kHIDPage_LEDs,     // LED Page (0x08)
            kIOHIDElementUsageKey: kHIDUsage_LED_CapsLock // Caps Lock (0x02)
        ] as CFDictionary, 0) as? [IOHIDElement] else {
            debug("IOHIDDeviceCopyMatchingElements 실패: \(dev)")
            continue
        }

        let time = mach_absolute_time()
        for elem in elems {
            let val = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, elem, time, enabled ? 1 : 0)
            if IOHIDDeviceSetValue(dev, elem, val) == kIOReturnSuccess {
                wroteLED = true
            } else {
                debug("IOHIDDeviceSetValue 실패: \(elem)")
            }
        }

        if wroteLED {
            debug("IOHIDDeviceSetValue 성공: \(dev)")
        }
    }

    if wroteLED {
        hidFailureCount = 0
    } else {
        hidFailureCount += 1
        if hidFailureCount >= 3 {
            debug("HID manager 재생성")
            hidManager = nil
            hidFailureCount = 0
        }
    }
}

func getKeyboardCapsLock() -> Bool {
    debug("state: \(state)")

    return state
}
