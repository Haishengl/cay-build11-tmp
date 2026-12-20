import UIKit

final class WebPageCurlWidgetOverlay: UIViewController, ReaderWidgetRendering {
    private struct Content: Equatable {
        let chapterIndex: Int
        let chapterTitle: String
        let pageIndex: Int
        let chapterTotalPages: Int
        let isFirstPage: Bool
        let isLoading: Bool
        let isError: Bool
        let bookName: String
        let totalChapters: Int
        let configuration: ReaderWidgetConfiguration
        let textColor: UIColor
    }

    let isInteractive: Bool
    let showsLayoutWidgets = true
    private(set) var pageData: PageData?
    var settings: ReadingSettings?
    var bookName = ""
    var totalChapters = 0
    lazy var widgetRefreshDriver = ReaderWidgetRefreshDriver { [weak self] event in
        self?.refreshDynamicContent(event: event)
    }
    var widgetLabels: [UUID: UILabel] = [:]
    var widgetImageViews: [UUID: UIImageView] = [:]
    var lastWidgetIds: Set<UUID>?
    var renderedWidgetSymbols: [UUID: (view: ObjectIdentifier, state: ReaderWidgetSymbolState)] = [:]
    var renderedWidgetConfiguration: ReaderWidgetConfiguration?
    private var displayedContent: Content?
    private var displayedSize = CGSize.zero

    init() {
        isInteractive = true
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        view = UIView()
        view.isUserInteractionEnabled = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        widgetRefreshDriver.setVisible(true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        widgetRefreshDriver.setVisible(false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard displayedSize != view.bounds.size else { return }
        displayedSize = view.bounds.size
        refreshAllWidgetContent()
    }

    func show(page: PageData, input: PageViewController) {
        let content = Content(
            chapterIndex: page.chapterIndex, chapterTitle: page.chapterTitle,
            pageIndex: page.pageIndex, chapterTotalPages: page.chapterTotalPages,
            isFirstPage: page.isFirstPageOfChapter, isLoading: page.isLoadingPlaceholder,
            isError: page.isErrorPlaceholder, bookName: input.bookName, totalChapters: input.totalChapters,
            configuration: input.widgetConfiguration, textColor: input.settings.textUIColor
        )
        guard displayedContent != content else { return }
        displayedContent = content
        pageData = page
        settings = input.settings
        bookName = input.bookName
        totalChapters = input.totalChapters
        displayedSize = view.bounds.size
        refreshAllWidgetContent()
    }

    func attach(to pageController: UIViewController) {
        pageController.addChild(self)
        view.frame = pageController.view.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pageController.view.addSubview(view)
        didMove(toParent: pageController)
    }
}
