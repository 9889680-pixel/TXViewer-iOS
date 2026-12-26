import Foundation
import Network

/// 本地回环 HTTP 服务（127.0.0.1）：
///  1. `GET /` 返回内置的糖心播放页 player.html（token 由 App 通过 WKUserScript 注入）；
///  2. `GET/POST /proxy?url=...` 把播放页发出的跨域请求转发到真实地址：
///     - 统一带 Dart UA（糖心 App 接口只认 Dart UA）；
///     - 糖心 API 线路（7 条站点域名）遇到 502/503/网络错误时自动轮换下一条线路重试；
///     - 响应补上 Access-Control-Allow-Origin: *，页面可直接读取。
final class LocalProxyServer {
    /// 用户 App 里的“站点域名”线路（糖心 App 接口）
    static let apiHosts: [String] = [
        "api.0yhxyky2v099lb9.com",
        "w5r.ogrj4sml9o.com",
        "voi.w9xntvyv4y.com",
        "vtd.mjjvv8hckz.com",
        "2uo.37qq1vajex.com",
        "jnd.hkcch70le4.com",
        "k0f.55txli9922.com"
    ]
    static let dartUA = "Dart/3.12 (dart:io)"

    private let queue = DispatchQueue(label: "com.txviewer.localproxy")
    private let session: URLSession
    private let htmlData: Data
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private var readyCallback: ((UInt16) -> Void)?
    private var failCallback: ((String) -> Void)?

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        session = URLSession(configuration: config)
        if let u = Bundle.main.url(forResource: "player", withExtension: "html"),
           let d = try? Data(contentsOf: u) {
            htmlData = d
        } else {
            htmlData = Data("<html><meta charset='utf-8'><body style='background:#0d0d10;color:#fff'>player.html missing</body></html>".utf8)
        }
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
                let method = parts[0].uppercased()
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
                self.handle(conn: conn, method: method, path: rawPath, headers: headerList, body: body)
                return
            }
            if isComplete || error != nil {
                conn.cancel()
                return
            }
            self.receive(conn, buffer: buf)
        }
    }

    // MARK: - 路由

    private func handle(conn: NWConnection, method: String, path: String, headers: [(String, String)], body: Data) {
        let pathOnly = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path

        if pathOnly == "/" || pathOnly == "/index.html" {
            respond(conn, status: 200, reason: "OK",
                    headers: [("Content-Type", "text/html; charset=utf-8"), ("Cache-Control", "no-store")],
                    body: htmlData, headOnly: method == "HEAD")
            return
        }
        if pathOnly == "/favicon.ico" {
            respond(conn, status: 204, reason: "No Content", headers: [], body: Data(), headOnly: method == "HEAD")
            return
        }
        if pathOnly == "/proxy" {
            guard let target = Self.queryValue(path, "url"), !target.isEmpty else {
                respond(conn, status: 400, reason: "Bad Request", headers: [("Content-Type", "text/plain")], body: Data("missing url".utf8), headOnly: false)
                return
            }
            forward(conn: conn, method: method, target: target, headers: headers, body: body, attempt: 0)
            return
        }
        respond(conn, status: 404, reason: "Not Found", headers: [("Content-Type", "text/plain")], body: Data("not found".utf8), headOnly: method == "HEAD")
    }

    static func queryValue(_ path: String, _ name: String) -> String? {
        guard let qIndex = path.firstIndex(of: "?") else { return nil }
        let q = path[path.index(after: qIndex)...]
        for pair in q.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if kv.count == 2, String(kv[0]) == name {
                return String(kv[1]).removingPercentEncoding
            }
        }
        return nil
    }

    // MARK: - 转发

    private func forward(conn: NWConnection, method: String, target: String, headers: [(String, String)], body: Data, attempt: Int) {
        guard var comps = URLComponents(string: target),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let originalHost = comps.host, !originalHost.isEmpty else {
            respond(conn, status: 400, reason: "Bad Request", headers: [("Content-Type", "text/plain")], body: Data("bad url".utf8), headOnly: false)
            return
        }
        let apiIndex = Self.apiHosts.firstIndex(of: originalHost)
        if attempt > 0 {
            if let idx = apiIndex {
                comps.host = Self.apiHosts[(idx + attempt) % Self.apiHosts.count]
            } else if attempt > 1 {
                respond(conn, status: 502, reason: "Bad Gateway", headers: [("Content-Type", "text/plain")], body: Data("upstream failed".utf8), headOnly: method == "HEAD")
                return
            }
        }
        guard let url = comps.url else {
            respond(conn, status: 400, reason: "Bad Request", headers: [("Content-Type", "text/plain")], body: Data("bad url".utf8), headOnly: false)
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let skip: Set<String> = [
            "host", "connection", "content-length", "accept-encoding", "proxy-connection",
            "if-none-match", "if-modified-since", "keep-alive", "transfer-encoding",
            "origin", "referer", "cookie", "user-agent", "accept", "accept-language"
        ]
        for (name, value) in headers where !skip.contains(name) && !name.hasPrefix("sec-") {
            req.setValue(value, forHTTPHeaderField: name)
        }
        req.setValue(Self.dartUA, forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        if method != "GET" && method != "HEAD" {
            req.httpBody = body
        }

        let task = session.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            let retry: () -> Void = {
                self.queue.asyncAfter(deadline: .now() + 0.35) {
                    self.forward(conn: conn, method: method, target: target, headers: headers, body: body, attempt: attempt + 1)
                }
            }
            let isApi = apiIndex != nil
            if let error = error {
                let maxAttempt = isApi ? Self.apiHosts.count - 1 : 1
                if attempt < maxAttempt {
                    retry()
                    return
                }
                self.respond(conn, status: 502, reason: "Bad Gateway", headers: [("Content-Type", "text/plain")], body: Data("proxy error: \(error.localizedDescription)".utf8), headOnly: method == "HEAD")
                return
            }
            guard let http = response as? HTTPURLResponse else {
                self.respond(conn, status: 502, reason: "Bad Gateway", headers: [("Content-Type", "text/plain")], body: Data("bad response".utf8), headOnly: method == "HEAD")
                return
            }
            // 站点线路偶尔 502/503/404（不同线路负载不同）：换下一条线路重试
            let retryable = http.statusCode == 502 || http.statusCode == 503 || (isApi && http.statusCode == 404)
            if retryable {
                let maxAttempt = isApi ? Self.apiHosts.count - 1 : 2
                if attempt < maxAttempt {
                    retry()
                    return
                }
            }
            let outData = data ?? Data()
            var respHeaders: [(String, String)] = []
            respHeaders.append(("Content-Type", http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"))
            if let cr = http.value(forHTTPHeaderField: "Content-Range") {
                respHeaders.append(("Content-Range", cr))
            }
            if let ar = http.value(forHTTPHeaderField: "Accept-Ranges") {
                respHeaders.append(("Accept-Ranges", ar))
            }
            respHeaders.append(("Access-Control-Allow-Origin", "*"))
            respHeaders.append(("Access-Control-Allow-Headers", "*"))
            respHeaders.append(("Access-Control-Allow-Methods", "GET, POST, HEAD, OPTIONS"))
            respHeaders.append(("Cache-Control", "no-store"))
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
}
