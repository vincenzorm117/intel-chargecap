import CSMC
import Foundation
import IOKit

/// Errors from talking to the SMC.
public enum SMCError: Error, CustomStringConvertible {
    case openFailed(kern_return_t)
    case keyNotFound(String)
    case notPrivileged(String)
    case ioKit(String, kern_return_t)
    case smc(String, UInt8)
    case sizeMismatch(String, expected: Int, got: Int)

    public var description: String {
        switch self {
        case .openFailed(let kr):
            return "could not open AppleSMC (IOKit error 0x\(String(UInt32(bitPattern: kr), radix: 16)))"
        case .keyNotFound(let key):
            return "SMC key \(key) does not exist on this Mac"
        case .notPrivileged(let key):
            return "writing SMC key \(key) needs root (run with sudo, or through chargecapd)"
        case .ioKit(let key, let kr):
            return "IOKit error 0x\(String(UInt32(bitPattern: kr), radix: 16)) on SMC key \(key)"
        case .smc(let key, let code):
            return "SMC error 0x\(String(code, radix: 16)) on key \(key)"
        case .sizeMismatch(let key, let expected, let got):
            return "SMC key \(key) holds \(expected) bytes, got \(got)"
        }
    }
}

/// A raw SMC value with its type, e.g. `ui8 `.
public struct SMCValue: Equatable {
    public let key: String
    public let type: String
    public let bytes: [UInt8]

    public var description: String {
        let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        // [Case] Unsigned integer types read naturally as a number
        if type.hasPrefix("ui"), bytes.count <= 8 {
            let n = bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            return "\(key) [\(type)] = \(n) (\(hex))"
        }
        // [Case] Anything else is shown as raw bytes
        return "\(key) [\(type)] = \(hex)"
    }
}

/// Converts between four-character codes and their big-endian UInt32 form.
public enum FourCC {
    public static func code(_ s: String) -> UInt32 {
        var padded = Array(s.utf8.prefix(4))
        while padded.count < 4 { padded.append(0x20) }
        return padded.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    public static func string(_ code: UInt32) -> String {
        let bytes = (0..<4).map { UInt8((code >> (24 - 8 * $0)) & 0xff) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// A connection to the SMC. Reading works for any user; writing needs root.
public final class SMC {
    private let conn: io_connect_t

    public init() throws {
        var c: io_connect_t = 0
        let kr = csmc_open(&c)
        guard kr == KERN_SUCCESS else { throw SMCError.openFailed(kr) }
        conn = c
    }

    deinit { csmc_close(conn) }

    public func read(_ key: String) throws -> SMCValue {
        var value = csmc_value()
        var result: UInt8 = 0
        let kr = csmc_read(conn, FourCC.code(key), &value, &result)
        try check(key, kr, result)
        let size = Int(min(value.dataSize, 32))
        let bytes = withUnsafeBytes(of: value.bytes) { Array($0.prefix(size)) }
        return SMCValue(key: key, type: FourCC.string(value.dataType), bytes: bytes)
    }

    public func write(_ key: String, _ bytes: [UInt8]) throws {
        // [Step] Check the key exists and the size matches, so a typo can't write junk
        var size: UInt32 = 0, type: UInt32 = 0, result: UInt8 = 0
        try check(key, csmc_key_info(conn, FourCC.code(key), &size, &type, &result), result)
        guard Int(size) == bytes.count else {
            throw SMCError.sizeMismatch(key, expected: Int(size), got: bytes.count)
        }

        // [Step] Write the bytes
        let kr = bytes.withUnsafeBufferPointer {
            csmc_write(conn, FourCC.code(key), $0.baseAddress, UInt32($0.count), &result)
        }
        try check(key, kr, result)
    }

    /// Every key the SMC knows, in its own order.
    public func allKeys() throws -> [String] {
        let count = try read("#KEY").bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        var keys: [String] = []
        keys.reserveCapacity(Int(count))
        for i in 0..<count {
            var key: UInt32 = 0, result: UInt8 = 0
            try check("#\(i)", csmc_key_at_index(conn, i, &key, &result), result)
            keys.append(FourCC.string(key))
        }
        return keys
    }

    public func exists(_ key: String) -> Bool {
        (try? read(key)) != nil
    }

    public func readUInt8(_ key: String) throws -> UInt8 {
        let v = try read(key)
        guard v.bytes.count == 1 else { throw SMCError.sizeMismatch(key, expected: 1, got: v.bytes.count) }
        return v.bytes[0]
    }

    public func writeUInt8(_ key: String, _ value: UInt8) throws {
        try write(key, [value])
    }

    private func check(_ key: String, _ kr: kern_return_t, _ result: UInt8) throws {
        // [Case] IOKit refused the call: non-root write, or some other IOKit failure
        if kr == kIOReturnNotPrivileged { throw SMCError.notPrivileged(key) }
        if kr != KERN_SUCCESS { throw SMCError.ioKit(key, kr) }
        // [Case] The SMC answered but doesn't know the key (0x84)
        if result == 0x84 { throw SMCError.keyNotFound(key) }
        // [Case] Any other SMC-side failure
        if result != 0 { throw SMCError.smc(key, result) }
    }
}
