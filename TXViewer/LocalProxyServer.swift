import Foundation
import Network

/// 本地回环 HTTP 代理（127.0.0.1）。
/// 目的：
///  1. 把页面请求转发到 https://txxkl7s60j.com；
///  2. 对 main.dart.js 做一处改写，把请求体里的 token 固定成糖心 token；
///  3. 让 flutter_service_worker.js 返回 404，避免 Service Worker 缓存未改写的 main.dart.js。
final class LocalProxyServer {
    static let targetHost = "txxkl7s60j.com"
    /// 原版 main.dart.js 的请求体 token 拼接表达式
    static let tokenAnchor = "b=b!=null?b.e+\"_\"+b.a:\"\""

    private let queue = DispatchQueue(label: "com.txviewer.localproxy")
    private let session: URLSession
    private var listener: NWListener?
    private var token: String = ""
    private(set) var port: UInt16 = 0
    private var readyCallback: ((UInt16) -> Void)?
    private var failCallback: ((String) -> Void)?

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        session = URLSession(configuration: config)
    }

    func setToken(_ newToken: String) {
        queue.async { self.token = newToken }
    }

    func start(ready: @escaping (UInt16) -> Void, failure: @escaping (String) -> Void) {
        queue.async {
            self.readyCallback = ready
            self.failCallback = failure
            if self.listener != nil, self.port != 0 {
                ready(self.port)
                return
            }
            self.attempt(ports: Array(UInt16(18080)...UInt16(18095)))
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.port = 0
        }
    }

    // MARK: - 监听

    private func attempt(ports: [UInt16]) {
        guard let port = ports.first else {
            failCallback?("无法监听本地端口")
            return
        }
        let rest = Array(ports.dropFirst())
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
            let l = try NWListener(using: params)
            listener = l
            l.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            l.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    self.port = port
                    self.readyCallback?(port)
                case .failed, .cancelled:
                    if self.port == 0 {
                        l.cancel()
                        if self.listener === l { self.listener = nil }
                        self.attempt(ports: rest)
                    }
                default:
                    break
                }
            }
            l.start(queue: queue)
        } catch {
            listener = nil
            attempt(ports: rest)
        }
    }

    // MARK: - 连接处理

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                conn.cancel()
                return
            }
            var buf = buffer
            if let d = data, !d.isEmpty { buf.append(d) }
            let sep = Data("\r\n\r\n".utf8)
            if let range = buf.range(of: sep) {
                let headData = buf.subdata(in: buf.startIndex..<range.lowerBound)
                let head = String(decoding: headData, as: UTF8.self)
                let lines = head.components(separatedBy: "\r\n")
                guard let reqLine = lines.first else {
                    conn.cancel()
                    return
                }
                let parts = reqLine.split(separator: " ", maxSplits: 2).map(String.init)
                guard parts.count >= 2 else {
                    conn.cancel()
                    return
                }
                let method = parts[0]
                let rawPath = parts[1]

                var headerList: [(String, String)] = []
                for line in lines.dropFirst() {
                    if let idx = line.firstIndex(of: ":") {
                        let name = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                        let value = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                        headerList.append((name, value))
                    }
                }
                let contentLength = Int(headerList.first(where: { $0.0 == "content-length" })?.1 ?? "0") ?? 0
                let bodyStart = range.upperBound
                if buf.count - bodyStart < contentLength {
                    self.receive(conn, buffer: buf)
                    return
                }
                let body = buf.subdata(in: bodyStart..<(bodyStart + contentLength))
                self.forward(conn: conn, method: method, path: rawPath, headers: headerList, body: body)
                return
            }
            if isComplete || error != nil {
                conn.cancel()
                return
            }
            self.receive(conn, buffer: buf)
        }
    }

    // MARK: - 转发

    private func forward(conn: NWConnection, method: String, path: String, headers: [(String, String)], body: Data, attempt: Int = 0) {
        let pathOnly = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path

        // 禁用 Service Worker，防止其缓存未改写的 main.dart.js
        if pathOnly == "/flutter_service_worker.js" {
            respond(conn, status: 404, reason: "Not Found", headers: [("Content-Type", "text/javascript")], body: Data("/* disabled */".utf8), headOnly: method == "HEAD")
            return
        }

        let tokenNow = token
        let target = "https://" + Self.targetHost + (path.hasPrefix("/") ? path : "/" + path)
        guard let url = URL(string: target) else {
            respond(conn, status: 502, reason: "Bad Gateway", headers: [("Content-Type", "text/plain")], body: Data("bad url".utf8), headOnly: false)
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let skip: Set<String> = [
            "host", "connection", "content-length", "accept-encoding", "proxy-connection",
            "if-none-match", "if-modified-since", "keep-alive", "transfer-encoding"
        ]
        for (name, value) in headers {
            if skip.contains(name) { continue }
            if name == "origin" {
                req.setValue("https://" + Self.targetHost, forHTTPHeaderField: "Origin")
                continue
            }
            if name == "referer" {
                req.setValue("https://" + Self.targetHost + "/", forHTTPHeaderField: "Referer")
                continue
            }
            req.setValue(value, forHTTPHeaderField: name)
        }
        if method != "GET" && method != "HEAD" {
            req.httpBody = body
        }

        let task = session.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                // 网络错误：仅对幂等的 GET/HEAD 重试
                if attempt < 2 && (method == "GET" || method == "HEAD") {
                    self.queue.asyncAfter(deadline: .now() + 0.4) {
                        self.forward(conn: conn, method: method, path: path, headers: headers, body: body, attempt: attempt + 1)
                    }
                    return
                }
                self.respond(conn, status: 502, reason: "Bad Gateway", headers: [("Content-Type", "text/plain")], body: Data("proxy error: \(error.localizedDescription)".utf8), headOnly: method == "HEAD")
                return
            }
            guard let http = response as? HTTPURLResponse else {
                self.respond(conn, status: 502, reason: "Bad Gateway", headers: [("Content-Type", "text/plain")], body: Data("bad response".utf8), headOnly: method == "HEAD")
                return
            }
            // 站点节点偶尔返回 502/503，换一个节点重试
            if (http.statusCode == 502 || http.statusCode == 503) && attempt < 3 {
                self.queue.asyncAfter(deadline: .now() + 0.45) {
                    self.forward(conn: conn, method: method, path: path, headers: headers, body: body, attempt: attempt + 1)
                }
                return
            }
            var outData = data ?? Data()
            var contentType = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
            var respHeaders: [(String, String)] = []
            if pathOnly == "/main.dart.js" {
                if let text = String(data: outData, encoding: .utf8) {
                    outData = Data(Self.patch(text: text, token: tokenNow).utf8)
                    contentType = "text/javascript; charset=utf-8"
                }
                respHeaders.append(("Cache-Control", "no-store, no-cache, must-revalidate"))
                respHeaders.append(("Pragma", "no-cache"))
            }
            if let cr = http.value(forHTTPHeaderField: "Content-Range") {
                respHeaders.append(("Content-Range", cr))
            }
            if let ar = http.value(forHTTPHeaderField: "Accept-Ranges") {
                respHeaders.append(("Accept-Ranges", ar))
            }
            respHeaders.append(("Content-Type", contentType))
            self.respond(conn, status: http.statusCode, reason: Self.reason(for: http.statusCode), headers: respHeaders, body: outData, headOnly: method == "HEAD")
        }
        task.resume()
    }

    private func respond(_ conn: NWConnection, status: Int, reason: String, headers: [(String, String)], body: Data, headOnly: Bool) {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        for (k, v) in headers {
            head += "\(k): \(v)\r\n"
        }
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        var payload = Data(head.utf8)
        if !headOnly { payload.append(body) }
        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    static func reason(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 304: return "Not Modified"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "OK"
        }
    }

    // MARK: - 注入

    /// 将 main.dart.js 里请求体的 token 拼接替换为固定 token
    static func patch(text: String, token: String) -> String {
        guard text.contains(tokenAnchor) else { return text }
        let safe = token.filter { ch in
            ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "."
        }
        let replacement = "b=\"\(safe)\""
        return text.replacingOccurrences(of: tokenAnchor, with: replacement)
    }
}