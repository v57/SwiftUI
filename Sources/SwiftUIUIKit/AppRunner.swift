#if os(iOS)
import UIKit
import BackgroundTasks
import _SwiftUICore

/// Runs an `App` with UIKit: an application delegate, and a window with the first scene in each of the app's UIKit
/// scenes. `openWindow` opens another UIKit scene where the app may have several, else a full-screen page over the window.
@MainActor
public enum UIKitAppRunner {
    static var scenes: [WindowDescription] = []
    /// The app's `@UIApplicationDelegateAdaptor` delegate: what this one doesn't answer goes to it.
    nonisolated(unsafe) static var userDelegate: (NSObject & UIApplicationDelegate)?

    public static func install() { AppRuntime.runner = { run($0) } }

    static func run(_ descriptions: [WindowDescription]) -> Never {
        scenes = descriptions
        AppRuntime.openWindow = { open(id: $0, value: $1) }
        AppRuntime.dismissWindow = { dismiss(id: $0, value: $1) }
        AppRuntime.presentWindow = { description, onClose in
            scenes.append(description)
            return present(scenes.count - 1, value: nil, onClose: onClose)
        }
        AppRuntime.closePresentedWindow = { ($0 as? UIViewController)?.dismiss(animated: true) }
        UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(UIKitAppDelegate.self))
        exit(0)
    }

    // MARK: Windows

    struct OpenWindow {
        weak var controller: GraphHostingController?
        weak var session: UISceneSession?
        var scene: Int
        var value: AnyHashable?
    }
    static var windows: [OpenWindow] = []
    /// What the UIKit scenes being opened show, by the activity's number.
    static var pending: [String: (scene: Int, value: AnyHashable?)] = [:]
    static let activityType = "dev.v57.swiftui.openWindow"

    static func makeController(_ scene: Int, value: AnyHashable?) -> GraphHostingController {
        let description = scenes[scene]
        return GraphHostingController { GraphHostingView { description.makeGraphForValue($0, value) } }
    }

    private static func index(id: String?, value: AnyHashable?) -> Int? {
        if let id { return scenes.firstIndex { $0.id == id } }
        if let value { return scenes.firstIndex { scene in scene.valueType.map { type(of: value.base) == $0 } ?? false } }
        return scenes.firstIndex(where: \.opensAtLaunch)
    }

    private static func open(id: String?, value: AnyHashable?) {
        guard let index = index(id: id, value: value), let application = UIKitApplication.shared else { return }
        windows.removeAll { $0.controller == nil }
        let same = windows.first { $0.scene == index && (scenes[index].isSingle || $0.value == value) }
        guard application.supportsMultipleScenes else {
            if same == nil { _ = present(index, value: value) {} }
            return
        }
        let request: UISceneSessionActivationRequest
        if let session = same?.session {
            request = UISceneSessionActivationRequest(session: session)
        } else {
            let activity = NSUserActivity(activityType: activityType)
            let number = UUID().uuidString
            activity.userInfo = ["window": number]
            pending[number] = (index, value)
            request = UISceneSessionActivationRequest(role: .windowApplication, userActivity: activity)
        }
        application.activateSceneSession(for: request)
    }

    private static func dismiss(id: String?, value: AnyHashable?) {
        guard let index = index(id: id, value: value) else { return }
        for window in windows where window.scene == index && (value == nil || window.value == value) {
            if let controller = window.controller, controller.presentingViewController != nil {
                controller.dismiss(animated: true)
            } else if let session = window.session, UIKitApplication.shared?.supportsMultipleScenes == true {
                UIKitApplication.shared?.requestSceneSessionDestruction(session, options: nil)
            }
        }
    }

    /// A window as a page over the front one.
    private static func present(_ index: Int, value: AnyHashable?, onClose: @escaping @MainActor () -> Void) -> AnyObject? {
        let scene = UIKitApplication.shared?.connectedScenes.first { $0.activationState == .foregroundActive } as? UIWindowScene
        guard let top = scene?.keyWindow?.rootViewController?.view.topViewController else { return nil }
        let controller = makeController(index, value: value)
        let page = PageController(controller, title: scenes[index].title, onClose: onClose)
        windows.append(OpenWindow(controller: controller, session: nil, scene: index, value: value))
        top.present(page, animated: true)
        return page
    }

    /// Has the way out a window's close button is elsewhere.
    private final class PageController: UINavigationController {
        private let onClose: @MainActor () -> Void

        init(_ content: UIViewController, title: String, onClose: @escaping @MainActor () -> Void) {
            self.onClose = onClose
            super.init(nibName: nil, bundle: nil)
            content.title = title
            content.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
            viewControllers = [content]
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if isBeingDismissed { onClose() }
        }
    }

    // MARK: State

    static func setPhase(_ phase: ScenePhase, of controller: GraphHostingController?) {
        controller?.host.graph.setEnvironment { $0.scenePhase = phase }
        // The app's own phase is its most active scene's.
        let states = UIKitApplication.shared?.connectedScenes.map(\.activationState) ?? []
        AppRuntime.environment.scenePhase = states.contains(.foregroundActive) || phase == .active ? .active : states.contains(.foregroundInactive) ? .inactive : phase
    }
}

final class UIKitAppDelegate: UIResponder, UIApplicationDelegate {
    private var user: (NSObject & UIApplicationDelegate)? { UIKitAppRunner.userDelegate }

    private var restoredScenes: (any NSObjectProtocol)?

    func application(_ application: UIApplication, willFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        registerBackgroundTasks()
        // The system keeps a scene's configuration between launches, its delegate's class too. After an update from a
        // version made with Apple's SwiftUI that is Apple's delegate, which would leave the window empty.
        restoredScenes = NotificationCenter.default.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let object = note.object
            MainActor.assumeIsolated {
                guard let scene = object as? UIWindowScene, scene.session.role == .windowApplication,
                      !(scene.delegate is UIKitSceneDelegate) else { return }
                let delegate = UIKitSceneDelegate()
                scene.delegate = delegate
                delegate.connect(scene, to: scene.session, options: nil)
            }
        }
        return user?.application?(application, willFinishLaunchingWithOptions: options) ?? true
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        user?.application?(application, didFinishLaunchingWithOptions: options) ?? true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let own = user?.application?(application, configurationForConnecting: session, options: options)
        guard session.role == .windowApplication else { return own ?? UISceneConfiguration(name: nil, sessionRole: session.role) }
        UIKitSceneDelegate.userClass = own?.delegateClass as? (NSObject & UIWindowSceneDelegate).Type
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = UIKitSceneDelegate.self
        return configuration
    }

    private func registerBackgroundTasks() {
        for (identifier, perform) in AppRuntime.backgroundTasks {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                let work = Task {
                    await perform(())
                    task.setTaskCompleted(success: !Task.isCancelled)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }

    // What isn't here is the app's delegate's.
    override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || user?.responds(to: selector) == true }
    override func forwardingTarget(for selector: Selector!) -> Any? { user?.responds(to: selector) == true ? user : nil }
}

final class UIKitSceneDelegate: UIResponder, UIWindowSceneDelegate {
    /// The scene delegate the app's own delegate asked for.
    static var userClass: (NSObject & UIWindowSceneDelegate).Type?
    private let user = userClass?.init()
    var window: UIWindow?
    private var controller: GraphHostingController?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        connect(scene, to: session, options: options)
    }

    /// `options` is nil for a scene taken over from another delegate.
    func connect(_ scene: UIWindowScene, to session: UISceneSession, options: UIScene.ConnectionOptions?) {
        let activities = options?.userActivities ?? []
        let opened = activities.first { $0.activityType == UIKitAppRunner.activityType }
        let number = opened?.userInfo?["window"] as? String
        guard let shown = number.flatMap({ UIKitAppRunner.pending.removeValue(forKey: $0) })
            ?? (UIKitAppRunner.scenes.firstIndex(where: \.opensAtLaunch) ?? UIKitAppRunner.scenes.indices.first).map({ ($0, nil) }) else { return }
        let controller = UIKitAppRunner.makeController(shown.scene, value: shown.value)
        controller.isWindowRoot = true
        self.controller = controller
        UIKitAppRunner.windows.append(.init(controller: controller, session: session, scene: shown.scene, value: shown.value))
        UIKitAppRunner.setPhase(.inactive, of: controller)
        scene.title = UIKitAppRunner.scenes[shown.scene].title
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        self.window = window
        if let options { user?.scene?(scene, willConnectTo: session, options: options) }
        window.makeKeyAndVisible()
        if let options { AppRuntime.openWhenHandled(options.urlContexts.map(\.url)) }
        for activity in activities where activity !== opened { deliver(activity) }
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        AppRuntime.openWhenHandled(contexts.map(\.url))
        user?.scene?(scene, openURLContexts: contexts)
    }

    func scene(_ scene: UIScene, continue activity: NSUserActivity) {
        deliver(activity)
        user?.scene?(scene, continue: activity)
    }

    private func deliver(_ activity: NSUserActivity, attempts: Int = 100) {
        // The views may not be up yet; a link is an opened URL to an app that takes no activities.
        if AppRuntime.continueUserActivity(activity) { return }
        if activity.activityType == NSUserActivityTypeBrowsingWeb, let url = activity.webpageURL { return AppRuntime.openWhenHandled([url]) }
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.deliver(activity, attempts: attempts - 1) }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        UIKitAppRunner.setPhase(.active, of: controller)
        user?.sceneDidBecomeActive?(scene)
    }

    func sceneWillResignActive(_ scene: UIScene) {
        UIKitAppRunner.setPhase(.inactive, of: controller)
        user?.sceneWillResignActive?(scene)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        UIKitAppRunner.setPhase(.inactive, of: controller)
        user?.sceneWillEnterForeground?(scene)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        UIKitAppRunner.setPhase(.background, of: controller)
        // The system may stop the app before the next run-loop turn: the views hear it now.
        controller?.host.graph.update()
        user?.sceneDidEnterBackground?(scene)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        user?.sceneDidDisconnect?(scene)
        window = nil
        controller = nil
    }

    override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || user?.responds(to: selector) == true }
    override func forwardingTarget(for selector: Selector!) -> Any? { user?.responds(to: selector) == true ? user : nil }
}

// MARK: - UIApplicationDelegateAdaptor

/// Mirrors `SwiftUI.UIApplicationDelegateAdaptor`: makes the delegate once; the runner's own forwards to it.
@MainActor @propertyWrapper
public struct UIApplicationDelegateAdaptor<DelegateType: NSObject & UIApplicationDelegate>: DynamicProperty {
    public let wrappedValue: DelegateType

    public init(_ delegateType: DelegateType.Type = DelegateType.self) {
        if let existing = UIKitAppRunner.userDelegate as? DelegateType {
            wrappedValue = existing
        } else {
            wrappedValue = delegateType.init()
            UIKitAppRunner.userDelegate = wrappedValue
        }
    }
}

extension UIApplicationDelegateAdaptor where DelegateType: ObservableObject {
    public var projectedValue: ObservedObject<DelegateType>.Wrapper { ObservedObject(wrappedValue: wrappedValue).projectedValue }
}
#endif
