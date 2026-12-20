import SwiftUI

// MARK: - 统一登录修饰器

/// 封装 SourceLoginView 弹窗的可复用逻辑。
/// 使用方式:
///   .sourceLogin(source: $loginSource, onDismiss: { ... })
struct SourceLoginModifier: ViewModifier {
    @Binding var loginSource: BookSource?
    let book: Book?
    let chapter: Chapter?
    var onLoginDismiss: (() -> Void)?

    func body(content: Content) -> some View {
        content
            // 登录弹窗
            .sheet(item: $loginSource, onDismiss: {
                onLoginDismiss?()
            }) { source in
                SourceLoginView(source: source, book: book, chapter: chapter)
                    .appAppearanceColorScheme()
            }
    }
}

extension View {
    /// 添加统一登录弹窗支持。
    func sourceLogin(
        source: Binding<BookSource?>,
        book: Book? = nil,
        chapter: Chapter? = nil,
        onDismiss: (() -> Void)? = nil
    ) -> some View {
        modifier(SourceLoginModifier(
            loginSource: source,
            book: book,
            chapter: chapter,
            onLoginDismiss: onDismiss
        ))
    }
}
