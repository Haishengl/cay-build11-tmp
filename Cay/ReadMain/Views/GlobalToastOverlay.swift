import SwiftUI

struct GlobalToastOverlay: View {
    @Environment(AppErrorPresenter.self) private var presenter

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
                .allowsHitTesting(false)

            if let item = presenter.current {
                toastCard(item)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, 88)
                    .onTapGesture {
                        presenter.dismiss()
                    }
                    .id(item.id)
            }
        }
    }

    @ViewBuilder
    private func toastCard(_ item: ToastItem) -> some View {
        HStack(spacing: 8) {
            Image(systemName: item.level.icon)
                .foregroundStyle(item.level.tintColor)
                .font(.body.weight(.semibold))

            Text(item.message)
                .font(.subheadline)
                .foregroundStyle(.white)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 8, x: 0, y: 4)
        .frame(maxWidth: 320)
    }
}

struct GlobalJSToastModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
    }
}
