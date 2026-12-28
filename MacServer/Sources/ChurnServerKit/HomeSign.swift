import dnssd
import Foundation

/// Tells the home network that Churn is here (Bonjour), so Churn on an iPhone
/// or Apple TV finds it without anyone typing an address. It says the address
/// and nothing else.
public final class HomeSign {
    /// Also in each app's Info.plist (NSBonjourServices), and in this app's.
    public static let service = "_churn._tcp"
    public static let addressKey = "url"

    private var registration: DNSServiceRef?

    public init() {}

    /// The first time, macOS asks the person whether Churn may do this.
    public func put(up address: URL, name: String, port: UInt16) {
        takeDown()
        let text = Self.record(address)
        text.withUnsafeBytes { bytes in
            _ = DNSServiceRegister(
                &registration, 0, 0, name, Self.service, nil, nil, port.bigEndian,
                UInt16(bytes.count), bytes.baseAddress, nil, nil)
        }
    }

    public func takeDown() {
        if let registration { DNSServiceRefDeallocate(registration) }
        registration = nil
    }

    deinit { takeDown() }

    /// One "key=value", with its length in front.
    static func record(_ address: URL) -> Data {
        let entry = Data("\(addressKey)=\(address.absoluteString)".utf8.prefix(255))
        return Data([UInt8(entry.count)]) + entry
    }
}
