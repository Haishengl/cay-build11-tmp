import UIKit

/// 条漫（Webtoon）模式控制器 — 纵向连续滚动
///
/// 使用 UICollectionView + CompositionalLayout 实现：
/// - 图片纵向依次排列，按实际宽高比动态调整高度
/// - UICollectionViewDataSourcePrefetching 预取图片
/// - 跨章节无缝连续滚动：接近底部预加载下一章，到达底部自动追加
/// - 点击中间区域切换工具栏
class MangaWebtoonViewController: UIViewController {

    var pages: [MangaPage] = []
    var onCenterTap: (() -> Void)?
    var onPageChange: ((Int) -> Void)?
    var onNearEnd: (() -> Void)?
    var onReachEnd: (() -> Void)?
    var onScrollEnd: (() -> Void)?

    var initialPageIndex: Int = 0

    private(set) var isUserScrolling = false

    private var collectionView: UICollectionView!

    private var aspectRatios: [String: CGFloat] = [:]

    private var lastReportedPage: Int = -1

    private var hasPerformedInitialScroll = false

    private var hasReportedEnd = false
    private var hasReportedNearEnd = false

    private var pendingInvalidations: [IndexPath] = []

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupCollectionView()
        setupTapGesture()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !hasPerformedInitialScroll && !pages.isEmpty {
            hasPerformedInitialScroll = true
            if initialPageIndex > 0 && initialPageIndex < pages.count {
                collectionView.scrollToItem(at: IndexPath(item: initialPageIndex, section: 0), at: .top, animated: false)
            }
            lastReportedPage = initialPageIndex
        }
    }

    func reloadData(pages: [MangaPage]) {
        self.pages = pages
        lastReportedPage = -1
        hasReportedNearEnd = true
        hasReportedEnd = false
        pendingInvalidations.removeAll()
        Logger.warning("[webtoon] reloadData pages=\(pages.count)", module: .reader)
        collectionView.reloadData()
    }

    func appendPages(_ newPages: [MangaPage]) {
        guard !newPages.isEmpty, !pages.isEmpty else {
            Logger.warning("[webtoon] appendSkip cur=\(pages.count) add=\(newPages.count)", module: .reader)
            return
        }
        let oldCount = pages.count
        pages.append(contentsOf: newPages)
        let indexPaths = (oldCount..<pages.count).map { IndexPath(item: $0, section: 0) }
        Logger.warning("[webtoon] append +\(indexPaths.count) items at [\(oldCount)..<\(pages.count))", module: .reader)
        UIView.performWithoutAnimation {
            collectionView.performBatchUpdates { collectionView.insertItems(at: indexPaths) }
        }
        hasReportedEnd = false
        hasReportedNearEnd = false
    }

    func scrollToPage(_ index: Int, animated: Bool = false) {
        guard index >= 0, index < pages.count else { return }
        Logger.warning("[webtoon] scrollTo \(index) animated=\(animated)", module: .reader)
        collectionView.scrollToItem(at: IndexPath(item: index, section: 0), at: .top, animated: animated)
    }

    // MARK: - Setup

    private func setupCollectionView() {
        let layout = createLayout()
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .black
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.register(WebtoonImageCell.self, forCellWithReuseIdentifier: WebtoonImageCell.reuseID)
        view.addSubview(collectionView)
    }

    private func createLayout() -> UICollectionViewCompositionalLayout {
        let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(500))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 0
        return UICollectionViewCompositionalLayout(section: section)
    }

    private func setupTapGesture() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        collectionView.addGestureRecognizer(tap)
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in: view)
        let height = view.bounds.height
        if location.y > height * 0.25 && location.y < height * 0.75 {
            onCenterTap?()
        }
    }

    // MARK: - Layout Invalidation (deferred & scroll-safe)

    private func scheduleAspectRatioUpdate(for indexPath: IndexPath) {
        pendingInvalidations.append(indexPath)
        if !isUserScrolling { applyPendingInvalidations() }
    }

    private func applyPendingInvalidations() {
        guard !pendingInvalidations.isEmpty else { return }
        Logger.warning("[webtoon] invalidate \(pendingInvalidations.count) items scrolling=\(isUserScrolling)", module: .reader)
        let paths = pendingInvalidations
        pendingInvalidations.removeAll()
        let ctx = UICollectionViewLayoutInvalidationContext()
        ctx.invalidateItems(at: paths)
        collectionView.collectionViewLayout.invalidateLayout(with: ctx)
    }
}

// MARK: - DataSource

extension MangaWebtoonViewController: UICollectionViewDataSource {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { pages.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: WebtoonImageCell.reuseID, for: indexPath) as! WebtoonImageCell
        let page = pages[indexPath.item]
        cell.configure(page: page) { [weak self] ratio in
            guard let self, self.aspectRatios[page.imageURL] == nil else { return }
            self.aspectRatios[page.imageURL] = ratio
            self.scheduleAspectRatioUpdate(for: indexPath)
        }
        return cell
    }
}

// MARK: - Delegate

extension MangaWebtoonViewController: UICollectionViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard hasPerformedInitialScroll else { return }
        let contentHeight = scrollView.contentSize.height
        guard contentHeight > 0 else { return }
        let scrollBottom = scrollView.contentOffset.y + scrollView.bounds.height

        let center = CGPoint(x: collectionView.bounds.midX, y: collectionView.contentOffset.y + collectionView.bounds.height * 0.3)
        if let indexPath = collectionView.indexPathForItem(at: center) {
            let page = indexPath.item
            if page != lastReportedPage {
                lastReportedPage = page
                onPageChange?(page)
            }
        }

        if !hasReportedNearEnd, scrollBottom >= contentHeight - 400 {
            hasReportedNearEnd = true
            Logger.warning("[webtoon] nearEnd contentHeight=\(contentHeight)", module: .reader)
            onNearEnd?()
        }

        if !hasReportedEnd, scrollBottom >= contentHeight - 50 {
            hasReportedEnd = true
            Logger.warning("[webtoon] reachEnd contentHeight=\(contentHeight)", module: .reader)
            onReachEnd?()
        }

        if scrollBottom < contentHeight - 600 {
            hasReportedNearEnd = false
            hasReportedEnd = false
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        Logger.warning("[webtoon] beginDrag", module: .reader)
        isUserScrolling = true
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            Logger.warning("[webtoon] endDrag pend=\(pendingInvalidations.count)", module: .reader)
            isUserScrolling = false
            applyPendingInvalidations()
            onScrollEnd?()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        Logger.warning("[webtoon] endDecel pend=\(pendingInvalidations.count)", module: .reader)
        isUserScrolling = false
        applyPendingInvalidations()
        onScrollEnd?()
    }
}

// MARK: - Prefetching

extension MangaWebtoonViewController: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let prefetchPages = indexPaths.compactMap { pages[safe: $0.item] }
        Task { await MangaImageCacheService.shared.preloadImages(pages: prefetchPages) }
    }
}

// MARK: - WebtoonImageCell

private class WebtoonImageCell: UICollectionViewCell {
    static let reuseID = "WebtoonImageCell"

    private let pageImageView = UIImageView()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private var loadTask: Task<Void, Never>?
    private var currentURL: String?
    var onAspectRatioLoaded: ((CGFloat) -> Void)?
    private var loadedAspectRatio: CGFloat?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .black
        pageImageView.contentMode = .scaleAspectFit
        pageImageView.clipsToBounds = true
        pageImageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(pageImageView)
        activityIndicator.color = .white
        activityIndicator.hidesWhenStopped = true
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(activityIndicator)
        NSLayoutConstraint.activate([
            pageImageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            pageImageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            pageImageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            pageImageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            activityIndicator.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(page: MangaPage, onAspectRatio: @escaping (CGFloat) -> Void) {
        self.onAspectRatioLoaded = onAspectRatio
        currentURL = page.imageURL
        loadedAspectRatio = nil

        if let cached = MangaImageCacheService.shared.getCachedImage(
            for: page.imageURL,
            requestContext: page.imageRequestContext
        ) {
            pageImageView.image = cached
            activityIndicator.stopAnimating()
            loadedAspectRatio = cached.size.height / max(cached.size.width, 1)
            DispatchQueue.main.async { [weak self] in
                guard self?.currentURL == page.imageURL else { return }
                onAspectRatio(cached.size.height / max(cached.size.width, 1))
            }
            return
        }

        pageImageView.image = nil
        activityIndicator.startAnimating()
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            let image = await MangaImageCacheService.shared.getImage(
                url: page.imageURL,
                requestContext: page.imageRequestContext
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.currentURL == page.imageURL else { return }
                self.activityIndicator.stopAnimating()
                if let image {
                    self.pageImageView.image = image
                    self.loadedAspectRatio = image.size.height / max(image.size.width, 1)
                    self.onAspectRatioLoaded?(image.size.height / max(image.size.width, 1))
                }
            }
        }
    }

    override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        let attr = super.preferredLayoutAttributesFitting(layoutAttributes)
        let w = attr.frame.width
        attr.frame.size.height = w * (loadedAspectRatio ?? (pageImageView.image.map { $0.size.height / max($0.size.width, 1) } ?? 1.4))
        return attr
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        pageImageView.image = nil
        currentURL = nil
        loadedAspectRatio = nil
    }
}
