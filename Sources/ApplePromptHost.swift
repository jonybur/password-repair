import AuthenticationServices
import Darwin
import UIKit

@MainActor
enum ApplePromptHost {
    fileprivate static var operation: (@MainActor () async -> Int32)?
    private static var presenting = false

    static func run(_ operation: @escaping @MainActor () async -> Int32) -> Never {
        self.operation = operation
        exit(
            UIApplicationMain(
                CommandLine.argc, CommandLine.unsafeArgv, nil,
                NSStringFromClass(PromptDelegate.self)))
    }

    static func withAnchor<T>(_ operation: @MainActor (ASPresentationAnchor) async throws -> T)
        async throws -> T
    {
        try Task.checkCancellation()
        guard !presenting else { throw Failure.promptInProgress }
        presenting = true
        defer { presenting = false }

        let scene = try await promptScene()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let deadline = ContinuousClock.now + .seconds(5)
        while scene.activationState != .foregroundActive {
            guard ContinuousClock.now < deadline else { throw Failure.noPromptWindow }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try await operation(window)
    }

    private static func promptScene() async throws -> UIWindowScene {
        let application = UIApplication.shared
        if let scene = application.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            if scene.activationState != .foregroundActive {
                application.activateSceneSession(for: .init(session: scene.session))
            }
            return scene
        }

        application.activateSceneSession(for: .init())
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if let scene = application.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                return scene
            }
        }
        throw Failure.noPromptWindow
    }

    private enum Failure: LocalizedError {
        case promptInProgress, noPromptWindow

        var errorDescription: String? {
            switch self {
            case .promptInProgress: "Finish the open password prompt first."
            case .noPromptWindow: "Could not open the Apple Passwords prompt."
            }
        }
    }
}

@MainActor
private final class PromptDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        guard let operation = ApplePromptHost.operation else { return false }
        ApplePromptHost.operation = nil
        Task { @MainActor in exit(await operation()) }
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.sceneClass = UIWindowScene.self
        return configuration
    }
}
