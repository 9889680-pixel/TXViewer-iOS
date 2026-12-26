# TXViewer-iOS

糖心Vlog（https://txxkl7s60j.com/#/home）的 iOS 客户端（WKWebView 套壳 + 自动 token 注入）。

## 工作方式

1. **取 token**：`TokenService` 用与 Scriptable 脚本相同的逻辑请求 box splash 线路
   （`md5("/box/api/splash" + time + SALT)` 签名 → base64 → AES-128-CBC → gunzip），
   从 `data.token` 中取 `name` 含 `txvlog` 的 token（形如 `U_xxx_用户ID`）。
2. **本地回环代理**：`LocalProxyServer` 在 `127.0.0.1:18080…18095` 起一个极简 HTTP 代理，
   把页面请求原样转发到 `https://txxkl7s60j.com`。
   - 对 `/main.dart.js` 做一处改写，把请求体里的 token 拼接
     `b=b!=null?b.e+"_"+b.a:""` 替换成 `b="<token>"`，使网页内所有 `/txapi/*` 请求都带糖心 token；
   - `/flutter_service_worker.js` 返回 404，防止 Service Worker 缓存未改写的 `main.dart.js`；
   - 上游返回 502/503 时换节点自动重试（该站源站节点间歇性 503）。
3. **WebView**：WKWebView 加载 `http://127.0.0.1:<port>/#/home`，前台回到 App 且超过 10 分钟会重新取 token，变化时自动 reload。
4. token 获取失败时显示“重试 / 以游客模式进入”。

## 构建

仓库根目录有 `project.yml`（XcodeGen）与 `codemagic.yaml`：

- 本地：`xcodegen generate` 后 `xcodebuild -project TXViewer.xcodeproj -scheme TXViewer ...`
- 云端：Codemagic `ios-unsigned` 工作流，产物 `TXViewer-1.0.0-unsigned.ipa`（未签名，自签安装）

## 目录

```
TXViewer/
  TXViewerApp.swift       SwiftUI 入口
  AppModel.swift          状态机：取 token → 起代理 → 加载页面
  ContentView.swift       加载/失败/网页 三个状态
  WebView.swift           WKWebView 封装
  TokenService.swift      splash 取 token（MD5 / AES-128-CBC / gzip）
  LocalProxyServer.swift  127.0.0.1 代理 + main.dart.js token 注入
  gunzip.c / Bridging.h   zlib 解压
  Info.plist              XcodeGen 生成
```