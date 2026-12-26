# TXViewer-iOS

糖心Vlog iOS 客户端 2.0：内置糖心 App 接口的播放页（WebView 套壳），打开即自动注入 token。

## 2.0 与旧版区别

旧版（1.x）加载的是糖心网页版 `txxkl7s60j.com`，但该网页版只认它自己的账号登录（用户名密码/扫码），
不认 box splash 取到的 `token_txvlog`（实测带 token 调 `/txapi/user/info` 返回 `2002 您还没有登录`）。

2.0 改用糖心 App 的接口（也就是设置里的 7 条“站点域名”，Android 协议、只认 Dart UA）：

| 项 | 值 |
|---|---|
| 线路（站点域名） | api.0yhxyky2v099lb9.com、w5r.ogrj4sml9o.com、voi.w9xntvyv4y.com、vtd.mjjvv8hckz.com、2uo.37qq1vajex.com、jnd.hkcch70le4.com、k0f.55txli9922.com（502/503/404 自动轮换） |
| 加密 | key = HMAC-SHA256("45f6af497734161d", hex(requestId 去横线))；IV(16) + AES-256-CBC-PKCS7(gzip(JSON)) |
| 签名 | md5("2DCiXDoNmuQrJjxktdLPy5cXcVhoC5pw|sessionId|requestId|time|host/txapi/…") + "_" + time |
| 接口 | movie/navBlock、movie/detail、search/movie、search/post、comment/list、user/home、system/info |
| 请求头 | devicetype android、version 4.79.0、User-Agent Dart/3.12 (dart:io) |

## 工作方式

1. **内置 token**：`AppModel.bakedToken = U_c39087751e799e67077ebd11f17040af_87185097`，启动即用，不等待网络。
2. **自动续期**：启动 / 回到前台时后台从 box splash 拉最新 token（`TokenService`，与 Scriptable 脚本同一套算法）；
   页面接口返回 `2002 您还没有登录` 时页面经 `webkit.messageHandlers.txToken` 通知 App，App 重取 token 并自动刷新页面。
3. **本地回环服务**：`LocalProxyServer`（127.0.0.1:18080…18095）
   - `GET /` → 内置播放页 `player.html`；
   - `GET/POST /proxy?url=…` → 转发到真实地址（统一 Dart UA、去 Origin/Referer、线路轮换、补 `Access-Control-Allow-Origin: *`）。
4. **WebView**：启动时注入 WKUserScript：把 token 写入 `localStorage.tx_token` 与 `window.__INJECTED_TOKEN__`，
   并把页面里所有 `fetch` / `XMLHttpRequest` 的跨域地址改写成 `/proxy?url=…`。
5. 播放页 `player.html` 来自此前验证可用的 TangxinPlayer 页面（仅去掉 bat 提示、改为读取注入 token、hls 禁用 worker）。

## 构建

- `project.yml`：XcodeGen 工程（iOS 16+，`player.html` 作为 Bundle 资源，`NSAllowsArbitraryLoads = true`）
- `codemagic.yaml`：`ios-unsigned` 工作流 → `TXViewer-2.0.0-unsigned.ipa`（未签名，自签安装）

## 目录

```
TXViewer/
  TXViewerApp.swift       SwiftUI 入口
  AppModel.swift          状态机：内置 token → 起本地服务 → 加载；失效自动重取
  ContentView.swift       加载 / 失败 / 播放页
  WebView.swift           WKWebView + 注入脚本 + token 失效桥
  TokenService.swift      splash 取 token（MD5 / AES-128-CBC / gzip）
  LocalProxyServer.swift  127.0.0.1：player.html + /proxy 转发（线路轮换、CORS、Dart UA）
  player.html             糖心播放页（UI 不变，走 /proxy）
  gunzip.c / Bridging.h   zlib 解压
