# Password Repair

Product and engineering specification. 9 December 2026.

This repository contains an unlinked prototype. The unsigned build runs the CLI. The signed Apple Passwords and Jellyfin flow still needs an end-to-end test on a linked site.

## Product

Password Repair is a free Mac command-line tool for changing weak, reused, or compromised website passwords. Run it from Terminal and approve the change to an existing login. Password Repair generates the replacement on the Mac, changes it on the site, and verifies the save in the original Apple Passwords entry. Apple Passwords is required for the first release. 1Password is a follow-up integration.

Password managers already tell users which passwords need attention. The user still has to make the change on each site and save the right password to the right account. That work takes time. A missed save can also lock the user out. [1Password Watchtower](https://support.1password.com/watchtower/) [Apple Passwords security recommendations](https://support.apple.com/guide/security-pdf/password-security-recommendations-sec7f0432063/web)

The first users already save their logins in Apple Passwords and have a list to fix. Changes start when users choose to fix an account. A reported leak or a reused password is a reason to change it. Routine expiry is outside this workflow. [NIST password guidance](https://pages.nist.gov/800-63-4/sp800-63b/authenticators/)

## User requirements

- **Simple setup.** Install the tool and run one command. The tool developer and site operator set up the site association. The user needs only their existing account and Apple Passwords. A site can still ask the user to confirm a sensitive action through an app they already use.
- **Keep the current vault.** Save the replacement in the same Apple Passwords login, including for users who sync through iCloud Keychain. Before release, prove the app can select and update an existing entry through an Apple-supported interface. 1Password and other managers follow the same change and recovery requirements when added.
- **Stay on the Mac.** Generate and process passwords locally. A password goes to its verified site and the selected manager. The manager may sync it under the user's existing settings. The app sends no password, page content, or login list to a Password Repair server or an AI service.
- **Work from Terminal.** Run the site operations through approved headless integrations. The pilot uses the site API directly. The tool opens zero browser windows and requires zero browser extensions. macOS can open its own password prompts.
- **Complete the actual change.** Change the account on the site and confirm the vault save. Report unsupported sites and incomplete changes. A change to the vault alone cannot count as a repair.
- **Make a batch easy.** Review selected logins once and approve the list. Each site still decides what approval it needs. Keep each result separate, so the user can stop or recover one account without losing the others.

## User flow

1. Run `password-repair status` to check the linked site and any pending recovery. Resolve a pending change before you start another one.
2. Run `password-repair rotate`. Approve the Quick Connect code in a signed-in Jellyfin app. Confirm the site and account that Terminal shows. Confirm that Apple Passwords is the preferred manager and that it contains the original login.
3. Enter the current password at the hidden terminal prompt. The CLI sends it only to the verified Jellyfin host and account. The Apple picker supplies no origin or manager ID, so the pilot uses it only to verify the new password.
4. Complete the system save prompt. Select the original Apple Passwords entry in the system picker. Confirm in Terminal that the original entry contains the new password. The CLI reports success after it checks the selected password and clears its recovery copy.
5. Run `password-repair resume` if the site change succeeded and the Apple save needs verification. Use `password-repair recover` to show the recovery password after Mac authentication. Use `password-repair discard` only after you confirm that you have a working password saved.

The setup target is one install and no per-site configuration by the user. Count native approvals in the clean-install test. For later batches, list eligible accounts and their known alerts and effects. Ask for approval once. Honor each site's approvals and keep a separate result for each account.

### Password alerts

- Apple Passwords shows alerts under **Security**. No supported alert feed was found for a third-party Mac app. For the first release, the user can pick a supported login they saw flagged there. Show a provider's alerts in Password Repair only after verifying access to that feed. A whole-vault Apple Passwords scan and an imported Apple alert list need separate support. [Apple Passwords alerts](https://support.apple.com/en-gb/guide/passwords/mchl506a0d14/3.0/mac/27)
- A later manager integration can offer **Check selected vaults** if its supported interface provides scoped access. Ask for approval before the check reads password fields. Limit reads to the selected vaults and discard temporary comparisons when the check ends or the vault locks. The documented 1Password item interface does not establish a Watchtower alert feed. [1Password item interface](https://www.1password.dev/sdks/manage-items)
- Display **Compromised** only from a provider alert or an approved local breach check with a documented data source. Use **Not checked** for an unknown status. Check reuse among the selected vaults and identify that scope. A risk label and site support are separate facts.

## Manager support

| Manager | Documented access | Release treatment |
| --- | --- | --- |
| Apple Passwords | Apple documents password selection through Authentication Services. Its newer save method is available to Mac Catalyst from 26.2. It requires a linked website or a browser entitlement. Apple sends the request to the system's preferred manager and gives the app no save receipt. [Password selection](https://developer.apple.com/documentation/authenticationservices/asauthorizationpasswordprovider.md) [Save availability](https://developer.apple.com/documentation/authenticationservices/ascredentialdatamanager/save%28password%3Afor%3Atitle%3Aanchor%3A%29.md) [Save result](https://developer.apple.com/documentation/authenticationservices/ascredentialdatamanager.md) | Required for release. Test a signed Catalyst build with a cooperating site, an existing Apple Passwords entry, and the system approval flow. Verify the replacement in that same entry. Each additional site needs proven Apple access and a site-approved change. |
| 1Password | The SDK supports desktop authorization and item updates. Updating an item reads its decrypted contents into the local process. The manager can authorize access to the account. Password Repair limits its operations to items the user approves or to vaults in a separately approved local check. [Desktop authorization](https://www.1password.dev/sdks) [Item updates](https://www.1password.dev/sdks/manage-items#update-an-item) | Follow-up. Save to the original vault and item ID. Preserve passkeys and other item data. Confirm that the signed build connects and preserves edits made on another device. [SDK release notes](https://releases.1password.com/developers/sdks/0.2.1/) |
| Google Password Manager | Chrome has a first-party change feature for some sites. No documented public interface was found for a standalone app to read its alerts and update an existing saved login. [Chrome feature](https://www.google.com/chrome/features/automated-password-change/) | Candidate for a supported connector if Google exposes one. |
| Bitwarden | Its CLI documents item edits in an unlocked session. Field and passkey preservation, approval, and packaging need a separate test. [Bitwarden CLI](https://bitwarden.com/help/cli/) | Later candidate. Reuse the same selection, confirmation, and recovery flow. |

### Apple Passwords proof

Use Mac Catalyst for the first signed build. Run the CLI executable inside the Catalyst bundle. The bundle carries the signing profile and hosts the Apple prompts. The password save method type-checked for the Catalyst target with the Mac SDK 26.5. The native macOS target rejected it as unavailable. Apple ships an older native save symbol, `SecAddSharedWebCredential`. The published Security source that matches this SDK returns `errSecUnimplemented` on Mac for that operation. Use the newer Catalyst method for the proof. [Apple save availability](https://developer.apple.com/documentation/authenticationservices/ascredentialdatamanager/save%28password%3Afor%3Atitle%3Aanchor%3A%29.md) [Apple Security source for SDK 26.5](https://github.com/apple-oss-distributions/Security/blob/Security-61901.120.67/OSX/sec/Security/SecSharedCredential.c#L42-L56)

1. Register the signed app with one cooperating HTTPS host. Its operator publishes an Apple App Site Association file for that app's `webcredentials` service. The app declares the matching domain. Verify the intended release signature and profile on a clean Mac without Developer Mode. The user does no site configuration. [Associated Domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains) [Mac provisioning profiles](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)
2. Start with a login already saved in Apple Passwords for that host. Verify Apple Passwords is the source and intended destination. Confirm the approved Jellyfin account before entering its current password. The Apple picker supplies a username and password. Use it for readback after the change. Test a second account and a second enabled manager. Check that a wrong account cannot complete the repair and that an unverified Apple save keeps recovery available. [Apple password credential](https://developer.apple.com/documentation/authenticationservices/aspasswordcredential.md)
3. First prove save and readback on a real controlled entry. Then perform the actual approved site change. Ask the system to save the replacement for the same host and account. A successful API call confirms well-formed parameters. Verify the new value through an approved selection and inspect the original item in Apple Passwords during the pilot. Confirm the same entry retained its other data and the save created no duplicate. [Apple save result](https://developer.apple.com/documentation/authenticationservices/ascredentialdatamanager.md)
4. Test cancellation, a different preferred manager, and a removed or edited entry. Apple selection and save do not expose a documented stable item ID or revision to this app. Use the exact verified host and account. If the original entry or the destination manager cannot be confirmed, leave the operation in recovery. Use a fresh sign-in to prove the saved value works.

The documented route needs cooperation for each website. An Apple-wide connection would need a supported Apple interface that grants the required access to a password repair app. The public default-browser entitlement guide covers iOS and iPadOS browsers. The separate macOS browser entitlement is for passkeys and security keys. Credential Exchange transfers credentials between apps without a documented update contract for the same existing Apple Passwords item. Apple's native **Edit** and **Save** flow is available as recovery. [Default-browser entitlement](https://developer.apple.com/documentation/xcode/preparing-your-app-to-be-the-default-browser) [macOS passkey entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.web-browser.public-key-credential) [Credential Exchange](https://developer.apple.com/documentation/authenticationservices/ascredentialimportmanager) [Apple Passwords edit](https://support.apple.com/en-gb/105115)

## Site support

The vault authorizes access to a saved login. The site authorizes the password change. To mark a login eligible, the app must have a supported way to do both for the same account.

- Each site integration needs a documented change operation for the authorized user, an exact account match, known approval requirements, and a result the app can verify. Obtain the account identity from the site and compare it with the selected entry. If two accounts match or the vault item is stale, ask the user to resolve it before changing anything.
- Bind each approved action to the selected vault item, site account, and trusted origin. Use HTTPS to the approved destination. Reject a mismatch, an unapproved redirect, or an authentication session for someone else. Use the site's existing session or the site's own approval flow. A saved password does not give the app permission to start an arbitrary sign-in.
- Support challenges through the site's approved flow. Stop that item when the site requires a step the app cannot complete. Resume only with valid approval. Treat passkey-only and single sign-on accounts as ineligible for a site password change.
- A site's password-change link locates a page. It gives no authority to change the password. A provider that needs a new per-site API key, a new browser tab, or a remote browser fails the normal setup requirement. [W3C password-change URL](https://www.w3.org/TR/change-password-url/)

### First integration to prove

**Apple Passwords and Jellyfin** are the first pilot. Use an owned HTTPS Jellyfin host whose operator can publish the Apple site association. Start with a real, non-admin user whose login is already in Apple Passwords for that host. Jellyfin Quick Connect lets the user approve a temporary connection from an existing signed-in native client. It is enabled by default on Jellyfin servers, though an operator can turn it off. The app uses Apple's native approval and the Jellyfin confirmation. [Jellyfin Quick Connect](https://jellyfin.org/docs/general/server/quick-connect/) [Jellyfin authentication guide](https://kotlin-sdk.jellyfin.org/guide/authentication.html)

The app checks that the Jellyfin session belongs to the exact selected account. With the user's approval, it sends the account ID and current password through the official password-change operation. Test the Apple save and verification after the site change. Jellyfin may sign out other sessions after a change. Show that in the preview. Verify a new sign-in from the existing Jellyfin app in the pilot. [Jellyfin password operation](https://typescript-sdk.jellyfin.org/classes/generated-client.UserApi.html#updateuserpassword) [Jellyfin 12.4 server source](https://github.com/jellyfin/jellyfin/blob/v12.4/Jellyfin.Api/Controllers/UserController.cs)

Jellyfin uses a short-lived secret in the HTTPS query for Quick Connect polling. In the pilot, check that the server and reverse proxy omit the secret from access logs. Check that they omit password request bodies and authorization headers. [Jellyfin Quick Connect source](https://github.com/jellyfin/jellyfin/blob/v12.4/Jellyfin.Api/Controllers/QuickConnectController.cs#L67-L80)

| Candidate | What still needs proof |
| --- | --- |
| Jellyfin | First clean-install proof on the linked HTTPS host. Match the site and account, change and save one real password in Apple Passwords, and recover after an interrupted save. Test a signed-in native client and a supported server version. |
| Zoom | The API has a password-change scope and account restrictions. Prove eligibility for a user changing their own password and a supported approval flow that fits a local install. [Zoom user API](https://developers.zoom.us/docs/api/users/) [Zoom OAuth](https://developers.zoom.us/docs/integrations/oauth/) |
| AWS IAM | AWS documents self-service console password changes for permitted IAM users with an existing authorization. This could serve developer accounts. It does not establish consumer coverage. [AWS ChangePassword](https://docs.aws.amazon.com/IAM/latest/APIReference/API_ChangePassword.html) |
| Common consumer sites | GitHub and Google have documented account settings or first-party flows. A general local app's authority to perform a headless change remains unverified. Only add sites after a real test of a supported route. [GitHub account security](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/updating-your-github-access-credentials) [Google change password](https://support.google.com/accounts/answer/41078) |

The Jellyfin pilot can prove the complete workflow for one associated host. Consumer coverage requires other sites where both Apple Passwords access and the site change work. 1Password for Agents shows how a manager can approve sign-ins. Its published integration requires approved partners and a hosted browser. It handles sign-in and does not supply the site change or vault save. [1Password for Agents](https://support.1password.com/1password-for-agents/) [Security model](https://support.1password.com/1password-for-agents-security/)

## CLI design

- **Mac command.** Use Terminal for approval, input, and results. Use a Mac Catalyst bundle for Apple prompts and the protected recovery display. Launch with no main window. Start with a signed build on Apple silicon and Mac SDK 26.5. Verify the oldest supported macOS version on a clean install before stating a minimum. The user installs no additional runtime.
- **Vault access.** Read only the login selected in the system picker. On Apple Passwords, the site host and account identify the intended login. Require a supported way to verify the result in the original entry. If a later manager exposes stable IDs and revisions, use them to preserve identity and reject concurrent edits. Preserve notes, passkeys, and other existing data in every manager. [Apple password selection](https://developer.apple.com/documentation/authenticationservices/asauthorizationpasswordprovider) [1Password item updates](https://www.1password.dev/sdks/manage-items#update-an-item)
- **Site access.** Bundle reviewed integrations with the signed app. Each integration declares its supported accounts, required approval, allowed destinations, password rules, and what counts as success. Give it only the selected account and the time-limited authorization required for that action. Expire or close the site session after use when the provider supports that.
- **Password generation.** Use the Mac's secure random generator. Generate a separate password per account. Use 24 or more random characters by default and follow the provider's documented limits. Never truncate a generated password. If the app cannot produce a strong value under the site's rules, keep that login out of the batch.
- **Recovery storage.** Use the macOS data protection Keychain for a temporary copy of the replacement. Restrict it to this Mac and the signed app. Confirm it is accessible after relaunch before starting the pilot. This local recovery store is separate from Apple Passwords. [Keychain data protection](https://developer.apple.com/documentation/security/ksecusedataprotectionkeychain) [Keychain access](https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility)
- **Local data.** Keep a small record for pending changes. Store an operation ID, manager name, the verified site and account, and the current state. Store a vault item ID or opaque site receipt only when the provider supplies one. Treat account identifiers as private. Keep password values, session tokens, and recovery data out of ordinary files, logs, crash reports, shell arguments, the clipboard, and analytics. Use the temporary Keychain entry for the replacement. Hold session tokens and old passwords only as long as the approved operation needs them. Let the user remove completed history. Keep pending recovery available until the operation is resolved or the user discards it.
- **Network.** The app connects to the selected manager's supported service and the site's approved endpoints. Document every destination. Ship without analytics or a hosted automation service. Disable request and response body capture for operations that handle passwords. Verify this with a clean install and a real test account.

## Change and recovery

Run one account at a time in the first release. Lock the original login locally while it has a pending change. A batch has a separate record and result for each account.

1. Confirm the exact site account and original vault entry. Check the selected manager, the right to save, and the item version when the manager supplies one. If the user changes the selection or the authorization expires, recheck before submission.
2. Generate the replacement. Save it in the device-only Keychain and verify that the app can retrieve it. Record the operation and the impending submission before asking the site to change anything.
3. Make the approved site change once. Save definitive site evidence before updating the vault. If the app loses the connection while the request may have been accepted, keep the operation pending.
4. Request the replacement in the same entry. Preserve its other data. If the item changed since preview or the intended manager is uncertain, show the conflict and confirm the entry again before writing. Verify the saved value through a supported read or system selection. An accepted Apple save request does not prove that it completed.
5. Mark the change complete and remove the temporary Keychain copy. Make cleanup safe to repeat after a restart. The completed record contains an outcome, with no password value.

| Situation | What the user sees | What the app does |
| --- | --- | --- |
| Site or manager is ineligible | **Change unavailable** with the reason | Leave the site and vault as they are. |
| Site needs approval | **Approve in Jellyfin** or the provider's name | Wait for the provider. Stop the item on denial or expiry. Continue only on its confirmed approval. |
| Site rejects the change | **Password unchanged** | Leave the vault entry as it is. Remove the staged value after the site confirms it rejected the change. |
| Site result is uncertain | **Check site result** | Keep the replacement recoverable. Check a supported source of site status. Never automatically submit a second change or write an unconfirmed value to the vault. |
| Site changed, Apple save result is unconfirmed | **Verify in Apple Passwords** | Keep the replacement recoverable. Verify the original entry with the user. Treat a save request with no confirmed result as pending. |
| Site changed, vault save failed or conflicted | **Save in Apple Passwords** for the first release | Keep the replacement recoverable after restart. Recheck the original item. Retry only the save after access is restored and the conflict is resolved. Offer native manual save as recovery. |
| Site and vault both confirm | **Changed and saved** | Remove the recovery copy. Add **Sign-in verified** only after a separate successful sign-in. |

On restart, show pending accounts before starting new changes. Revoking access stops new work and leaves necessary recovery data on the Mac. If the account cannot be reconciled through approved interfaces, let the user recover the replacement locally after macOS reauthentication. Show it only on request. A user can discard a pending recovery copy after reviewing the account and explicitly accepting the loss of that copy.

## Acceptance tests

Use the installed app on a clean Mac and a real test account controlled by the tester. Record results with sensitive values hidden. A successful sign-in from an existing session is insufficient to verify a new password. Use a fresh sign-in in the service's native client for the pilot.

| Test | Pass condition |
| --- | --- |
| Install and select | Run the command from a signed bundle on a clean Mac. Approve an account with a login already saved in Apple Passwords. The flow needs zero exports, extensions, additional runtimes, or separate API credentials. |
| Save verification | Cancel Apple's save prompt or select a different manager. An accepted request alone leaves the task pending. Confirm that the intended existing entry contains the replacement with all other data preserved and no duplicate. |
| Preview | Display exact accounts and required approvals. Comparing state before and after shows zero remote changes and zero vault writes. |
| Real change | Confirm in the existing Jellyfin app. The server accepts a strong replacement. The same Apple Passwords entry retains its other fields, and a fresh sign-in accepts the saved replacement. No browser window opens. |
| Account binding | Selecting the wrong account, using an expired approval, or receiving a different site identity stops before the password change. Test two real test users on the same server. |
| Missing, read-only, or stale item | Show the reason before any site change. Once a site has changed, a lost vault permission preserves recovery. Confirm that a read-only, deleted, or moved item never silently redirects the save to another login. |
| Vault conflict | Edit the same item from another device during a pending change. Preserve the edit and stage the new password for an explicit save after resolving the conflict. |
| Crash and retry | Stop the app before submission, after submission, after site confirmation, and after the vault write. Restart at each boundary. Every run either proves completion or surfaces the correct recovery action. No unexpected second change occurs. |
| Incomplete site response | Interrupt the connection during a real test request. Show **Check site result** until the user or provider can verify what happened. A network error alone cannot imply rejection. |
| Mixed batch | Include eligible and ineligible logins. Keep each result accurate. Stop prevents further submissions. A denied approval does not change another account. |
| Privacy | Inspect the app's permitted network destinations and diagnostic output during a real change. Passwords and login lists stay out of logs, analytics, process arguments, ordinary files, and clipboard history. The temporary recovery value is absent after confirmed completion. |
| Unsupported path | A passkey-only account, an unsupported site, or an unverified manager appears with the reason when selected. The app cannot send a change for it. |

## Delivery and launch

1. **Prove Apple Passwords access and save.** Build a signed Catalyst app for a cooperating HTTPS domain. Select an existing Apple Passwords entry and verify that the supported system save updates it in place. Test a clean Mac, the release profile, and more than one available manager. If the save or the correct destination cannot be proved, keep the Apple release gate closed.
2. **Prove one complete repair.** Run the Apple Passwords and Jellyfin pilot on the linked host. Verify the site change, the same-entry save, and a fresh sign-in. Force an Apple save failure and recover it after restart. The user uses an existing native client to approve the site account.
3. **Prove the product flow.** Add eligible login selection, preview, batch selection, and per-account results. Test the setup on another clean Mac with a consenting Apple Passwords user. Record which of their current logins qualify. Add sites where operators can provide a supported Apple association, or use another approved Apple route if one becomes available.
4. **Release a free build.** Sign and notarize the macOS download. Publish exact tested sites, account types, managers, and versions. Keep the app free to use. An open-source release is the proposed distribution model. Review the license of each bundled component before publication. [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

Before a public demo, record one real change from a clean install. Show the terminal command, the site approval if required, the existing Apple Passwords entry after save, and the fresh sign-in. Hide account details and all secrets. Label a Jellyfin-only build as a pilot. The broader release needs verified Apple Passwords coverage for sites prospective users already use.

The first release requires a proven site change, in-place Apple Passwords save, and recovery path for existing logins. Publish exactly which sites pass. Claim batch repair across services after one test changes at least two supported accounts on different services in the same run. The app is free. An existing paid vault account keeps the manager's own terms.

### Measure success

- **Setup time.** Target a median of two minutes or less from first launch to a selected eligible login for pilot users with Apple Passwords set up. Measure on clean installs. Count all selection and permission steps.
- **Repair time.** Target a first completed change within three minutes of selecting an eligible login. Include any provider approval and the final vault confirmation. Compare with the same user's manual flow when practical.
- **Coverage and completion.** Count eligible logins out of all selected logins. Report completed, rejected, and unresolved changes among the eligible attempts. Publish the actual denominator. An unsupported site does not count as a failure to change an eligible login.
- **Recovery.** Each interruption test must leave a recoverable replacement whenever the site may have changed. Treat one unrecoverable test or a false success message as a release blocker.

Collect timing and outcomes during the consented pilot. Use only aggregated results for public claims.

## Existing products and decisions

- `pwrot` is a free CLI that changes passwords in a browser and describes a separate sign-in check. Use its preview and verification as product references. Its documented input and output use password CSV files. Password Repair connects to the existing manager. [pwrot](https://pypi.org/project/pwrot/)
- Dosel describes bulk password changes on Mac. Its policy says it sends site and page information to a hosted AI service. Its linked release was unavailable during the earlier check. [Dosel workflow](https://dosel.app/blog/welcome-to-the-password-app) [Dosel privacy policy](https://dosel.app/privacy) [Download page](https://www.dosel.app/download)
- Apple announced first-party password repair for Apple Passwords. Its macOS page still lists it as a future update. Chrome already offers automated changes for eligible compromised passwords on supported sites. Track both when judging whether cross-manager repair is useful. [Apple macOS](https://www.apple.com/os/macos/) [Chrome automated password change](https://www.google.com/chrome/features/automated-password-change/)
- The first open question is whether the signed Catalyst app can update the original Apple Passwords entry at runtime and verify the save. A working pilot then needs more cooperating sites, or a broader supported Apple interface. A supported Apple alert feed remains a separate question.
