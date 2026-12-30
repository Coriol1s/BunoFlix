import Foundation
import NavigatorKit
import NuvioKit

extension NuvioStore {
    /// Nuvio mode's data, kept in its own folder. The account's session is
    /// kept with BunoFlix's other sign-ins, where plugins can't read it.
    static let shared = NuvioStore(
        folder: URL.applicationSupportDirectory.appending(path: "Nuvio", directoryHint: .isDirectory),
        vault: Vault(read: { BunoKeychain.read($0) }, write: { BunoKeychain.write($0, $1) })
    )
}
