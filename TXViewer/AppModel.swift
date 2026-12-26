import SwiftUI
import Combine

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready(URL)
        case failed(String)
    }

    @Published var phase: Phase = .loading
    @Published var statusText: String = "正在获取凭证…"
    @Published var reloadTrigger: Int = 0

    let proxy = LocalProxyServer()
    private var token: String = ""
    private var tokenFetchedAt: Date?
    private var started = false
    private var proxyStarted = false

    func startIfNeeded() {
        guard !started else { return }
        started = true
        fetchAndStart()
    }

    func retry() {
        started = true
        fetchAndStart()
    }

    func enterGuestMode() {
        token = ""
        tokenFetchedAt = nil
        proxy.setToken("")
        startProxy()
    }

    /// 回到前台时按需刷新 token（10 分钟内不重复请求）
    func handleForeground() {
        guard case .ready = phase, !token.isEmpty else { return }
        let age = Date().timeIntervalSince(tokenFetchedAt ?? .distantPast)
        if age < 600 { return }
        Task {
            if let fresh = try? await TokenService.fetchToken(), !fresh.isEmpty {
                tokenFetchedAt = Date()
                if fresh != token {
                    token = fresh
                    proxy.setToken(fresh)
                    reloadTrigger += 1
                }
            }
        }
    }

    private func fetchAndStart() {
        phase = .loading
        statusText = "正在获取凭证…"
        Task {
            do {
                let fetched = try await TokenService.fetchToken()
                token = fetched
                tokenFetchedAt = Date()
                proxy.setToken(fetched)
                startProxy()
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func startProxy() {
        statusText = "正在启动本地服务…"
        phase = .loading
        if proxyStarted {
            // proxy 已启动过，直接复用
            let port = proxy.port
            if port != 0, let url = URL(string: "http://127.0.0.1:\(port)/#/home") {
                phase = .ready(url)
                reloadTrigger += 1
                return
            }
        }
        proxyStarted = true
        proxy.start(ready: { [weak self] port in
            Task { @MainActor in
                guard let self = self else { return }
                if let url = URL(string: "http://127.0.0.1:\(port)/#/home") {
                    self.phase = .ready(url)
                } else {
                    self.phase = .failed("本地地址无效")
                }
            }
        }, failure: { [weak self] message in
            Task { @MainActor in
                self?.phase = .failed(message)
            }
        })
    }
}