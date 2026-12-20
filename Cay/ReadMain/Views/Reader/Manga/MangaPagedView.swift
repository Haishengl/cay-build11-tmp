import SwiftUI
import UIKit

/// 漫画翻页模式视图（UIPageViewController 包装）
///
/// 水平滑动翻页，每页一张图片，支持缩放。
struct MangaPagedView: UIViewControllerRepresentable {
    let pages: [MangaPage]
    @Binding var currentPageIndex: Int
    let onCenterTap: () -> Void
    let onPageChange: (Int) -> Void

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pvc = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [.interPageSpacing: 4]
        )
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator
        pvc.view.backgroundColor = .black

        if let initialVC = context.coordinator.pageController(for: currentPageIndex) {
            pvc.setViewControllers([initialVC], direction: .forward, animated: false)
        }

        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        context.coordinator.pages = pages
        context.coordinator.onCenterTap = onCenterTap
        context.coordinator.onPageChange = onPageChange

        // 外部页码变化 → 同步 UIPageViewController
        let coordIndex = context.coordinator.currentIndex
        if currentPageIndex != coordIndex, currentPageIndex >= 0, currentPageIndex < pages.count {
            let direction: UIPageViewController.NavigationDirection = currentPageIndex > coordIndex ? .forward : .reverse
            if let vc = context.coordinator.pageController(for: currentPageIndex) {
                context.coordinator.currentIndex = currentPageIndex
                pvc.setViewControllers([vc], direction: direction, animated: false)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(pages: pages, startIndex: currentPageIndex, onCenterTap: onCenterTap, onPageChange: onPageChange, binding: $currentPageIndex)
    }

    // MARK: - Coordinator

    class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var pages: [MangaPage]
        var currentIndex: Int
        var onCenterTap: () -> Void
        var onPageChange: (Int) -> Void
        var binding: Binding<Int>

        init(pages: [MangaPage], startIndex: Int, onCenterTap: @escaping () -> Void, onPageChange: @escaping (Int) -> Void, binding: Binding<Int>) {
            self.pages = pages
            self.currentIndex = startIndex
            self.onCenterTap = onCenterTap
            self.onPageChange = onPageChange
            self.binding = binding
        }

        func pageController(for index: Int) -> MangaPageContentViewController? {
            guard index >= 0, index < pages.count else { return nil }
            let vc = MangaPageContentViewController()
            vc.configure(page: pages[index], totalPages: pages.count)
            vc.onCenterTap = { [weak self] in self?.onCenterTap() }
            vc.onLeftTap = { [weak self] in
                guard let self else { return }
                self.navigatePage(direction: -1, from: vc)
            }
            vc.onRightTap = { [weak self] in
                guard let self else { return }
                self.navigatePage(direction: 1, from: vc)
            }
            return vc
        }

        private func navigatePage(direction: Int, from vc: UIViewController) {
            let newIndex = currentIndex + direction
            guard newIndex >= 0, newIndex < pages.count else { return }
            guard let parent = vc.parent as? UIPageViewController,
                  let newVC = pageController(for: newIndex) else { return }
            currentIndex = newIndex
            binding.wrappedValue = newIndex
            onPageChange(newIndex)
            let navDirection: UIPageViewController.NavigationDirection = direction > 0 ? .forward : .reverse
            parent.setViewControllers([newVC], direction: navDirection, animated: true)
        }

        // MARK: - DataSource

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            guard let vc = viewController as? MangaPageContentViewController,
                  let page = vc.page else { return nil }
            return pageController(for: page.pageIndex - 1)
        }

        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            guard let vc = viewController as? MangaPageContentViewController,
                  let page = vc.page else { return nil }
            return pageController(for: page.pageIndex + 1)
        }

        // MARK: - Delegate

        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            guard completed,
                  let vc = pageViewController.viewControllers?.first as? MangaPageContentViewController,
                  let page = vc.page else { return }

            // 重置上一页的缩放
            for prev in previousViewControllers {
                (prev as? MangaPageContentViewController)?.resetZoomIfNeeded()
            }

            currentIndex = page.pageIndex
            binding.wrappedValue = page.pageIndex
            onPageChange(page.pageIndex)
        }
    }
}
