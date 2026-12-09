import Darwin
import Dispatch
import Foundation
import LocalAuthentication
import Security
import UIKit

@main
enum PasswordRepairCommand {
    private enum Command: String {
        case status, rotate, resume, recover, discard
    }

    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.isEmpty || arguments == ["--help"] || arguments == ["-h"] {
            Terminal.write(
                """
                Usage: password-repair <command>

                status    Check site setup and pending recovery.
                rotate    Change one password on the linked Jellyfin site.
                resume    Verify or request the Apple Passwords save.
                recover   Show the recovery password after Mac authentication.
                discard   Remove the recovery copy.
                """)
            return
        }
        guard arguments.count == 1, let command = Command(rawValue: arguments[0]) else {
            Terminal.error("Unknown command. Run password-repair --help.")
            exit(2)
        }

        let site = LinkedSite()
        if LinkedSite.applicationID == nil {
            if command == .status {
                Terminal.write("No linked Jellyfin site is available.")
                return
            }
            Terminal.error("This command needs a signed build.")
            exit(1)
        }
        if command == .rotate && site == nil {
            Terminal.error("No linked Jellyfin site is available.")
            exit(1)
        }
        if command != .status && !Terminal.isInteractive {
            Terminal.error("Run this command in an interactive terminal.")
            exit(1)
        }

        let runner = Runner(site: site)
        switch command {
        case .status, .discard:
            Task { exit(await runner.run(command)) }
            dispatchMain()
        case .rotate, .resume, .recover:
            ApplePromptHost.run { await runner.run(command) }
        }
    }

    @MainActor
    private struct Runner {
        let site: LinkedSite?
        private let store = RotationStore()

        func run(_ command: Command) async -> Int32 {
            let pending: PendingChange?
            do {
                try await store.acquire()
                pending = try await store.load()
            } catch {
                Terminal.error("Could not read recovery. Wait for any active command to finish.")
                return 1
            }

            do {
                switch command {
                case .status:
                    if let pending {
                        showStatus(of: pending)
                    } else if let site {
                        Terminal.write("Linked site: \(site.host)")
                        Terminal.write("No password change needs recovery.")
                    } else {
                        Terminal.write("No linked Jellyfin site is available.")
                    }
                case .rotate:
                    if let pending {
                        showStatus(of: pending)
                        return 1
                    }
                    guard let site else {
                        throw Failure("No linked Jellyfin site is available.")
                    }
                    let change = try await rotate(on: site)
                    Terminal.write("Jellyfin accepted the password change.")
                    try await saveAndVerify(change, on: site, requestSave: true)
                case .resume:
                    let change = try requirePending(pending)
                    guard change.siteConfirmed, let site, change.host == site.host else {
                        showStatus(of: change)
                        return 1
                    }
                    showAccount(change)
                    let requestSave = try await Terminal.read(
                        "Request the Apple Passwords save? [y/N] ")
                    try await saveAndVerify(change, on: site, requestSave: requestSave == "y")
                case .recover:
                    try await recover(try requirePending(pending))
                case .discard:
                    let change = try requirePending(pending)
                    showAccount(change)
                    Terminal.write("Make sure you saved a working password.")
                    guard
                        try await Terminal.read("Type remove to delete the recovery copy: ")
                            == "remove"
                    else { throw Failure("Canceled. The recovery copy is still on this Mac.") }
                    try await store.remove(id: change.id)
                    Terminal.write("Removed the recovery copy.")
                }
                return 0
            } catch let error as Failure {
                Terminal.error(error.message)
            } catch let error as JellyfinClient.Failure {
                Terminal.error(error.errorDescription ?? "Could not connect to Jellyfin.")
            } catch let error as Terminal.InputError {
                Terminal.error(error.errorDescription ?? "Could not read terminal input.")
            } catch {
                Terminal.error("Could not finish. Run password-repair status.")
            }
            return 1
        }

        private func rotate(on site: LinkedSite) async throws -> PendingChange {
            let client = try JellyfinClient(host: site.host)
            do {
                let change = try await changePassword(with: client, on: site)
                await client.endSession()
                return change
            } catch {
                await client.endSession()
                throw error
            }
        }

        private func changePassword(with client: JellyfinClient, on site: LinkedSite) async throws
            -> PendingChange
        {
            try await client.verifyAssociation(appID: site.appID)
            let challenge = try await client.startQuickConnect()
            Terminal.write("Enter this Quick Connect code in your signed-in Jellyfin app.")
            Terminal.write(challenge.code)
            let account = try await client.waitForApproval(challenge)

            Terminal.write("Account: \(account.username) at \(site.host)")
            Terminal.write("Other Jellyfin devices may need to sign in again.")
            Terminal.write("Check that Apple Passwords is your preferred password manager.")
            guard try await Terminal.read("Change the password for this saved login? [y/N] ") == "y"
            else { throw Failure("Canceled before the password change.") }
            let currentPassword = try await Terminal.readSecret("Current password: ")
            guard !currentPassword.isEmpty else { throw Failure("Enter the current password.") }

            try await client.verifyAssociation(appID: site.appID)
            var change = PendingChange(
                id: UUID(), host: site.host, accountID: account.id, username: account.username,
                replacement: try generateReplacement(), siteConfirmed: false)
            do {
                try await store.stage(change)
            } catch {
                throw Failure("Could not prepare recovery. The site password is unchanged.")
            }
            do {
                try await client.changePassword(
                    for: account, currentPassword: currentPassword, newPassword: change.replacement)
            } catch JellyfinClient.Failure.changeRejected {
                do {
                    try await store.remove(id: change.id)
                } catch {
                    throw Failure("Jellyfin rejected the change. Run password-repair status.")
                }
                throw JellyfinClient.Failure.changeRejected
            } catch {
                throw Failure("Jellyfin did not confirm the change. Run password-repair recover.")
            }
            do {
                _ = try await store.confirmSite(id: change.id)
                change.siteConfirmed = true
                return change
            } catch {
                throw Failure("Jellyfin accepted the change. Run password-repair status.")
            }
        }

        private func saveAndVerify(_ change: PendingChange, on site: LinkedSite, requestSave: Bool)
            async throws
        {
            do {
                try await JellyfinClient(host: site.host).verifyAssociation(appID: site.appID)
                if requestSave {
                    Terminal.write("Complete the save in the system prompt.")
                    try await ApplePromptHost.withAnchor { anchor in
                        try await ApplePasswords(anchor: anchor).requestSave(
                            username: change.username, password: change.replacement, site: site.url)
                    }
                }

                Terminal.write("Select the original login in the Apple Passwords prompt.")
                let matches = try await ApplePromptHost.withAnchor { anchor in
                    let credential = try await ApplePasswords(anchor: anchor).choose()
                    return credential.user == change.username
                        && credential.password == change.replacement
                }
                guard matches else {
                    throw Failure("The selected login did not match. Run password-repair resume.")
                }
                let confirmed = try await Terminal.read(
                    "Does the original Apple Passwords entry contain the new password? [y/N] ")
                guard confirmed == "y" else {
                    throw Failure("The save still needs verification. Run password-repair resume.")
                }
                try await store.remove(id: change.id)
                Terminal.write("Password changed and saved.")
            } catch let error as Failure {
                throw error
            } catch {
                throw Failure("The recovery copy is still on this Mac. Run password-repair resume.")
            }
        }

        private func recover(_ change: PendingChange) async throws {
            showAccount(change)
            do {
                let context = LAContext()
                guard
                    try await context.evaluatePolicy(
                        .deviceOwnerAuthentication, localizedReason: "Show the recovery password.")
                else { throw Failure("Mac authentication failed.") }
                try await ApplePromptHost.withAnchor { window in
                    guard let root = window.rootViewController else {
                        throw Failure("Could not open the recovery password.")
                    }
                    await withCheckedContinuation {
                        (continuation: CheckedContinuation<Void, Never>) in
                        let alert = UIAlertController(
                            title: "Recovery password", message: change.replacement,
                            preferredStyle: .alert)
                        var finished = false
                        @MainActor func finish() {
                            guard !finished else { return }
                            finished = true
                            alert.message = nil
                            continuation.resume()
                        }
                        alert.addAction(
                            UIAlertAction(title: "Close", style: .cancel) { _ in
                                finish()
                            })
                        root.present(alert, animated: false)
                        Task {
                            try? await Task.sleep(for: .seconds(20))
                            guard !finished else { return }
                            alert.dismiss(animated: false)
                            finish()
                        }
                    }
                }
            } catch {
                throw Failure("Could not show the recovery password. Try again on your Mac.")
            }
        }

        private func requirePending(_ change: PendingChange?) throws -> PendingChange {
            guard let change else { throw Failure("No password change needs recovery.") }
            return change
        }

        private func showAccount(_ change: PendingChange) {
            Terminal.write("Account: \(change.username) at \(change.host)")
        }

        private func showStatus(of change: PendingChange) {
            showAccount(change)
            if change.siteConfirmed, change.host == site?.host {
                Terminal.write("The Apple Passwords save needs verification.")
                Terminal.write("Run password-repair resume.")
            } else {
                Terminal.write("Check the password in Jellyfin before removing the recovery copy.")
                Terminal.write("Run password-repair recover.")
            }
        }
    }

    private struct Failure: Error {
        let message: String

        init(_ message: String) {
            self.message = message
        }
    }
}

private struct LinkedSite {
    let host: String
    let url: URL
    let appID: String

    static var applicationID: String? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return ["com.apple.application-identifier", "application-identifier"].lazy.compactMap {
            SecTaskCopyValueForEntitlement(task, $0 as CFString, nil) as? String
        }.first(where: { !$0.isEmpty })
    }

    init?() {
        guard
            let host = Bundle.main.object(forInfoDictionaryKey: "PasswordRepairPilotHost")
                as? String,
            host.contains("."),
            host.utf8.allSatisfy({
                (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
            }),
            let url = URL(string: "https://\(host)/"), url.host() == host,
            let task = SecTaskCreateFromSelf(nil),
            let domains = SecTaskCopyValueForEntitlement(
                task, "com.apple.developer.associated-domains" as CFString, nil) as? [String],
            domains == ["webcredentials:\(host)"],
            let appID = Self.applicationID
        else { return nil }
        self.host = host
        self.url = url
        self.appID = appID
    }
}
