import AppKit
import Contacts

/// Resolves phone numbers/emails to contact names. Requires Contacts permission; otherwise, the interface shows the
/// original phone number or email.
@MainActor
final class ContactNames: ObservableObject {
    static let shared = ContactNames()

    @Published private(set) var status = CNContactStore.authorizationStatus(for: .contacts)
    private var index = ContactIndex()
    private var photos = ContactPhotos()
    private var images: [String: NSImage] = [:]
    /// Read photos only when Messages is enabled, since that is what uses them.
    private var withPhotos = false
    private var loading = false
    private let store = CNContactStore()     // kept alive throughout: receives address book change notifications
    private var reloadAgain = false          // address book changed during a read
    private var changeObserver: NSObjectProtocol?

    var isAuthorized: Bool { status == .authorized }

    private init() {
        if isAuthorized { reload() }
        // Contact created, edited, or synced: reload the address book (otherwise names update only after reopening the
        // app).
        changeObserver = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    /// Recheck permission (it may have changed in System Settings) and load names if it was just granted.
    func refreshStatus() {
        let now = CNContactStore.authorizationStatus(for: .contacts)
        guard now != status else { return }
        status = now
        if isAuthorized { reload() } else { index = ContactIndex(); photos = ContactPhotos(); images = [:] }
    }

    func syncPhotos() {
        if withPhotos != Preferences.messagesEnabled { reload() }
    }

    func request() {
        CNContactStore().requestAccess(for: .contacts) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.status = CNContactStore.authorizationStatus(for: .contacts)
                    if self?.isAuthorized == true { self?.reload() }
                }
            }
        }
    }

    func reload() {
        guard isAuthorized else { return }
        if loading { reloadAgain = true; return }
        loading = true
        let wantsPhotos = Preferences.messagesEnabled
        withPhotos = wantsPhotos
        nonisolated(unsafe) let store = self.store
        DispatchQueue.global(qos: .utility).async {
            var map = ContactIndex()
            var found = ContactPhotos()
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
                        CNContactPhoneNumbersKey, CNContactEmailAddressesKey]
                + (wantsPhotos ? [CNContactThumbnailImageDataKey] : []) as [CNKeyDescriptor]
            let req = CNContactFetchRequest(keysToFetch: keys)
            try? store.enumerateContacts(with: req) { c, _ in
                var name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                if name.isEmpty { name = c.nickname }
                if name.isEmpty { name = c.organizationName }
                guard !name.isEmpty else { return }
                let handles = c.phoneNumbers.map(\.value.stringValue) + c.emailAddresses.map { $0.value as String }
                for h in handles { map.add(h, name: name) }
                if wantsPhotos, let data = c.thumbnailImageData { found.add(data, name: name, handles: handles) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.objectWillChange.send()
                    self.index = self.isAuthorized ? map : ContactIndex()
                    self.photos = self.isAuthorized ? found : ContactPhotos()
                    self.images = [:]
                    self.loading = false
                    if self.reloadAgain { self.reloadAgain = false; self.reload() }
                }
            }
        }
    }

    /// Contact name, if available.
    func name(for handle: String) -> String? { index.name(for: handle) }

    /// Contact photo, if available.
    func photo(for handle: String) -> NSImage? {
        if let hit = images[handle] { return hit }
        guard let name = index.name(for: handle), let data = photos.data(for: handle, name: name),
              let image = NSImage(data: data) else { return nil }
        images[handle] = image
        return image
    }

    func search(_ query: String) -> [(name: String, handle: String)] { index.search(query) }
}
