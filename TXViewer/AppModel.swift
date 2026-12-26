import SwiftUI
import Combine

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready(URL)
        case failed(String)
    }

    /// 糖心账号 token（由 box splash 取到，打开 App 立即注入）
    static let bakedToken = "U_c39087751e799e67077ebd11f17040af_87185097"

    @Published var phase: Phase = .loading
    @Published var token: String = AppModel.bakedToken
    @Published var reloadTrigger: Int = 0

    let proxy = LocalProxyServer()
    private var started = false
    private var refreshing = false
    private var lastInvalidHandled = Date.distantPast

    func startIfNeeded() {
        guard !started else { return }
        started = true
        startProxy()
    }

    func retry() {
        if case .ready = phase {
            reloadTrigger += 1
        } else {
            startProxy()
        }
    }

    /// 回到前台时顺手从 splash 拉一次最新 token
    func handleForeground() {
        guard case .ready = phase else { return }
        refreshTokenInBackground()
    }

    /// 页面提示 token 失效（接口返回 2002 未登录）：自动从 splash 重取 token 并刷新页面
    func handleTokenInvalid() {
        let now = Date()
        if now.timeIntervalSince(lastInvalidHandled) < 20 { return }
        lastInvalidHandled = now
        Task {
            if let fresh = try? await TokenService.fetchToken(), !fresh.isEmpty, fresh != token {
                token = fresh
                reloadTrigger += 1
            }
        }
    }

    private func startProxy() {
        phase = .loading
        if proxy.port != 0, let url = URL(string: "http://127.0.0.1:\(proxy.port)/") {
            phase = .ready(url)
            refreshTokenInBackground()
            return
        }
        proxy.start(ready: { [weak self] port in
            Task { @MainActor in
                guard let self = self else { return }
                if let url = URL(string: "http://127.0.0.1:\(port)/") {
                    self.phase = .ready(url)
                    self.refreshTokenInBackground()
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

    private func refreshTokenInBackground() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            if let fresh = try? await TokenService.fetchToken(), !fresh.isEmpty, fresh != token {
                token = fresh
                reloadTrigger += 1
            }
            refreshing = false
        }
    }
}
