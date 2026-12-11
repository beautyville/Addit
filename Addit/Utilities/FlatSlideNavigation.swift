import SwiftUI
import UIKit

/// Replaces the stock UINavigationController push/pop animation (incoming page
/// sliding *on top* of the outgoing one, which only creeps ~30% left under a
/// dimming shadow — a depth/stacking illusion) with a flat lateral slide: both
/// pages travel full-width in tandem, so navigating reads as panning between
/// adjacent regions of one continuous surface. Sheet presentations
/// (NowPlayingView etc.) are untouched — this only hooks push/pop.
///
/// SwiftUI has no public API for custom NavigationStack push transitions, so
/// this introspects the backing UINavigationController and installs a
/// transition delegate. The system interactive-pop gesture can't drive custom
/// animators, so an equivalent edge-swipe is re-created with a
/// percent-driven transition.
///
/// Usage: attach `.flatSlideNavigation()` to the *root content* of a
/// NavigationStack (it must sit inside the stack to find its nav controller).
extension View {
    func flatSlideNavigation() -> some View {
        background(FlatSlideIntrospector())
    }
}

// MARK: - Introspection

private struct FlatSlideIntrospector: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> FlatSlideProbeViewController {
        FlatSlideProbeViewController()
    }

    func updateUIViewController(_ controller: FlatSlideProbeViewController, context: Context) {
        controller.installIfNeeded()
    }
}

/// Invisible child controller whose only job is to reach the enclosing
/// UINavigationController once it lands in the hierarchy.
final class FlatSlideProbeViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        installIfNeeded()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        installIfNeeded()
    }

    func installIfNeeded() {
        guard let nav = navigationController else { return }
        FlatSlideCoordinator.install(on: nav)
    }
}

// MARK: - Coordinator (delegate + edge-swipe)

private var flatSlideCoordinatorKey: UInt8 = 0

final class FlatSlideCoordinator: NSObject, UINavigationControllerDelegate, UIGestureRecognizerDelegate {
    private weak var navigationController: UINavigationController?
    /// SwiftUI's internal delegate — it syncs the NavigationStack path with
    /// UIKit's transitions, so every callback we don't consume must still
    /// reach it (see forwarding overrides below).
    private weak var originalDelegate: UINavigationControllerDelegate?
    private var interactionController: UIPercentDrivenInteractiveTransition?
    private let backHaptic = UIImpactFeedbackGenerator(style: .light)

    /// Idempotent: retained via associated object on the nav controller, so
    /// multiple screens in the same stack calling `.flatSlideNavigation()`
    /// share one coordinator. Re-asserts delegate ownership on every call —
    /// SwiftUI may re-stamp the delegate during updates, which would silently
    /// restore the stock stacking transition.
    static func install(on nav: UINavigationController) {
        _ = flatSlideSwizzlesInstalled
        if let existing = objc_getAssociatedObject(nav, &flatSlideCoordinatorKey) as? FlatSlideCoordinator {
            existing.reassertDelegateIfNeeded()
            return
        }
        let coordinator = FlatSlideCoordinator(navigationController: nav)
        objc_setAssociatedObject(nav, &flatSlideCoordinatorKey, coordinator, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func reassertDelegateIfNeeded() {
        guard let nav = navigationController, nav.delegate !== self else { return }
        originalDelegate = nav.delegate
        nav.delegate = self
    }

    private init(navigationController nav: UINavigationController) {
        self.navigationController = nav
        self.originalDelegate = nav.delegate
        super.init()
        nav.delegate = self

        // The system interactive-pop recognizer bypasses custom animators and
        // glitches when one is installed; replace it with our own edge pan
        // driving a percent transition through the same flat-slide animator.
        nav.interactivePopGestureRecognizer?.isEnabled = false
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
        edge.edges = .left
        edge.delegate = self
        nav.view.addGestureRecognizer(edge)
    }

    // MARK: Delegate forwarding

    // Everything not implemented here flows through to SwiftUI's original
    // delegate untouched — breaking that link desyncs the NavigationStack path.
    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (originalDelegate?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let original = originalDelegate, original.responds(to: aSelector) {
            return original
        }
        return super.forwardingTarget(for: aSelector)
    }

    // MARK: Transitions

    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController,
        to toVC: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        guard operation != .none else { return nil }
        // A pop no finger is dragging is a tap on back — the bar's own button,
        // or a screen's own (Chat's) dismissing — so it gets a pop of its own.
        // The edge swipe sets `interactionController` before it pops, which is
        // how it's told apart: a drag you can still cancel shouldn't thump.
        if operation == .pop && interactionController == nil {
            backHaptic.impactOccurred()
        }
        return FlatSlideAnimator(operation: operation)
    }

    func navigationController(
        _ navigationController: UINavigationController,
        interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning
    ) -> (any UIViewControllerInteractiveTransitioning)? {
        interactionController
    }

    // MARK: Edge swipe → percent-driven pop

    @objc private func handleEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard let nav = navigationController, let view = nav.view else { return }
        let progress = max(0, min(1, gesture.translation(in: view).x / view.bounds.width))

        switch gesture.state {
        case .began:
            guard nav.viewControllers.count > 1, interactionController == nil else { return }
            let controller = UIPercentDrivenInteractiveTransition()
            controller.completionCurve = .easeOut
            interactionController = controller
            nav.popViewController(animated: true)
        case .changed:
            interactionController?.update(progress)
        case .ended, .cancelled:
            let flungBack = gesture.velocity(in: view).x > 500
            if gesture.state == .ended && (progress > 0.35 || flungBack) {
                interactionController?.finish()
            } else {
                interactionController?.cancel()
            }
            interactionController = nil
        default:
            break
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let nav = navigationController else { return false }
        return nav.viewControllers.count > 1
            && nav.transitionCoordinator == nil
            && interactionController == nil
    }

    /// The back swipe first, over anything that scrolls sideways under it —
    /// the tracking screen's two pages, whose first would otherwise take a
    /// drag from the left edge as its own bounce, so back never started. That
    /// scroller waits for this to fail, which it does at once for any touch
    /// that didn't start at the edge, so paging itself isn't held up. Vertical
    /// scrollers (every list) aren't affected.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let scrollView = otherGestureRecognizer.view as? UIScrollView,
              otherGestureRecognizer === scrollView.panGestureRecognizer else { return false }
        return scrollView.contentSize.width > scrollView.bounds.width + 1
    }
}

// MARK: - Forcing animated transitions

/// SwiftUI's NavigationStack drives path-change pushes through
/// UINavigationController with `animated: false` and runs its *own* transition
/// animation at the SwiftUI layer — an animation that dies when the navigation
/// delegate is replaced, leaving pushes instant. (Pops from the back button or
/// edge swipe go through UIKit with `animated: true`, which is why only pushes
/// broke.) The fix — same one swiftui-navigation-transitions uses — is to
/// swizzle the stack-mutation methods and force `animated: true`, routing the
/// transition through UIKit's machinery and therefore our animator. Scoped:
/// only navigation controllers carrying a FlatSlideCoordinator are affected.
private let flatSlideSwizzlesInstalled: Void = {
    func exchange(_ original: Selector, _ swizzled: Selector) {
        guard
            let originalMethod = class_getInstanceMethod(UINavigationController.self, original),
            let swizzledMethod = class_getInstanceMethod(UINavigationController.self, swizzled)
        else {
            assertionFailure("FlatSlideNavigation: failed to swizzle \(original)")
            return
        }
        method_exchangeImplementations(originalMethod, swizzledMethod)
    }
    exchange(#selector(UINavigationController.pushViewController(_:animated:)),
             #selector(UINavigationController.flatSlide_pushViewController(_:animated:)))
    exchange(#selector(UINavigationController.setViewControllers(_:animated:)),
             #selector(UINavigationController.flatSlide_setViewControllers(_:animated:)))
    exchange(#selector(UINavigationController.popViewController(animated:)),
             #selector(UINavigationController.flatSlide_popViewController(animated:)))
    exchange(#selector(UINavigationController.popToViewController(_:animated:)),
             #selector(UINavigationController.flatSlide_popToViewController(_:animated:)))
    exchange(#selector(UINavigationController.popToRootViewController(animated:)),
             #selector(UINavigationController.flatSlide_popToRootViewController(animated:)))
}()

extension UINavigationController {
    /// Only force animation for on-screen stacks that opted into flat-slide.
    fileprivate var flatSlideForcesAnimation: Bool {
        objc_getAssociatedObject(self, &flatSlideCoordinatorKey) != nil
            && viewIfLoaded?.window != nil
    }

    // NOTE: bodies calling their own selector are not recursion — after
    // method_exchangeImplementations that call lands on UIKit's original.

    @objc fileprivate func flatSlide_pushViewController(_ viewController: UIViewController, animated: Bool) {
        flatSlide_pushViewController(viewController, animated: animated || flatSlideForcesAnimation)
    }

    @objc fileprivate func flatSlide_setViewControllers(_ viewControllers: [UIViewController], animated: Bool) {
        // SwiftUI calls this on plain body updates too; only a change of the
        // top controller on an already-populated stack is a real navigation.
        let isNavigation = !self.viewControllers.isEmpty
            && viewControllers.last !== self.viewControllers.last
        flatSlide_setViewControllers(viewControllers, animated: animated || (isNavigation && flatSlideForcesAnimation))
    }

    @objc fileprivate func flatSlide_popViewController(animated: Bool) -> UIViewController? {
        flatSlide_popViewController(animated: animated || flatSlideForcesAnimation)
    }

    @objc fileprivate func flatSlide_popToViewController(_ viewController: UIViewController, animated: Bool) -> [UIViewController]? {
        flatSlide_popToViewController(viewController, animated: animated || flatSlideForcesAnimation)
    }

    @objc fileprivate func flatSlide_popToRootViewController(animated: Bool) -> [UIViewController]? {
        flatSlide_popToRootViewController(animated: animated || flatSlideForcesAnimation)
    }
}

// MARK: - Animator

/// Both views translate a full container-width in lockstep — outgoing exits
/// completely as incoming enters, no parallax, no dimming, no shadow.
final class FlatSlideAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    /// One duration for push *and* pop — see the curve note in
    /// `interruptibleAnimator`; the two directions have to match or navigating
    /// feels lopsided. Tune here, not per-direction.
    ///
    /// 0.26 since 2026-10-29, measured off a screen recording of
    /// untitled.stream's library → album push, which the user held up as the
    /// smooth one: its page crosses in ~0.23s and is still by ~0.25s, moving a
    /// steady ~48pt a 60 Hz frame for the first five, then settling — a cubic
    /// ease-out, peaking near 3,000pt/s. At 0.11 on `.easeOut` this one peaked
    /// past twice that, 60pt apart between 120 Hz frames, which the eye can't
    /// follow as one thing moving: it read as a jump, not a glide. (It had
    /// been cut to 0.11 because the destination builds ~50ms after the tap and
    /// the slide was the rest of the wait; leaving at full speed is what keeps
    /// a longer one feeling quick.)
    static let duration: TimeInterval = 0.26
    /// Leaves at full speed and spends its second half settling — CSS's
    /// ease-out-cubic, the shape the recording traced. UIKit's `.easeOut`
    /// starts gently, which at a longer duration would feel late.
    static let settle = UICubicTimingParameters(
        controlPoint1: CGPoint(x: 0.33, y: 1),
        controlPoint2: CGPoint(x: 0.68, y: 1)
    )

    private let operation: UINavigationController.Operation
    private var propertyAnimator: UIViewPropertyAnimator?

    init(operation: UINavigationController.Operation) {
        self.operation = operation
    }

    func transitionDuration(using context: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        Self.duration
    }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        interruptibleAnimator(using: context).startAnimation()
    }

    func interruptibleAnimator(
        using context: any UIViewControllerContextTransitioning
    ) -> any UIViewImplicitlyAnimating {
        if let propertyAnimator { return propertyAnimator }

        let container = context.containerView
        let width = container.bounds.width
        let push = operation == .push

        guard
            let fromView = context.view(forKey: .from),
            let toView = context.view(forKey: .to),
            let toVC = context.viewController(forKey: .to)
        else {
            // Degenerate context: complete immediately with a no-op animator.
            let animator = UIViewPropertyAnimator(duration: 0, curve: .linear) {}
            animator.addCompletion { _ in context.completeTransition(true) }
            propertyAnimator = animator
            return animator
        }

        toView.frame = context.finalFrame(for: toVC)
        container.addSubview(toView)
        // Incoming page starts one full width off to the side it enters from.
        toView.transform = CGAffineTransform(translationX: push ? width : -width, y: 0)

        // Swallow taps while pages are in flight.
        fromView.isUserInteractionEnabled = false
        toView.isUserInteractionEnabled = false

        // Linear while a finger is scrubbing so the pages track it 1:1.
        // Tap-triggered transitions share one ease-out in BOTH directions —
        // easeInOut spikes to ~2x average velocity mid-flight, which made
        // pushes read way faster than pops even at identical durations. Push
        // and pop must share one duration + one curve so the two directions
        // feel the same.
        let timing: UITimingCurveProvider = context.isInteractive
            ? UICubicTimingParameters(animationCurve: .linear)
            : Self.settle
        let animator = UIViewPropertyAnimator(duration: transitionDuration(using: context), timingParameters: timing)
        animator.addAnimations {
            fromView.transform = CGAffineTransform(translationX: push ? -width : width, y: 0)
            toView.transform = .identity
        }
        animator.addCompletion { _ in
            fromView.transform = .identity
            toView.transform = .identity
            fromView.isUserInteractionEnabled = true
            toView.isUserInteractionEnabled = true
            context.completeTransition(!context.transitionWasCancelled)
        }
        propertyAnimator = animator
        return animator
    }
}

// MARK: - The same slide, in place

/// The flat slide for a page that changes what it shows without navigating:
/// the library switching between Google Drive, OneDrive and Local. What it
/// shows is photographed as it stands, `change` runs, and the photograph and
/// the new contents cross in tandem exactly as a push or pop does:
/// `FlatSlideAnimator`'s duration and curve, full-width travel.
///
/// Only the contents move — the scroll view the albums are in (grid, list,
/// canvas or empty state). The dock, the bar's blur and the background stay
/// where they are, as the navigation bar does in a push (2026-11-19: the user
/// asked for the search bar and buttons to hold still).
///
/// One live view and a still, not two live copies of the library: its grid
/// holds state — arranging, its labels, the scroll offset box — that two of
/// it at once would fight over, and the outgoing half only has to look like
/// itself while it leaves.
///
/// Which scroll view is the new library's is told, not guessed: a marker
/// inside the contents (`slideArrival`, keyed on the library) lands in the
/// window during SwiftUI's update, and the scroll view around it is the one.
/// Picking the page's biggest scroll view at that moment found the *old*
/// one when the layout changed (Local's empty state to Google's grid): the
/// new one wasn't laid out yet and measured nothing, and the old one, still
/// there, was removed a moment later with the still in it. The still is
/// re-homed next to the new scroll view for the same reason.
///
/// The motion can't start in that update: UIKit animation is off there, and
/// an animator started in it jumps straight to its end (which made every
/// switch a plain swap). The start is set there; the motion begins on the
/// next turn of the run loop.
///
/// A change that rebuilds the stack (switching to another account of the
/// same cloud, which keys a fresh `ContentView`) arrives on another page; it
/// just appears, as it did before.
@MainActor
final class PageSlider {
    private struct Departure {
        let still: UIView
        weak var page: UIView?
        let forward: Bool
        /// Where the still sits, in window coordinates.
        let frame: CGRect
    }

    fileprivate weak var anchor: UIView?
    private var departure: Departure?
    private var inFlight: UIViewPropertyAnimator?

    /// Runs `change`, sliding the contents across as a push does (`forward`:
    /// the new contents enter from the right) or as a pop does. With nothing
    /// on screen to photograph, it just runs `change`.
    func slide(forward: Bool, _ change: () -> Void) {
        // A second switch mid-slide lands the first where it was going, then
        // starts its own from there.
        if let inFlight {
            inFlight.stopAnimation(false)
            inFlight.finishAnimation(at: .end)
        }
        departure?.still.removeFromSuperview()
        departure = nil
        guard let page = pageView(), page.window != nil,
              let contents = Self.contents(of: page), let host = contents.superview,
              let still = contents.snapshotView(afterScreenUpdates: false) else {
            change()
            return
        }
        still.frame = contents.frame
        host.insertSubview(still, aboveSubview: contents)
        departure = Departure(still: still, page: page, forward: forward,
                              frame: contents.convert(contents.bounds, to: nil))
        change()
        // If the change never arrives on this page, the still mustn't be left
        // over it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, let departure = self.departure, departure.still === still else { return }
            still.removeFromSuperview()
            self.departure = nil
        }
    }

    /// A marker inside the contents has landed in a window. If a still is
    /// waiting, the scroll view around the marker is the new library's: the
    /// still goes beside it, both are set at their start, and the motion
    /// starts on the next turn of the run loop.
    fileprivate func arrive(at marker: UIView) {
        guard let departure else { return }
        var view: UIView? = marker.superview
        while let current = view, !(current is UIScrollView) { view = current.superview }
        guard let mover = view, let host = mover.superview,
              let page = departure.page, mover.isDescendant(of: page) else { return }
        self.departure = nil

        let still = departure.still
        still.frame = host.convert(departure.frame, from: nil)
        host.insertSubview(still, aboveSubview: mover)
        let width = departure.frame.width
        let forward = departure.forward
        mover.transform = CGAffineTransform(translationX: forward ? width : -width, y: 0)
        mover.isUserInteractionEnabled = false
        DispatchQueue.main.async { [weak self] in
            let animator = UIViewPropertyAnimator(duration: FlatSlideAnimator.duration,
                                                  timingParameters: FlatSlideAnimator.settle)
            animator.addAnimations {
                mover.transform = .identity
                still.transform = CGAffineTransform(translationX: forward ? -width : width, y: 0)
            }
            animator.addCompletion { [weak self] _ in
                mover.transform = .identity
                mover.isUserInteractionEnabled = true
                still.removeFromSuperview()
                if self?.inFlight === animator { self?.inFlight = nil }
            }
            self?.inFlight = animator
            animator.startAnimation()
        }
    }

    /// The page's contents as they stand: its biggest scroll view, if it
    /// covers at least half the page. Not searched inside, so a scroller
    /// within a scroller never wins. Only for the departing side, which has
    /// been laid out.
    private static func contents(of page: UIView) -> UIScrollView? {
        var best: UIScrollView?
        var bestArea: CGFloat = 0
        func walk(_ view: UIView) {
            for sub in view.subviews where !sub.isHidden {
                if let scroll = sub as? UIScrollView {
                    let frame = scroll.convert(scroll.bounds, to: page)
                    let area = frame.width * frame.height
                    if area > bestArea { best = scroll; bestArea = area }
                } else {
                    walk(sub)
                }
            }
        }
        walk(page)
        return bestArea >= page.bounds.width * page.bounds.height / 2 ? best : nil
    }

    /// The view of the navigation controller's top page, when the anchor is
    /// in it.
    private func pageView() -> UIView? {
        guard let anchor else { return nil }
        var responder: UIResponder? = anchor
        while let next = responder?.next {
            if let controller = next as? UIViewController,
               let navigation = controller.navigationController,
               let top = navigation.topViewController, top.isViewLoaded,
               anchor.isDescendant(of: top.view) {
                return top.view
            }
            responder = next
        }
        return nil
    }
}

extension View {
    /// Lets `slider` find the page this view is on. Attach inside the
    /// navigation stack's page, like `flatSlideNavigation()`.
    func pageSlider(_ slider: PageSlider) -> some View {
        background(PageSliderAnchor(slider: slider, marksArrival: false).frame(width: 0, height: 0))
    }

    /// Marks this view as inside the contents that `slider` moves. Attach
    /// inside the scroll view, keyed on what `slide` changes: a new key is a
    /// new marker, and a marker landing in the window is how the slider
    /// knows the change has arrived, and in which scroll view.
    func slideArrival<Key: Hashable>(_ slider: PageSlider, key: Key) -> some View {
        background(PageSliderAnchor(slider: slider, marksArrival: true).id(key).frame(width: 0, height: 0))
    }
}

private struct PageSliderAnchor: UIViewRepresentable {
    let slider: PageSlider
    let marksArrival: Bool

    func makeUIView(context: Context) -> PageSliderAnchorView {
        let view = PageSliderAnchorView()
        view.slider = slider
        view.marksArrival = marksArrival
        return view
    }

    func updateUIView(_ view: PageSliderAnchorView, context: Context) {
        view.slider = slider
    }
}

final class PageSliderAnchorView: UIView {
    weak var slider: PageSlider?
    var marksArrival = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, let slider else { return }
        if marksArrival {
            slider.arrive(at: self)
        } else {
            slider.anchor = self
        }
    }
}
