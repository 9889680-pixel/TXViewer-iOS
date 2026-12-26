import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel

    private let bg = Color(red: 0.07, green: 0.07, blue: 0.10)

    var body: some View {
        ZStack {
            bg.ignoresSafeArea()
            content
        }
        .onAppear {
            model.startIfNeeded()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            VStack(spacing: 18) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .scaleEffect(1.3)
                    .tint(.white)
                Text(model.statusText)
                    .font(.system(size: 15))
                    .foregroundColor(.white.opacity(0.75))
            }
        case .failed(let message):
            VStack(spacing: 20) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 44))
                    .foregroundColor(.white.opacity(0.85))
                Text("初始化失败")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white)
                Text(message)
                    .font(.system(size: 14))
                    .foregroundColor(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button(action: { model.retry() }) {
                    Text("重试")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 180, height: 46)
                        .background(Color(red: 0.92, green: 0.24, blue: 0.30))
                        .clipShape(Capsule())
                }
                Button(action: { model.enterGuestMode() }) {
                    Text("以游客模式进入")
                        .font(.system(size: 14))
                        .foregroundColor(.white.opacity(0.65))
                }
            }
        case .ready(let url):
            WebView(url: url, reloadTrigger: model.reloadTrigger)
                .ignoresSafeArea()
        }
    }
}