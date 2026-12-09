import AuthenticationServices
import Foundation

@MainActor
final class ApplePasswords: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding
{
    private let anchor: ASPresentationAnchor
    private var controller: ASAuthorizationController?
    private var selection: CheckedContinuation<ASPasswordCredential, Error>?
    private var saving = false

    init(anchor: ASPresentationAnchor) {
        self.anchor = anchor
    }

    func choose() async throws -> ASPasswordCredential {
        guard controller == nil, !saving else { throw Failure.requestInProgress }
        try Task.checkCancellation()

        let request = ASAuthorizationPasswordProvider().createRequest()
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        defer {
            controller.delegate = nil
            controller.presentationContextProvider = nil
            self.controller = nil
            self.selection = nil
        }

        let identifier = ObjectIdentifier(controller)
        let credential: ASPasswordCredential = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                selection = continuation
                controller.performRequests()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let controller = self.controller,
                    ObjectIdentifier(controller) == identifier
                else { return }
                self.finish(.failure(CancellationError()))
                controller.cancel()
            }
        }

        try Task.checkCancellation()
        return credential
    }

    func requestSave(username: String, password: String, site: URL) async throws {
        guard controller == nil, !saving else { throw Failure.requestInProgress }
        let linkedHost =
            Bundle.main.object(forInfoDictionaryKey: "PasswordRepairPilotHost") as? String
        guard let scope = ASAutoFillURLScope(url: site), scope.scheme == .https,
            !scope.host.isEmpty,
            scope.host == linkedHost,
            site.user == nil, site.password == nil, site.port == nil,
            site.path == "/", site.query == nil, site.fragment == nil
        else { throw Failure.invalidSite }
        try Task.checkCancellation()

        saving = true
        defer { saving = false }

        do {
            let credential = ASPasswordCredential(user: username, password: password)
            try await ASCredentialDataManager().save(
                password: credential, for: scope, anchor: anchor)
        } catch {
            if error is CancellationError || (error as? ASAuthorizationError)?.code == .canceled {
                throw CancellationError()
            }
            throw Failure.saveRequestFailed
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        anchor
    }

    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        guard self.controller === controller else { return }
        guard let credential = authorization.credential as? ASPasswordCredential else {
            finish(.failure(Failure.selectionFailed))
            return
        }
        finish(.success(credential))
    }

    func authorizationController(
        controller: ASAuthorizationController, didCompleteWithError error: Error
    ) {
        guard self.controller === controller else { return }
        if (error as? ASAuthorizationError)?.code == .canceled {
            finish(.failure(CancellationError()))
        } else {
            finish(.failure(Failure.selectionFailed))
        }
    }

    private func finish(_ result: Result<ASPasswordCredential, Error>) {
        let continuation = selection
        selection = nil
        continuation?.resume(with: result)
    }

    private enum Failure: LocalizedError {
        case requestInProgress, invalidSite, selectionFailed, saveRequestFailed

        var errorDescription: String? {
            switch self {
            case .requestInProgress: "Finish the open password prompt first."
            case .invalidSite: "This site is not linked to Password Repair."
            case .selectionFailed: "Could not select a saved password."
            case .saveRequestFailed: "Could not request a password save."
            }
        }
    }
}
