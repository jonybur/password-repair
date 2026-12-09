import Foundation

@MainActor
final class JellyfinClient {
    struct Challenge {
        let code: String
        fileprivate let secret: String
        fileprivate let deviceID: UUID
        fileprivate let expiresAt: ContinuousClock.Instant
    }

    struct Account: Equatable {
        let id: UUID
        let username: String
    }

    enum Failure: LocalizedError {
        case invalidHost
        case associationMissing
        case connectionFailed
        case invalidResponse
        case approvalUnavailable
        case approvalExpired
        case unsupportedAccount
        case changeRejected
        case changeUnconfirmed

        var errorDescription: String? {
            switch self {
            case .invalidHost: "This build needs a linked Jellyfin host."
            case .associationMissing: "This site needs to be linked before you can continue."
            case .connectionFailed: "Could not connect to the site. Try again."
            case .invalidResponse: "The site sent an unexpected response."
            case .approvalUnavailable:
                "Could not start Quick Connect. Check that it is enabled in Jellyfin."
            case .approvalExpired: "The Jellyfin approval expired. Start again."
            case .unsupportedAccount: "Choose a Jellyfin user account with a local password."
            case .changeRejected: "Jellyfin rejected the password change."
            case .changeUnconfirmed: "Jellyfin could not confirm whether the password changed."
            }
        }
    }

    private enum Endpoint: String {
        case association = "/.well-known/apple-app-site-association"
        case initiate = "/QuickConnect/Initiate"
        case connect = "/QuickConnect/Connect"
        case authenticate = "/Users/AuthenticateWithQuickConnect"
        case currentUser = "/Users/Me"
        case password = "/Users/Password"
        case logout = "/Sessions/Logout"
    }

    private struct Association: Decodable {
        struct WebCredentials: Decodable {
            let apps: [String]
        }

        let webcredentials: WebCredentials
    }

    private struct ConnectResult: Decodable {
        let authenticated: Bool
        let code: String
        let secret: String

        enum CodingKeys: String, CodingKey {
            case authenticated = "Authenticated"
            case code = "Code"
            case secret = "Secret"
        }
    }

    private struct User: Decodable {
        struct Policy: Decodable {
            let isAdministrator: Bool
            let isDisabled: Bool
            let authenticationProvider: String

            enum CodingKeys: String, CodingKey {
                case isAdministrator = "IsAdministrator"
                case isDisabled = "IsDisabled"
                case authenticationProvider = "AuthenticationProviderId"
            }
        }

        let id: String
        let name: String
        let hasPassword: Bool
        let policy: Policy

        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case name = "Name"
            case hasPassword = "HasPassword"
            case policy = "Policy"
        }

        var eligibleAccount: Account? {
            guard !policy.isAdministrator, !policy.isDisabled, hasPassword,
                policy.authenticationProvider
                    == "Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider",
                !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil
            else { return nil }

            // Jellyfin servers can use a compact UUID.
            let groups = [8, 4, 4, 4, 12]
            var remaining = id[...]
            let normalized =
                id.count == 32
                ? groups.map { length in
                    let group = remaining.prefix(length)
                    remaining = remaining.dropFirst(length)
                    return String(group)
                }.joined(separator: "-")
                : id
            guard let uuid = UUID(uuidString: normalized) else { return nil }
            return Account(id: uuid, username: name)
        }
    }

    private struct Authentication: Decodable {
        let user: User
        let accessToken: String

        enum CodingKeys: String, CodingKey {
            case user = "User"
            case accessToken = "AccessToken"
        }
    }

    private let host: String
    private let deviceID = UUID()
    private let session: URLSession
    private var associationVerified = false
    private var started = false
    private var exchanged = false
    private var submitted = false
    private var accessToken: String?
    private var approvedAccount: Account?

    init(host: String) throws {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count > 1,
            let suffix = labels.last, suffix.utf8.contains(where: { (97...122).contains($0) }),
            labels.allSatisfy({ label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                    && label.utf8.allSatisfy {
                        (97...122).contains($0) || (48...57).contains($0) || $0 == 45
                    }
            })
        else { throw Failure.invalidHost }

        self.host = host
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        session = URLSession(
            configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func verifyAssociation(appID: String) async throws {
        associationVerified = false
        let response = try await send(.association)
        guard !appID.isEmpty, response.status == 200,
            let association = try? JSONDecoder().decode(Association.self, from: response.data),
            association.webcredentials.apps.contains(appID)
        else { throw Failure.associationMissing }
        associationVerified = true
    }

    func startQuickConnect() async throws -> Challenge {
        guard associationVerified else { throw Failure.associationMissing }
        guard !started else { throw Failure.approvalUnavailable }
        started = true
        let response = try await send(.initiate, method: "POST")
        guard response.status == 200 else { throw Failure.approvalUnavailable }
        let result = try decode(ConnectResult.self, response.data)
        guard !result.authenticated, result.code.utf8.count == 6,
            result.code.utf8.allSatisfy({ (48...57).contains($0) }),
            Self.isHex(result.secret, count: 64)
        else { throw Failure.invalidResponse }

        return Challenge(
            code: result.code, secret: result.secret, deviceID: deviceID,
            expiresAt: ContinuousClock.now.advanced(by: .seconds(120)))
    }

    func waitForApproval(_ challenge: Challenge) async throws -> Account {
        guard associationVerified, started, !exchanged, challenge.deviceID == deviceID else {
            throw Failure.approvalUnavailable
        }
        exchanged = true
        while ContinuousClock.now < challenge.expiresAt {
            let state = try await send(
                .connect, query: [URLQueryItem(name: "secret", value: challenge.secret)])
            guard state.status == 200 else {
                throw state.status == 404 ? Failure.approvalExpired : Failure.approvalUnavailable
            }
            let result = try decode(ConnectResult.self, state.data)
            guard result.code == challenge.code, result.secret == challenge.secret else {
                throw Failure.invalidResponse
            }
            if result.authenticated, ContinuousClock.now < challenge.expiresAt {
                return try await exchangeApproval(challenge.secret)
            }
            try await Task.sleep(for: .seconds(2))
        }
        throw Failure.approvalExpired
    }

    func changePassword(for account: Account, currentPassword: String, newPassword: String)
        async throws
    {
        guard associationVerified, !submitted, approvedAccount == account, let accessToken,
            !currentPassword.isEmpty, !newPassword.isEmpty, currentPassword != newPassword
        else { throw Failure.changeRejected }
        submitted = true

        let body: Data
        do {
            guard try await currentAccount(token: accessToken) == account,
                self.accessToken == accessToken
            else {
                throw Failure.changeRejected
            }
            body = try JSONEncoder().encode(["CurrentPw": currentPassword, "NewPw": newPassword])
            try Task.checkCancellation()
        } catch {
            throw Failure.changeRejected
        }

        // Name the approved account so the site requires its current password.
        let status: Int
        do {
            let user = URLQueryItem(name: "userId", value: account.id.uuidString)
            status = try await send(
                .password, method: "POST", query: [user], body: body, token: accessToken
            ).status
        } catch {
            throw Failure.changeUnconfirmed
        }
        switch status {
        case 204: return
        case 401, 403, 404: throw Failure.changeRejected
        default: throw Failure.changeUnconfirmed
        }
    }

    func endSession() async {
        let token = accessToken
        accessToken = nil
        approvedAccount = nil
        guard let token else { return }
        let logout = Task { _ = try? await send(.logout, method: "POST", token: token) }
        await logout.value
    }

    private func exchangeApproval(_ secret: String) async throws -> Account {
        let body = try JSONEncoder().encode(["Secret": secret])
        let response = try await send(.authenticate, method: "POST", body: body)
        guard response.status == 200 else { throw Failure.approvalUnavailable }
        let result = try decode(Authentication.self, response.data)
        guard Self.isHex(result.accessToken, count: 32) else { throw Failure.invalidResponse }
        accessToken = result.accessToken

        do {
            let activeAccount = try await currentAccount(token: result.accessToken)
            try Task.checkCancellation()
            guard accessToken == result.accessToken, result.user.eligibleAccount == activeAccount
            else {
                throw Failure.unsupportedAccount
            }
            approvedAccount = activeAccount
            return activeAccount
        } catch {
            await endSession()
            throw error
        }
    }

    private func currentAccount(token: String) async throws -> Account {
        let response = try await send(.currentUser, token: token)
        guard response.status == 200,
            let account = try decode(User.self, response.data).eligibleAccount
        else { throw Failure.unsupportedAccount }
        return account
    }

    private func send(
        _ endpoint: Endpoint, method: String = "GET", query: [URLQueryItem] = [],
        body: Data? = nil, token: String? = nil
    ) async throws -> (data: Data, status: Int) {
        var destination = URLComponents()
        destination.scheme = "https"
        destination.host = host
        destination.path = endpoint.rawValue
        if !query.isEmpty { destination.queryItems = query }
        guard let url = destination.url else { throw Failure.invalidHost }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if endpoint != .association {
            var authorization = "MediaBrowser Client=\"Password Repair\", Device=\"Mac\", "
            authorization += "DeviceId=\"\(deviceID.uuidString)\", Version=\"0.1.0\""
            if let token { authorization += ", Token=\"\(token)\"" }
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }

        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == url,
                !(300..<400).contains(http.statusCode)
            else { throw Failure.invalidResponse }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 128 * 1024 else { throw Failure.invalidResponse }
                data.append(byte)
            }
            return (data, http.statusCode)
        } catch let failure as Failure {
            throw failure
        } catch {
            try Task.checkCancellation()
            throw Failure.connectionFailed
        }
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        guard let value = try? JSONDecoder().decode(type, from: data) else {
            throw Failure.invalidResponse
        }
        return value
    }

    private static func isHex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count
            && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
