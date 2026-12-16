import Foundation
import IOKit
import IOKit.usb

/// One USB device as macOS sees it, with who has claimed it.
public struct USBDeviceSnapshot: Sendable, Equatable {
    public struct Interface: Sendable, Equatable {
        public var interfaceClass: Int
        public var subclass: Int
        public var `protocol`: Int
        public var name: String
        /// "pid 354, Google Drive" when a program has claimed it, else nil.
        public var owner: String?

        public init(interfaceClass: Int, subclass: Int, protocol: Int, name: String = "", owner: String? = nil) {
            self.interfaceClass = interfaceClass
            self.subclass = subclass
            self.protocol = `protocol`
            self.name = name
            self.owner = owner
        }

        /// MTP is vendor-specific (0xFF/0xFF, named "MTP"); some phones use the PTP class (6).
        var isFileTransfer: Bool {
            (interfaceClass == 0xFF && subclass == 0xFF && name.uppercased().contains("MTP"))
                || interfaceClass == 6
        }
        /// Android Debug Bridge (USB debugging).
        var isADB: Bool { interfaceClass == 0xFF && subclass == 0x42 && `protocol` == 1 }
    }

    public var name: String
    public var vendorID: Int
    public var productID: Int
    public var serial: String
    public var owner: String?
    public var interfaces: [Interface]
    /// Bits per second the cable and port negotiated, e.g. 480_000_000 for USB 2.0.
    public var linkSpeed: Int64?

    public init(name: String, vendorID: Int, productID: Int, serial: String = "", owner: String? = nil,
                interfaces: [Interface], linkSpeed: Int64? = nil) {
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.serial = serial
        self.owner = owner
        self.interfaces = interfaces
        self.linkSpeed = linkSpeed
    }

    /// "USB 2.0 (480 Mbit/s)", "USB 3.2 Gen 1 (5 Gbit/s)".
    public static func describeLink(_ bitsPerSecond: Int64) -> String {
        switch bitsPerSecond {
        case ..<12_000_001: return "USB 1.1 (\(bitsPerSecond / 1_000_000) Mbit/s)"
        case ..<480_000_001: return "USB 2.0 (480 Mbit/s)"
        case ..<5_000_000_001: return "USB 3.2 Gen 1 (5 Gbit/s)"
        case ..<10_000_000_001: return "USB 3.2 Gen 2 (10 Gbit/s)"
        default: return "USB 3.2 Gen 2x2 or faster (\(bitsPerSecond / 1_000_000_000) Gbit/s)"
        }
    }

    /// The phone is on a USB 2.0 link: a USB 3 cable and port could be faster.
    /// USB tethering is on (the phone shares its internet over the cable).
    /// Samsung phones then present file transfer as a camera, which macOS's
    /// camera helper (ptpcamerad) claims and won't give up.
    public var isTethering: Bool {
        interfaces.contains { i in
            i.interfaceClass == 2 || i.interfaceClass == 10 || i.interfaceClass == 0xE0
                || ["NCM", "ACM", "RNDIS"].contains { i.name.localizedCaseInsensitiveContains($0) }
        }
    }

    public var isSlowLink: Bool { (linkSpeed ?? .max) <= 480_000_000 }
}

/// A program holding the phone's USB connection.
public struct USBBlocker: Sendable, Equatable {
    public var pid: Int32
    /// The process name macOS records, e.g. "ptpcamerad".
    public var process: String
    /// What to call it in the app, e.g. "Image Capture".
    public var displayName: String
}

/// Why the phone can or can't be opened, worked out from what macOS reports.
public enum PhoneDiagnosis: Sendable, Equatable {
    case noPhone
    /// An Android phone is plugged in and free to use.
    case ready(phoneName: String)
    /// Another program has claimed the phone.
    case blocked(phoneName: String, by: USBBlocker)
    /// Plugged in but not offering file transfer (USB set to charging only).
    case chargingOnly(phoneName: String)
    case severalPhones(count: Int)

    /// USB vendor ids of Android phone makers.
    static let androidVendors: Set<Int> = [
        0x04E8, // Samsung
        0x18D1, // Google
        0x2717, // Xiaomi
        0x2A70, // OnePlus
        0x22B8, // Motorola
        0x1004, // LG
        0x0FCE, // Sony
        0x12D1, // Huawei
        0x339B, // Honor
        0x22D9, // OPPO, realme
        0x2D95, // vivo
        0x2B0E, // Nothing
        0x0BB4, // HTC
        0x0B05, // ASUS
        0x19D2, // ZTE
        0x17EF, // Lenovo
        0x2E04, // HMD / Nokia
        0x2AE5, // Fairphone
        0x1EBF, // Coolpad
        0x29A9, // Tecno, Infinix, itel (Transsion)
    ]

    /// Friendly names for programs known to grab phones.
    static let knownBlockers: [String: String] = [
        "ptpcamerad": "Image Capture",
        "icdd": "Image Capture",
        "Image Capture": "Image Capture",
        "Photos": "Photos",
        "Preview": "Preview",
        "Android File Transfer": "Android File Transfer",
        "Android File Transfer Agent": "Android File Transfer",
        "Google Drive": "Google Drive",
        "Dropbox": "Dropbox",
        "Adobe Lightroom": "Adobe Lightroom",
        "Adobe Lightroom Classic": "Adobe Lightroom Classic",
        "Smart Switch": "Samsung Smart Switch",
        "SmartSwitchAgent": "Samsung Smart Switch",
        "OpenMTP": "OpenMTP",
        "MacDroid": "MacDroid",
        "adb": "adb (Android Debug Bridge)",
    ]

    /// Reads an owner string such as "pid 354, Google Drive".
    static func blocker(from owner: String?, ownPID: Int32) -> USBBlocker? {
        guard let owner, owner.hasPrefix("pid ") else { return nil } // kernel drivers have no pid
        let parts = owner.dropFirst(4).split(separator: ",", maxSplits: 1)
        guard let pid = Int32(parts.first?.trimmingCharacters(in: .whitespaces) ?? ""), pid != ownPID else { return nil }
        let process = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "another app"
        return USBBlocker(pid: pid, process: process, displayName: knownBlockers[process] ?? process)
    }

    static func isPhone(_ device: USBDeviceSnapshot) -> Bool {
        androidVendors.contains(device.vendorID)
            || device.interfaces.contains { $0.isFileTransfer && $0.interfaceClass == 0xFF }
    }

    public static func diagnose(_ devices: [USBDeviceSnapshot], ownPID: Int32 = getpid()) -> PhoneDiagnosis {
        // Non-phone devices from phone makers (keyboards, hubs) offer no MTP and no ADB:
        // only count those as phones if they look like one.
        let phones = devices.filter { device in
            isPhone(device) && (device.interfaces.contains { $0.isFileTransfer || $0.isADB } || device.interfaces.isEmpty
                                || androidVendors.contains(device.vendorID))
        }
        guard !phones.isEmpty else { return .noPhone }
        let usable = phones.filter { $0.interfaces.contains(where: \.isFileTransfer) }
        if usable.count > 1 { return .severalPhones(count: usable.count) }
        guard let phone = usable.first else { return .chargingOnly(phoneName: phones[0].name) }
        let mtpOwners = phone.interfaces.filter(\.isFileTransfer).map(\.owner)
        for owner in [phone.owner] + mtpOwners {
            if let blocker = blocker(from: owner, ownPID: ownPID) {
                return .blocked(phoneName: phone.name, by: blocker)
            }
        }
        return .ready(phoneName: phone.name)
    }

    /// What macOS reports right now.
    public static func current() -> PhoneDiagnosis { diagnose(USBInspector.snapshot()) }

    /// The connected phone as macOS sees it (for its USB speed), if there's exactly one.
    public static func connectedPhone(in devices: [USBDeviceSnapshot] = USBInspector.snapshot()) -> USBDeviceSnapshot? {
        let phones = devices.filter { isPhone($0) && $0.interfaces.contains(where: \.isFileTransfer) }
        return phones.count == 1 ? phones[0] : nil
    }
}

/// Reads USB devices, their interfaces and owners from the I/O Registry.
public enum USBInspector {
    public static func snapshot() -> [USBDeviceSnapshot] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [USBDeviceSnapshot] = []
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            var interfaces: [USBDeviceSnapshot.Interface] = []
            var children: io_iterator_t = 0
            if IORegistryEntryCreateIterator(device, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &children) == KERN_SUCCESS {
                while case let child = IOIteratorNext(children), child != 0 {
                    defer { IOObjectRelease(child) }
                    guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0 else { continue }
                    interfaces.append(.init(
                        interfaceClass: int(child, "bInterfaceClass"),
                        subclass: int(child, "bInterfaceSubClass"),
                        protocol: int(child, "bInterfaceProtocol"),
                        name: string(child, "kUSBString") ?? string(child, "USB Interface Name") ?? "",
                        owner: string(child, "UsbExclusiveOwner")))
                }
                IOObjectRelease(children)
            }
            result.append(USBDeviceSnapshot(
                name: string(device, "USB Product Name") ?? string(device, "kUSBProductString") ?? "Phone",
                vendorID: int(device, "idVendor"),
                productID: int(device, "idProduct"),
                serial: string(device, "USB Serial Number") ?? string(device, "kUSBSerialNumberString") ?? "",
                owner: string(device, "UsbExclusiveOwner"),
                interfaces: interfaces,
                linkSpeed: (property(device, "UsbLinkSpeed") as? NSNumber)?.int64Value))
        }
        return result
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    private static func int(_ entry: io_registry_entry_t, _ key: String) -> Int {
        (property(entry, key) as? NSNumber)?.intValue ?? -1
    }
    private static func string(_ entry: io_registry_entry_t, _ key: String) -> String? {
        property(entry, key) as? String
    }
}
