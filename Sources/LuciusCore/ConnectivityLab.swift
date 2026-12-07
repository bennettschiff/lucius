import CoreWLAN
import Foundation
import os

public enum ConnectivityLab {
    public static let endpoint = URL(string: "https://www.apple.com/")!

    private final class ProbeDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        let transaction = OSAllocatedUnfairLock<URLSessionTaskTransactionMetrics?>(initialState: nil)

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            transaction.withLock { $0 = metrics.transactionMetrics.last }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public static func run() async throws -> [DiagnosticFinding] {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 7
        config.timeoutIntervalForResource = 9
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let delegate = ProbeDelegate()
        var request = URLRequest(url: endpoint)
        request.httpMethod = "HEAD"
        let clock = ContinuousClock()
        let start = clock.now
        var response: HTTPURLResponse?
        var error: URLError?
        do {
            let (_, result) = try await session.data(for: request, delegate: delegate)
            response = result as? HTTPURLResponse
        } catch let urlError as URLError {
            error = urlError
        }
        try Task.checkCancellation()
        let elapsed = start.duration(to: clock.now).components
        let elapsedMilliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        let metrics = delegate.transaction.withLock { $0 }
        let failed = failedStage(error?.code)
        let protocolName = metrics?.networkProtocolName ?? "Unknown"
        let viaProxy = metrics?.isProxyConnection == true
        let reused = metrics?.isReusedConnection == true
        let isQUIC = protocolName.hasPrefix("h3")
        var findings: [DiagnosticFinding] = [
            phase("DNS lookup", start: metrics?.domainLookupStartDate, end: metrics?.domainLookupEndDate,
                  failed: failed, detail: "Name resolution requested by this transaction. A cached, reused or proxied connection may skip this measurement."),
            phase(isQUIC ? "QUIC connection setup" : "TCP connection", start: metrics?.connectStartDate,
                  end: isQUIC ? metrics?.connectEndDate : (metrics?.secureConnectionStartDate ?? metrics?.connectEndDate),
                  failed: failed, detail: isQUIC ? "HTTP/3 uses QUIC and does not open a TCP connection." :
                      "Connection setup up to the start of TLS when macOS exposes both timestamps."),
            phase("TLS handshake", start: metrics?.secureConnectionStartDate, end: metrics?.secureConnectionEndDate,
                  failed: failed, detail: "Handshake to the HTTPS endpoint with normal macOS trust evaluation.")
        ]
        if let response {
            let wait = milliseconds(from: metrics?.requestEndDate, to: metrics?.responseStartDate)
            let timing = wait.map { " · " + format($0) + " ms to first byte" } ?? ""
            findings.append(.init(.network, "HTTPS response", response.statusCode >= 400 ? .attention : .observed,
                                  "HTTP \(response.statusCode)\(timing)",
                                  "Received headers from www.apple.com using \(protocolName). Redirects were not followed. An HTTP error is a server response, not proof of a local connection fault."))
        } else {
            findings.append(.init(.network, "HTTPS response", .attention, "No HTTP response",
                                  error?.localizedDescription ?? "The HTTPS transaction did not produce HTTP headers."))
        }
        findings.append(.init(.network, "Network probe timing", .information, "\(format(elapsedMilliseconds)) ms total",
                              "One HTTPS HEAD request to www.apple.com. Protocol: \(protocolName). \(viaProxy ? "macOS used a proxy. " : "")\(reused ? "macOS reused a connection. " : "")Unreported phases stay unavailable. This test does not measure bandwidth."))
        findings.append(wifi())
        return findings
    }

    static func failedStage(_ code: URLError.Code?) -> String? {
        switch code {
        case .cannotFindHost, .dnsLookupFailed: "DNS lookup"
        case .cannotConnectToHost: "TCP connection"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired: "TLS handshake"
        default: nil
        }
    }

    private static func phase(_ title: String, start: Date?, end: Date?, failed: String?, detail: String) -> DiagnosticFinding {
        if title == failed {
            return .init(.network, title, .attention, "Connection error reported", detail)
        }
        guard let value = milliseconds(from: start, to: end) else {
            return .init(.network, title, .unavailable, "Timing unavailable", detail)
        }
        return .init(.network, title, .observed, "\(format(value)) ms", detail)
    }

    private static func milliseconds(from start: Date?, to end: Date?) -> Double? {
        guard let start, let end, end >= start else { return nil }
        return end.timeIntervalSince(start) * 1_000
    }

    private static func format(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    public static func wifi() -> DiagnosticFinding {
        guard let interface = CWWiFiClient.shared().interface() else {
            return .init(.network, "Wi-Fi link", .unavailable, "No accessible Wi-Fi interface", "Link readings come from Core WLAN.")
        }
        let rssi = interface.rssiValue()
        let noise = interface.noiseMeasurement()
        let rate = interface.transmitRate()
        let channel = interface.wlanChannel()
        var values: [String] = []
        if rssi < 0 { values.append("Signal \(rssi) dBm") }
        if noise < 0 { values.append("Noise \(noise) dBm") }
        if rssi < 0 && noise < 0 { values.append("SNR \(rssi - noise) dB") }
        if rate > 0 && rate.isFinite { values.append("Transmit rate \(format(rate)) Mb/s") }
        if let channel { values.append("Channel \(channel.channelNumber)") }
        return .init(.network, "Wi-Fi link", values.isEmpty ? .unavailable : .information,
                     values.isEmpty ? "Link telemetry unavailable" : values.joined(separator: " · "),
                     "These values describe the current Wi-Fi link. Transmit rate is negotiated with the access point and can exceed measured transfer throughput.")
    }
}
