import SwiftUI

/// 段评/书评视图
struct BookReviewView: View {
    let source: BookSource
    let book: Book
    let chapter: Chapter?
    
    @State private var reviews: [BookReview] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    
    var body: some View {
        Group {
            if isLoading {
                ProgressView("加载评论...")
            } else if reviews.isEmpty {
                if let error = errorMessage {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundColor(.orange)
                        Text(error)
                            .font(.caption)
                            .appThemeText(.secondary)
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .appThemeText(.secondary)
                        Text("暂无评论")
                            .font(.caption)
                            .appThemeText(.secondary)
                    }
                }
            } else {
                List(reviews) { review in
                    ReviewRow(review: review, sourceUrl: source.id)
                }
            }
        }
        .navigationTitle("段评")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(GlobalJSToastModifier())
        .task {
            await loadReviews()
        }
    }
    
    private func loadReviews() async {
        isLoading = true
        errorMessage = nil
        
        guard let chapter = chapter else {
            isLoading = false
            return
        }
        
        reviews = await SourceService.shared.getReviews(
            source: source,
            book: book,
            chapter: chapter
        )
        
        isLoading = false
    }
}

/// 段评行视图
struct ReviewRow: View {
    let review: BookReview
    let sourceUrl: String
    @State private var avatarImage: UIImage?
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let avatar = review.avatar, !avatar.isEmpty {
                    Group {
                        if let avatarImage {
                            Image(uiImage: avatarImage)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: "person.circle.fill")
                                .resizable()
                                .foregroundColor(.gray)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .clipShape(Circle())
                    .task(id: "\(sourceUrl)|\(avatar)") {
                        guard let descriptor = ImageRequestDescriptor(urlString: avatar, sourceUrl: sourceUrl) else { return }
                        if let cached = ImageCacheService.shared.memoryCachedImage(for: descriptor, preferredSize: CGSize(width: 28, height: 28), scale: 2) {
                            avatarImage = cached
                            return
                        }
                        if let cached = await ImageCacheService.shared.cachedImageAsync(for: descriptor, preferredSize: CGSize(width: 28, height: 28), scale: 2) {
                            avatarImage = cached
                            return
                        }
                        avatarImage = await ImageCacheService.shared.downloadAndCache(for: descriptor, preferredSize: CGSize(width: 28, height: 28), scale: 2)
                    }
                }
                
                if let time = review.postTime {
                    Text(time)
                        .font(.caption2)
                        .appThemeText(.secondary)
                }
                
                Spacer()
            }
            
            Text(review.content)
                .font(.subheadline)
                .lineLimit(nil)
            
            if let quote = review.quote, !quote.isEmpty {
                Text(quote)
                    .font(.caption)
                    .appThemeText(.secondary)
                    .padding(6)
                    .background(Color(.systemGray6))
                    .cornerRadius(4)
            }
        }
        .padding(.vertical, 4)
    }
}
