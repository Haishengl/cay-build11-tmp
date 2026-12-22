import SwiftUI
import UIKit
import Photos

@MainActor
final class CayPhotoViewerController {
    static let shared = CayPhotoViewerController()

    private var window: UIWindow?
    private var host: UIHostingController<AnyView>?
    private var observesActivation = false
    private var pendingURL: String?

    func show(url: String, sourceKey: String? = nil) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingURL = trimmed
        install()
        guard window != nil else { return }
        host?.rootView = AnyView(
            CayPhotoViewerOverlay(url: trimmed) { [weak self] in
                self?.dismiss()
            }
        )
    }

    private func dismiss() {
        pendingURL = nil
        host?.rootView = AnyView(EmptyView())
        window?.isHidden = true
        window = nil
        host = nil
    }

    private func install() {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            observeActivationIfNeeded()
            return
        }
        let viewerWindow = UIWindow(windowScene: scene)
        viewerWindow.frame = scene.coordinateSpace.bounds
        viewerWindow.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
        viewerWindow.backgroundColor = UIColor.black.withAlphaComponent(0.92)
        viewerWindow.isUserInteractionEnabled = true

        let viewerHost = UIHostingController(rootView: AnyView(EmptyView()))
        viewerHost.view.backgroundColor = .clear
        viewerWindow.rootViewController = viewerHost
        viewerWindow.isHidden = false
        window = viewerWindow
        host = viewerHost
    }

    private func observeActivationIfNeeded() {
        guard !observesActivation else { return }
        observesActivation = true
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let pending = self.pendingURL else { return }
                self.show(url: pending)
            }
        }
    }
}

private struct CayPhotoViewerOverlay: View {
    let url: String
    let onClose: () -> Void

    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var loading = true
    @State private var errorMessage = ""
    @State private var showingSaveAlert = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { scale = min(max($0, 1), 6) }
                            .onEnded { _ in
                                if scale <= 1.02 {
                                    withAnimation { scale = 1; offset = .zero }
                                }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { offset = $0.translation }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation { scale = 1; offset = .zero }
                    }
                    .onLongPressGesture {
                        showingSaveAlert = true
                    }
            } else if loading {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "photo")
                        .font(.system(size: 40))
                        .foregroundStyle(.white.opacity(0.7))
                    Text(errorMessage.isEmpty ? "图片加载失败" : errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                    Button("重试") {
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            VStack {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.white.opacity(0.16), in: Circle())
                    }
                    .padding(.trailing, 16)
                    .padding(.top, 16)
                }
                Spacer()
                if image != nil {
                    HStack(spacing: 20) {
                        Button {
                            showingSaveAlert = true
                        } label: {
                            Label("保存图片", systemImage: "square.and.arrow.down")
                                .foregroundStyle(.white)
                        }
                        Button {
                            onClose()
                        } label: {
                            Label("关闭", systemImage: "xmark.circle")
                                .foregroundStyle(.white)
                        }
                    }
                    .font(.subheadline)
                    .padding(.bottom, 28)
                }
            }
        }
        .confirmationDialog("图片操作", isPresented: $showingSaveAlert) {
            Button("保存到相册", action: saveToPhotos)
            Button("分享", action: share)
            Button("取消", role: .cancel, action: {})
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        errorMessage = ""
        defer { loading = false }
        do {
            guard let data = try await fetchData(url) else {
                errorMessage = "图片数据为空"
                return
            }
            guard let decoded = UIImage(data: data) else {
                errorMessage = "无法解析图片内容"
                return
            }
            image = decoded
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func fetchData(_ raw: String) async throws -> Data? {
        if raw.lowercased().hasPrefix("data:") {
            let comma = raw.firstIndex(of: ",")
            guard let comma else { return nil }
            let meta = String(raw[..<comma])
            let payload = String(raw[raw.index(after: comma)...])
            guard let data = Data(base64Encoded: payload) else { return nil }
            if meta.contains(";base64") { return data }
            return payload.removingPercentEncoding?.data(using: .utf8)
        }
        guard let target = URL(string: raw) else { return nil }
        let (data, response) = try await URLSession.shared.data(from: target)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        return data
    }

    private func saveToPhotos() {
        guard let image, let data = image.pngData() else { return }
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }) { success, error in
            Task { @MainActor in
                if success {
                    JSToastBridge.post("图片已保存", type: "success")
                } else {
                    JSToastBridge.post(error?.localizedDescription ?? "图片保存失败", type: "error")
                }
            }
        }
    }

    private func share() {
        guard let image else { return }
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let controller = scene.windows.first?.rootViewController else { return }
        let activity = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        controller.present(activity, animated: true)
    }
}
