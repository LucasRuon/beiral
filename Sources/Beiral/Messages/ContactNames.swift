import AppKit
import Contacts

/// Resolve telefone/e-mail para o nome do contato. Só funciona com a permissão de Contatos;
/// sem ela, a interface mostra o telefone ou e-mail como veio.
@MainActor
final class ContactNames: ObservableObject {
    static let shared = ContactNames()

    @Published private(set) var status = CNContactStore.authorizationStatus(for: .contacts)
    private var index = ContactIndex()
    private var photos = ContactPhotos()
    private var images: [String: NSImage] = [:]
    /// As fotos só são lidas com as Mensagens ligadas, que é quem as usa.
    private var withPhotos = false
    private var loading = false
    private let store = CNContactStore()     // vivo o tempo todo: é ele que recebe os avisos de mudança da agenda
    private var reloadAgain = false          // a agenda mudou durante uma leitura
    private var changeObserver: NSObjectProtocol?

    var isAuthorized: Bool { status == .authorized }

    private init() {
        if isAuthorized { reload() }
        // Contato criado, editado ou sincronizado: relê a agenda (sem isto o nome só mudava ao reabrir o app).
        changeObserver = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    /// Relê a permissão (pode ter mudado nos Ajustes do Sistema) e carrega os nomes se ela acabou de ser dada.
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

    /// Nome do contato, se houver.
    func name(for handle: String) -> String? { index.name(for: handle) }

    /// Foto do contato, se houver.
    func photo(for handle: String) -> NSImage? {
        if let hit = images[handle] { return hit }
        guard let name = index.name(for: handle), let data = photos.data(for: handle, name: name),
              let image = NSImage(data: data) else { return nil }
        images[handle] = image
        return image
    }

    func search(_ query: String) -> [(name: String, handle: String)] { index.search(query) }
}
