import Foundation
import SwiftUI

// MARK: - 网络层：优先 URLSession（连接池 / 自动 keep-alive），失败自动降级到自研实现

enum HTTPClient {

    /// 一旦确认 URLSession 走不通（典型是 ATS 拦明文），永久改用旧实现
    private static var forceRawFallback = false

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 15
        c.waitsForConnectivity = false
        c.httpMaximumConnectionsPerHost = 4
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    static func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeout: TimeInterval = 6
    ) async throws -> (status: Int, data: Data) {
        try await send(method: "POST", url: url, headers: headers, body: body, timeout: timeout)
    }

    static func get(
        url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 8
    ) async throws -> (status: Int, data: Data) {
        try await send(method: "GET", url: url, headers: headers, body: nil, timeout: timeout)
    }

    // MARK: 内部

    private static func send(
        method: String,
        url: URL,
        headers: [String: String],
        body: Data?,
        timeout: TimeInterval
    ) async throws -> (status: Int, data: Data) {

        if !forceRawFallback {
            let started = Date()
            do {
                let result = try await urlSessionSend(method: method, url: url,
                                                      headers: headers, body: body, timeout: timeout)
                DiagnosticsCenter.shared.recordSuccess(ms: Date().timeIntervalSince(started) * 1000)
                return result
            } catch {
                let urlerr = error as? URLError
                let atsBlocked = urlerr?.code == .appTransportSecurityRequiresSecureConnection
                    || urlerr?.code == .unsupportedURL
                if atsBlocked {
                    forceRawFallback = true
                    DiagnosticsCenter.shared.recordFallback(reason: "ATS 拦截明文 HTTP")
                }
                // 无论哪种失败，都再用旧实现试一次，避免一次抖动就报错
            }
        }

        let started = Date()
        do {
            let result: (Int, Data)
            if method == "POST" {
                result = try await RawHTTP.post(url: url, headers: headers, body: body ?? Data(), timeout: timeout)
            } else {
                result = try await RawHTTP.get(url: url, headers: headers, timeout: timeout)
            }
            DiagnosticsCenter.shared.recordSuccess(ms: Date().timeIntervalSince(started) * 1000)
            return result
        } catch {
            DiagnosticsCenter.shared.recordFailure(HAError.describe(error))
            throw error
        }
    }

    private static func urlSessionSend(
        method: String,
        url: URL,
        headers: [String: String],
        body: Data?,
        timeout: TimeInterval
    ) async throws -> (status: Int, data: Data) {

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        if let body { request.httpBody = body }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HAError.badBody }
        return (http.statusCode, data)
    }

    /// 供诊断页显示与重置
    static var usingFallback: Bool { forceRawFallback }
    static func resetFallback() { forceRawFallback = false }
}

// MARK: - 诊断指标

final class DiagnosticsCenter: ObservableObject {
    static let shared = DiagnosticsCenter()

    @Published private(set) var requestCount = 0
    @Published private(set) var failureCount = 0
    @Published private(set) var lastLatencyMS: Double = 0
    @Published private(set) var lastError: String?
    @Published private(set) var lastErrorAt: Date?
    @Published private(set) var lastSuccessAt: Date?
    @Published private(set) var fallbackReason: String?

    private init() {}

    func recordSuccess(ms: Double) {
        DispatchQueue.main.async {
            self.requestCount += 1
            self.lastLatencyMS = ms
            self.lastSuccessAt = Date()
        }
    }

    func recordFailure(_ text: String) {
        DispatchQueue.main.async {
            self.requestCount += 1
            self.failureCount += 1
            self.lastError = text
            self.lastErrorAt = Date()
        }
    }

    func recordFallback(reason: String) {
        DispatchQueue.main.async {
            self.fallbackReason = reason
        }
    }

    func reset() {
        DispatchQueue.main.async {
            self.requestCount = 0
            self.failureCount = 0
            self.lastLatencyMS = 0
            self.lastError = nil
            self.lastErrorAt = nil
            self.lastSuccessAt = nil
            self.fallbackReason = nil
        }
    }
}
