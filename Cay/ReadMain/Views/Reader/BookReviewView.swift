import SwiftUI

/// 阅读器段评面板：与阅读器同底色、同字体、同卡片质感。
/// 数据来源为书源段评引擎（热评 / 本章说 / 作者说 / 按段段评 / 回复列表）。
struct BookReviewView: View {
    let source: BookSource
    let book: Book
    let chapter: Chapter?

    @Environment(\.dismiss) private var dismiss
    @State private var settings = ReadingSettings.shared
    @State private var tab: Tab = .hot
    @State private var bundle = SourceService.ChapterCommentsBundle()
    @State private var isLoading = true

    @State private var chapterPage = 1
    @State private var isLoadingMoreChapter = false

    @State private var selectedParagraph: CommentCount?
    @State private var paragraphPage = CommentPage()
    @State private var paragraphPageIndex = 1
    @State private var isLoadingParagraph = false
    @State private var isLoadingMoreParagraph = false

    private enum Tab: String, CaseIterable {
        case hot = "热评"
        case chapter = "本章说"
        case authorNote = "作者说"
        case paragraph = "段评"

        /// 只显示该源在 CommentSpec 里实际配置了规则的页签。
        func available(_ comments: CommentSpec?) -> Bool {
            guard let comments else { return false }
            switch self {
            case .hot: return comments.hot != nil
            case .chapter: return comments.chapter != nil
            case .authorNote: return comments.authorNote != nil
            case .paragraph: return comments.paragraphCounts != nil || comments.paragraphList != nil || comments.replies != nil
            }
        }
    }

    private var tabs: [Tab] {
        let all = Tab.allCases.filter { $0.available(source.comments) }
        return all.isEmpty ? [.hot] : all
    }

    private var readerText: Color { settings.textColor }
    private var readerBackground: Color { settings.backgroundColor }
    private var readerSecondary: Color { settings.textColor.opacity(0.62) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(tabs, id: \.self) { item in
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { tab = item }
                    } label: {
                        Text(item.rawValue)
                            .font(.readerUI(size: 13, weight: tab == item ? .semibold : .regular))
                            .foregroundStyle(tab == item ? readerText : readerSecondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .background(tab == item ? readerText.opacity(0.12) : Color.clear, in: Capsule())
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .readerToolbarCard(cornerRadius: 18)

            Divider().overlay(readerText.opacity(0.12))

            Group {
                if isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(readerText)
                        Text("正在加载段评…")
                            .font(.readerUI(size: 13))
                            .foregroundStyle(readerSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    switch tab {
                    case .hot:
                        commentList(bundle.hot, emptyText: "本章暂无热评")
                    case .chapter:
                        chapterCommentsTab
                    case .authorNote:
                        authorNoteTab
                    case .paragraph:
                        paragraphTab
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(readerBackground.ignoresSafeArea())
        .environment(\.colorScheme, settings.isDarkMode ? .dark : .light)
        .appThemeColorScheme(settings.isDarkMode ? .dark : .light)
        .navigationTitle("段评")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
                    .foregroundStyle(readerText)
            }
        }
        .modifier(GlobalJSToastModifier())
        .task { await loadBundle() }
    }

    // MARK: - 各页签

    private var chapterCommentsTab: some View {
        VStack(spacing: 0) {
            commentList(bundle.chapter.items, emptyText: "本章暂无评论")
            if bundle.chapter.hasMore == true {
                loadMoreButton(isBusy: isLoadingMoreChapter, label: "加载更多本章说") {
                    Task { await loadMoreChapterComments() }
                }
            }
        }
    }

    @ViewBuilder
    private var authorNoteTab: some View {
        if let note = bundle.authorNote, !note.text.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("作者说")
                            .font(.readerUI(size: 14, weight: .semibold))
                            .foregroundStyle(readerText)
                        Spacer()
                        if let time = note.time {
                            Text(time)
                                .font(.readerUI(size: 11))
                                .foregroundStyle(readerSecondary)
                        }
                    }
                    Text(note.text)
                        .font(.readerUI(size: 15))
                        .foregroundStyle(readerText)
                        .textSelection(.enabled)
                    if let images = note.images, !images.isEmpty {
                        Text(images.joined(separator: "\n"))
                            .font(.readerUI(size: 11))
                            .foregroundStyle(readerSecondary)
                    }
                }
                .padding(14)
                .readerToolbarCard(cornerRadius: 16)
                .padding(16)
            }
        } else {
            emptyState("本章暂无作者说")
        }
    }

    private var paragraphTab: some View {
        VStack(spacing: 0) {
            if let selected = selectedParagraph {
                HStack(spacing: 8) {
                    Button {
                        selectedParagraph = nil
                        paragraphPage = CommentPage()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.readerUI(size: 13, weight: .semibold))
                            .foregroundStyle(readerText)
                        Text("第 \(selected.paragraph) 段 · \(selected.count) 条")
                            .font(.readerUI(size: 13, weight: .semibold))
                            .foregroundStyle(readerText)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .readerToolbarCard(cornerRadius: 16)
                .padding(.horizontal, 16)
                .padding(.top, 10)

                if isLoadingParagraph {
                    Spacer()
                    ProgressView().tint(readerText)
                    Spacer()
                } else {
                    commentList(paragraphPage.items, emptyText: "这一段暂无段评")
                    if paragraphPage.hasMore == true {
                        loadMoreButton(isBusy: isLoadingMoreParagraph, label: "加载更多段评") {
                            Task { await loadMoreParagraphComments() }
                        }
                    }
                }
            } else if bundle.counts.isEmpty {
                emptyState("本章暂无段落段评")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(bundle.counts) { count in
                            Button {
                                selectedParagraph = count
                                paragraphPageIndex = 1
                                Task { await loadParagraphComments(count) }
                            } label: {
                                HStack(spacing: 10) {
                                    Text("第 \(count.paragraph) 段")
                                        .font(.readerUI(size: 14, weight: .medium))
                                        .foregroundStyle(readerText)
                                    if count.hot { hotBadge }
                                    Spacer()
                                    Text("\(count.count) 条")
                                        .font(.readerUI(size: 12))
                                        .foregroundStyle(readerSecondary)
                                    Image(systemName: "chevron.right")
                                        .font(.readerUI(size: 11))
                                        .foregroundStyle(readerSecondary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .readerToolbarCard(cornerRadius: 14)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private var hotBadge: some View {
        Text("热")
            .font(.readerUI(size: 10, weight: .semibold))
            .foregroundStyle(readerBackground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(readerText.opacity(0.8), in: Capsule())
    }

    // MARK: - 评论列表与卡片

    private func commentList(_ items: [BookComment], emptyText: String) -> some View {
        Group {
            if items.isEmpty {
                emptyState(emptyText)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(items) { comment in
                            CommentCard(
                                comment: comment,
                                source: source,
                                book: book,
                                chapter: chapter,
                                textColor: readerText,
                                secondaryColor: readerSecondary,
                                backgroundColor: readerBackground,
                                hotBadge: AnyView(hotBadge)
                            )
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func emptyState(_ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "bubble.left")
                .font(.readerUI(size: 22))
                .foregroundStyle(readerSecondary)
            Text(text)
                .font(.readerUI(size: 13))
                .foregroundStyle(readerSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadMoreButton(isBusy: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button {
            if !isBusy { action() }
        } label: {
            HStack(spacing: 6) {
                if isBusy {
                    ProgressView().tint(readerText)
                }
                Text(label)
                    .font(.readerUI(size: 12))
                    .foregroundStyle(readerSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 数据加载

    private func loadBundle() async {
        guard let chapter else { isLoading = false; return }
        isLoading = true
        bundle = await SourceService.shared.getChapterCommentsBundle(source: source, book: book, chapter: chapter)
        if !tabs.contains(tab) { tab = tabs[0] }
        isLoading = false
    }

    private func loadMoreChapterComments() async {
        guard let chapter, !isLoadingMoreChapter else { return }
        isLoadingMoreChapter = true
        chapterPage += 1
        let next = await SourceService.shared.getChapterCommentsPage(
            source: source, book: book, chapter: chapter, page: chapterPage
        )
        if !next.items.isEmpty {
            bundle.chapter.items.append(contentsOf: next.items)
            bundle.chapter.hasMore = next.hasMore
            bundle.chapter.cursor = next.cursor
        }
        isLoadingMoreChapter = false
    }

    private func loadParagraphComments(_ count: CommentCount) async {
        guard let chapter else { return }
        isLoadingParagraph = true
        paragraphPage = await SourceService.shared.getParagraphComments(
            source: source, book: book, chapter: chapter,
            paragraph: count.paragraph, paragraphKey: count.key
        )
        isLoadingParagraph = false
    }

    private func loadMoreParagraphComments() async {
        guard let chapter, let count = selectedParagraph, !isLoadingMoreParagraph else { return }
        isLoadingMoreParagraph = true
        paragraphPageIndex += 1
        let next = await SourceService.shared.getParagraphComments(
            source: source, book: book, chapter: chapter,
            paragraph: count.paragraph, paragraphKey: count.key,
            page: paragraphPageIndex, cursor: paragraphPage.cursor
        )
        if !next.items.isEmpty {
            paragraphPage.items.append(contentsOf: next.items)
            paragraphPage.hasMore = next.hasMore
            paragraphPage.cursor = next.cursor
        }
        isLoadingMoreParagraph = false
    }
}

/// 单条评论卡片：支持头像、点赞数、回复数、展开回复列表与回复翻页。
private struct CommentCard: View {
    let comment: BookComment
    let source: BookSource
    let book: Book
    let chapter: Chapter?
    let textColor: Color
    let secondaryColor: Color
    let backgroundColor: Color
    let hotBadge: AnyView

    @State private var showReplies = false
    @State private var replies: [BookComment] = []
    @State private var replyPage = 1
    @State private var replyCursor = ""
    @State private var hasMoreReplies = false
    @State private var isLoadingReplies = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let avatar = comment.avatar, !avatar.isEmpty {
                    CachedAsyncImage(
                        url: avatar,
                        book: book,
                        placeholder: Image(systemName: "person.circle.fill"),
                        targetSize: CGSize(width: 52, height: 52)
                    )
                    .frame(width: 26, height: 26)
                    .clipShape(Circle())
                }
                if let user = comment.user, !user.isEmpty {
                    Text(user)
                        .font(.readerUI(size: 12, weight: .semibold))
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                }
                if comment.isAuthor == true {
                    Text("作者")
                        .font(.readerUI(size: 10, weight: .semibold))
                        .foregroundStyle(backgroundColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(textColor.opacity(0.8), in: Capsule())
                }
                if comment.badge != nil {
                    hotBadge
                }
                Spacer(minLength: 0)
                if let time = comment.time {
                    Text(time)
                        .font(.readerUI(size: 11))
                        .foregroundStyle(secondaryColor)
                        .lineLimit(1)
                }
            }

            if let text = comment.content, !text.isEmpty {
                Text(text)
                    .font(.readerUI(size: 14))
                    .foregroundStyle(textColor)
                    .textSelection(.enabled)
            }

            if let replyTo = comment.replyTo, !replyTo.isEmpty {
                Text("回复 \(replyTo)")
                    .font(.readerUI(size: 11))
                    .foregroundStyle(secondaryColor)
            }

            HStack(spacing: 14) {
                if let likes = comment.likes {
                    Label("\(likes)", systemImage: "heart")
                        .font(.readerUI(size: 11))
                        .foregroundStyle(secondaryColor)
                }
                if let replyCount = comment.replyCount, replyCount > 0 || source.comments?.replies != nil {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { showReplies.toggle() }
                    } label: {
                        Label(replyCount > 0 ? "回复 \(replyCount)" : "回复", systemImage: "bubble.left")
                            .font(.readerUI(size: 11))
                            .foregroundStyle(showReplies ? textColor : secondaryColor)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }

            if let embedded = comment.replies, !embedded.isEmpty {
                ForEach(embedded) { child in
                    embeddedReplyRow(child)
                }
            }

            if showReplies {
                Divider().overlay(textColor.opacity(0.12))
                if isLoadingReplies && replies.isEmpty {
                    HStack {
                        ProgressView().tint(textColor)
                        Text("正在加载回复…")
                            .font(.readerUI(size: 11))
                            .foregroundStyle(secondaryColor)
                    }
                } else if replies.isEmpty {
                    Text("暂无回复")
                        .font(.readerUI(size: 11))
                        .foregroundStyle(secondaryColor)
                } else {
                    ForEach(replies) { child in
                        embeddedReplyRow(child)
                    }
                    if hasMoreReplies {
                        Button {
                            Task { await loadMoreReplies() }
                        } label: {
                            Text(isLoadingReplies ? "加载中…" : "加载更多回复")
                                .font(.readerUI(size: 11))
                                .foregroundStyle(secondaryColor)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoadingReplies)
                    }
                }
            }
        }
        .padding(12)
        .readerToolbarCard(cornerRadius: 14)
        .onChange(of: showReplies) { _, open in
            if open && replies.isEmpty {
                Task { await loadReplies() }
            }
        }
    }

    private func embeddedReplyRow(_ child: BookComment) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if let user = child.user, !user.isEmpty {
                    Text(user)
                        .font(.readerUI(size: 11, weight: .semibold))
                        .foregroundStyle(textColor)
                }
                if let replyTo = child.replyTo, !replyTo.isEmpty {
                    Text("回复 \(replyTo)")
                        .font(.readerUI(size: 10))
                        .foregroundStyle(secondaryColor)
                }
                Spacer(minLength: 0)
                if let time = child.time {
                    Text(time)
                        .font(.readerUI(size: 10))
                        .foregroundStyle(secondaryColor)
                }
            }
            if let text = child.content, !text.isEmpty {
                Text(text)
                    .font(.readerUI(size: 12))
                    .foregroundStyle(textColor.opacity(0.88))
                    .textSelection(.enabled)
            }
        }
        .padding(.leading, 10)
        .padding(.vertical, 4)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(textColor.opacity(0.16))
                .frame(width: 2)
        }
    }

    private func loadReplies() async {
        guard let chapter, source.comments?.replies != nil, !isLoadingReplies else { return }
        isLoadingReplies = true
        replyPage = 1
        let page = await SourceService.shared.getCommentReplies(
            source: source, book: book, chapter: chapter, comment: comment
        )
        replies = page.items
        replyCursor = page.cursor
        hasMoreReplies = page.hasMore ?? false
        isLoadingReplies = false
    }

    private func loadMoreReplies() async {
        guard let chapter, !isLoadingReplies else { return }
        isLoadingReplies = true
        replyPage += 1
        let page = await SourceService.shared.getCommentReplies(
            source: source, book: book, chapter: chapter, comment: comment,
            page: replyPage, cursor: replyCursor
        )
        if !page.items.isEmpty {
            replies.append(contentsOf: page.items)
            replyCursor = page.cursor
            hasMoreReplies = page.hasMore ?? false
        } else {
            hasMoreReplies = false
        }
        isLoadingReplies = false
    }
}
