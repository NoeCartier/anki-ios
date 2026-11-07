// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Swift wrapper around the C ABI in rslib-bridge. Equivalent to AnkiDroid's
// net.ankiweb.rsdroid.Backend: owns the native handle and funnels every RPC
// through `runMethodRaw`. The typed API lives in
// Generated/AnkiBackend+Generated.swift.

import AnkiBridgeC
import Foundation
import SwiftProtobuf

/// An error reported by the Rust backend.
public struct BackendError: Error, LocalizedError, CustomStringConvertible, Sendable {
    public let kind: Anki_Backend_BackendError.Kind
    public let message: String
    public let context: String

    init(_ proto: Anki_Backend_BackendError) {
        kind = proto.kind
        message = proto.message
        context = proto.context
    }

    init(kind: Anki_Backend_BackendError.Kind, message: String) {
        self.kind = kind
        self.message = message
        context = ""
    }

    public var errorDescription: String? { message }
    public var description: String { "\(kind): \(message)" }

    /// The user cancelled a long-running operation (sync, import...).
    public var isInterrupted: Bool { kind == .interrupted }
    /// AnkiWeb rejected the stored credentials; the user must log in again.
    public var isSyncAuthError: Bool { kind == .syncAuthError }
}

public final class AnkiBackend: @unchecked Sendable {
    // The native backend is internally synchronised (rslib guards the
    // collection with a mutex), so calls may come from any thread.
    private let handle: OpaquePointer

    /// - Parameter preferredLanguages: BCP-47 language codes for translated
    ///   strings returned by the backend (e.g. "en", "ja", "pt-BR").
    public init(preferredLanguages: [String] = AnkiBackend.systemLanguages()) throws {
        var initMsg = Anki_Backend_BackendInit()
        initMsg.preferredLangs = preferredLanguages
        initMsg.server = false
        let input = try initMsg.serializedData()

        var backendOut: OpaquePointer?
        var out: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        let code = input.withUnsafeBytes { buf in
            anki_open_backend(
                buf.bindMemory(to: UInt8.self).baseAddress, buf.count,
                &backendOut, &out, &outLen
            )
        }
        let payload = Self.takeBuffer(out, outLen)
        guard code == ANKI_OK, let backendOut else {
            throw Self.decodeError(payload)
        }
        handle = backendOut
    }

    deinit {
        anki_close_backend(handle)
    }

    /// Run backend RPC number `method` of service number `service`.
    public func runMethodRaw(service: UInt32, method: UInt32, input: Data) throws -> Data {
        var out: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        let code = input.withUnsafeBytes { buf in
            anki_run_method(
                handle, service, method,
                buf.bindMemory(to: UInt8.self).baseAddress, buf.count,
                &out, &outLen
            )
        }
        let payload = Self.takeBuffer(out, outLen)
        if code == ANKI_OK {
            return payload
        }
        throw Self.decodeError(payload)
    }

    private static func takeBuffer(_ ptr: UnsafeMutablePointer<UInt8>?, _ len: Int) -> Data {
        guard let ptr, len > 0 else { return Data() }
        let data = Data(bytes: ptr, count: len)
        anki_free_buffer(ptr, len)
        return data
    }

    private static func decodeError(_ payload: Data) -> BackendError {
        if let proto = try? Anki_Backend_BackendError(serializedBytes: payload) {
            return BackendError(proto)
        }
        return BackendError(kind: .invalidInput, message: "undecodable backend error")
    }

    public static func systemLanguages() -> [String] {
        let langs = Locale.preferredLanguages
        return langs.isEmpty ? ["en"] : langs
    }
}
