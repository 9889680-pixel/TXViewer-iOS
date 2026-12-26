import SwiftUI
import UIKit
import WebKit

struct WebView: UIViewRepresentable {
    let url: URL
    let token: String
    let reloadTrigger: Int
    let onTokenInvalid: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let origin = "\(url.scheme ?? "http")://\(url.host ?? "127.0.0.1"):\(url.port ?? 0)"
        let script = WKUserScript(source: Self.shimJS(origin: origin, token: token),
                                  injectionTime: .atDocumentStart,
                                  forMainFrameOnly: false)
        configuration.userContentController.addUserScript(script)
        // 页面发现 token 失效（errorCode 2002 未登录）时通过该通道通知 App 重新取 token
        let messageProxy = ScriptMessageProxy(onToken: onTokenInvalid)
        context.coordinator.messageProxy = messageProxy
        configuration.userContentController.add(messageProxy, name: "txToken")

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.backgroundColor = UIColor(red: 0.05, green: 0.05, blue: 0.063, alpha: 1)
        webView.isOpaque = false
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }
        context.coordinator.lastTrigger = reloadTrigger
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastTrigger != reloadTrigger {
            context.coordinator.lastTrigger = reloadTrigger
            let t = Self.jsString(token)
            let js = "try{window.__INJECTED_TOKEN__=\(t);localStorage.setItem('tx_token',\(t));}catch(e){};location.reload();"
            uiView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    static func jsString(_ s: String) -> String {
        let safe = s.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }
        return "\"\(safe)\""
    }

    /// 注入到页面最前面：
    ///  - 把 token 写进 localStorage + window.__INJECTED_TOKEN__；
    ///  - 把页面里所有跨域 http(s) 请求改走本地代理 /proxy?url=...（统一 Dart UA + 线路轮换 + CORS）。
    static func shimJS(origin: String, token: String) -> String {
        let tok = jsString(token)
        return """
        (function(){
          var ORIGIN = "\(origin)";
          function wrap(u) {
            if (typeof u !== "string") return u;
            if (/^https?:\\/\\//i.test(u) && u.indexOf("127.0.0.1") < 0) {
              return ORIGIN + "/proxy?url=" + encodeURIComponent(u);
            }
            return u;
          }
          try {
            window.__INJECTED_TOKEN__ = \(tok);
            if (\(tok)) localStorage.setItem("tx_token", \(tok));
          } catch (e) {}
          try {
            var _fetch = window.fetch;
            window.fetch = function(input, init) {
              try {
                if (typeof input === "string") input = wrap(input);
                else if (input && input.url) input = new Request(wrap(input.url), input);
              } catch (e) {}
              return _fetch.call(this, input, init);
            };
            var _open = XMLHttpRequest.prototype.open;
            XMLHttpRequest.prototype.open = function() {
              try { arguments[1] = wrap(arguments[1]); } catch (e) {}
              return _open.apply(this, arguments);
            };
          } catch (e) {}
        })();
        """
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var lastTrigger = -1
        var messageProxy: ScriptMessageProxy?

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() {
                let allowed: Set<String> = ["http", "https", "about", "blob", "data", "file"]
                if allowed.contains(scheme) {
                    decisionHandler(.allow)
                    return
                }
                if UIApplication.shared.canOpenURL(url) {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}


/// WKScriptMessageHandler 桥：页面 JS 通过 window.webkit.messageHandlers.txToken 通知原生层
final class ScriptMessageProxy: NSObject, WKScriptMessageHandler {
    let onToken: @MainActor () -> Void

    init(onToken: @escaping @MainActor () -> Void) {
        self.onToken = onToken
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "txToken" else { return }
        let cb = onToken
        Task { @MainActor in cb() }
    }
}
