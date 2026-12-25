import UIKit
import DcCore

class AllMediaViewController: UIPageViewController {

    private struct Page {
        let headerTitle: String
        let type1: Int32
        let type2: Int32
        let type3: Int32
    }

    private let dcContext: DcContext
    private let chatId: Int
    private var prevIndex: Int = 0
    /// fm: as a contact's Artifacts tab this screen has no header of its own,
    /// so its switch sits at the top of its own view, and each list starts under it.
    private let embedded: Bool
    /// The switch under the header, and the gap between it and where the lists start.
    private static let switchTop: CGFloat = 6
    private static let switchHeight: CGFloat = 32
    private static let underSwitch: CGFloat = 8

    /// fm: Gallery first, and the page it opens on: pictures are what people come for. Apps, seldom tapped, at the right end.
    private var pages: [Page] = [
        Page(
            headerTitle: String.localized("gallery"),
            type1: DC_MSG_IMAGE, type2: DC_MSG_GIF, type3: DC_MSG_VIDEO
        ),
        Page(
            headerTitle: String.localized("audio"),
            type1: DC_MSG_AUDIO, type2: DC_MSG_VOICE, type3: 0
        ),
        Page(
            headerTitle: String.localized("files"),
            type1: DC_MSG_FILE, type2: 0, type3: 0
        ),
        Page(
            headerTitle: String.localized("webxdc_apps"),
            type1: DC_MSG_WEBXDC, type2: 0, type3: 0
        ),
    ]

    /// fm: turns to the page that holds messages of this type; nothing happens for a type no page holds.
    func show(pageOf type: Int32) {
        guard type != 0, let index = pages.firstIndex(where: { [$0.type1, $0.type2, $0.type3].contains(type) }), index != prevIndex else { return }
        prevIndex = index
        guard isViewLoaded else { return } // it opens there
        setViewControllers([makeViewController(pages[index])], direction: .forward, animated: false, completion: nil)
        segmentControl.selectedSegmentIndex = index
    }

    private lazy var segmentControl: UISegmentedControl = {
        let control = UISegmentedControl(items: pages.map({$0.headerTitle}))
        control.tintColor = DcColors.primary
        control.addTarget(self, action: #selector(segmentControlChanged), for: .valueChanged)
        control.selectedSegmentIndex = 0
        return control
    }()

    private lazy var mapButton: UIBarButtonItem = {
        return UIBarButtonItem(image: UIImage(systemName: "map"), style: .plain, target: self, action: #selector(showMap))
    }()

    init(dcContext: DcContext, chatId: Int = 0, embedded: Bool = false) {
        self.dcContext = dcContext
        self.chatId = chatId
        self.embedded = embedded
        super.init(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [:])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        dataSource = self
        delegate = self
        if embedded {
            view.backgroundColor = .clear // the contact's backdrop shows through
            segmentControl.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(segmentControl)
            NSLayoutConstraint.activate([
                segmentControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Self.switchTop),
                segmentControl.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
                segmentControl.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
                segmentControl.heightAnchor.constraint(equalToConstant: Self.switchHeight),
            ])
        } else {
            navigationItem.titleView = segmentControl
        }
        navigationItem.rightBarButtonItem = UserDefaults.standard.bool(forKey: "location_streaming") ? mapButton : nil
        navigationItem.scrollEdgeAppearance = navigationController?.navigationBar.standardAppearance

        let page = pages[prevIndex]
        setViewControllers([makeViewController(page)], direction: .forward, animated: false, completion: nil)
        segmentControl.selectedSegmentIndex = prevIndex
    }

    /// fm: as a tab each page keeps the whole screen and its LIST starts under the
    /// switch: the page's safe area is lowered by the switch's band, and the list's
    /// top is pinned to it. A list clips to its own bounds, so no row passes behind
    /// the switch or the header, whatever the wallpaper. The page controller's own
    /// scroll view keeps its frame: given another, its pages came to rest to the
    /// right of their place after a turn.
    private func startUnderTheSwitch(_ page: UIViewController) {
        page.additionalSafeAreaInsets.top = Self.switchTop + Self.switchHeight + Self.underSwitch
        page.loadViewIfNeeded()
        page.view.backgroundColor = .clear
        for list in page.view.subviews where list is UIScrollView {
            list.backgroundColor = .clear
            for pin in page.view.constraints where pin.firstItem === list && pin.firstAttribute == .top
                && pin.secondItem === page.view && pin.secondAttribute == .top {
                pin.isActive = false
            }
            list.topAnchor.constraint(equalTo: page.view.safeAreaLayoutGuide.topAnchor).isActive = true
        }
    }

    // MARK: - actions
    @objc private func segmentControlChanged(_ sender: UISegmentedControl) {
        if sender.selectedSegmentIndex < pages.count {
            let page = pages[sender.selectedSegmentIndex]
            setViewControllers([makeViewController(page)],
                               direction: sender.selectedSegmentIndex > prevIndex ? .forward : .reverse, animated: true, completion: nil)
            prevIndex = sender.selectedSegmentIndex
        }
    }

    @objc private func showMap() {
        navigationController?.pushViewController(MapViewController(dcContext: dcContext, chatId: chatId), animated: true)
    }

    // MARK: - factory
    private func makeViewController(_ page: Page) -> UIViewController {
        let controller: UIViewController
        if page.type1 == DC_MSG_IMAGE {
            controller = GalleryViewController(context: dcContext, chatId: chatId)
        } else {
            let files = FilesViewController(context: dcContext, chatId: chatId, type1: page.type1, type2: page.type2, type3: page.type3)
            files.clearGround = embedded
            controller = files
        }
        if embedded {
            startUnderTheSwitch(controller)
        }
        return controller
    }
}

// MARK: - UIPageViewControllerDataSource, UIPageViewControllerDelegate
extension AllMediaViewController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    func getIndexFromObject(_ viewController: UIViewController) -> Int {
        let type1: Int32
        if let filesViewContoller = viewController as? FilesViewController {
            type1 = filesViewContoller.type1
        } else {
            type1 = DC_MSG_IMAGE
        }
        for (index, page) in pages.enumerated() {
            if page.type1 == type1 {
                return index
            }
        }
        return 0
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        let i = getIndexFromObject(viewController)
        if i > 0 {
            return makeViewController(pages[i - 1])
        }
        return nil
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        let i = getIndexFromObject(viewController)
        if i < (pages.count - 1) {
            return makeViewController(pages[i + 1])
        }
        return nil
    }

    func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        if let viewController = pendingViewControllers.first {
            let i = getIndexFromObject(viewController)
            segmentControl.selectedSegmentIndex = i
            prevIndex = i
        }
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        if let viewController = previousViewControllers.first, !completed {
            let i = getIndexFromObject(viewController)
            segmentControl.selectedSegmentIndex = i
            prevIndex = i
        }
    }
}
