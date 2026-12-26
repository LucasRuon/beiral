import SwiftUI

/// New conversation: recipient (contact name, phone number, or email) and first message.
struct ComposeView: View {
    @ObservedObject private var store = MessagesStore.shared
    @ObservedObject private var contacts = ContactNames.shared
    private enum Field { case to, text }
    @FocusState private var focus: Field?

    private var handle: String? { Recipient.resolve(store.composeTo, in: store.chats + store.archive) }
    private var existing: ChatSummary? { handle.flatMap { Recipient.existingChat($0, in: store.chats + store.archive) } }
    private var canSend: Bool {
        handle != nil && !store.composeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.sending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("To:").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Name, phone with area code or email", text: $store.composeTo)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .focused($focus, equals: .to)
                    .onSubmit { if handle != nil { focus = .text } }
                // Only matters for a number without a conversation: an existing conversation already has its service.
                if handle?.contains("@") == false, existing == nil {
                    Picker("", selection: $store.composeService) {
                        ForEach(SendService.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).controlSize(.mini).fixedSize()
                }
            }
            .padding(.horizontal, 10).frame(height: 26)
            .background(.white.opacity(0.1), in: Capsule())

            // The VStack reserves space even without suggestions: the message field stays at the bottom.
            VStack(alignment: .leading, spacing: 0) { suggestions }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let e = store.sendError, e.chat == nil { SendErrorText(e.text) }
            HStack(spacing: 6) {
                TextField("Message…", text: $store.composeText)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .focused($focus, equals: .text)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(.white.opacity(0.1), in: Capsule())
                    .onSubmit { store.sendNew() }
                RoundButton(symbol: store.sending ? "ellipsis" : "arrow.up", color: .blue, help: String(localized: "Send")) { store.sendNew() }
                    .disabled(!canSend)
                    .opacity(canSend ? 1 : 0.4)
            }
        }
        .onAppear { contacts.refreshStatus() }
    }

    /// Contacts (with permission), falling back to people with existing conversations.
    private var matches: [(name: String, handle: String)] {
        let q = store.composeTo
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        var out = contacts.search(q)
        for chat in store.chats + store.archive where out.count < 6 && !chat.isGroup {
            let name = store.displayName(for: chat) ?? chat.identifier
            guard ContactIndex.matches(q, name: name, handle: chat.identifier),
                  !out.contains(where: { PhoneNumber($0.handle) == PhoneNumber(chat.identifier) && $0.name == name }),
                  !out.contains(where: { $0.handle == chat.identifier }) else { continue }
            out.append((name, chat.identifier))
        }
        return out
    }

    @ViewBuilder private var suggestions: some View {
        let found = matches.filter { $0.handle != store.composeTo }
        if !found.isEmpty {
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(found, id: \.handle) { m in
                        Button {
                            store.composeTo = m.handle
                            focus = .text
                        } label: {
                            HStack {
                                Text(m.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(MessagesStore.formatted(m.handle)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.never)
        } else if let handle {
            let name = store.displayName(handle: handle)
            Text(existing != nil ? "Goes to the existing conversation with \(name)." : "New conversation with \(name).")
                .font(.system(size: 10.5)).foregroundStyle(.secondary).padding(.horizontal, 10)
        } else if !store.composeTo.isEmpty {
            Text(Recipient.normalize(store.composeTo) != nil
                 ? "A short number only works for an existing conversation."
                 : "Type the number with area code (or +country code) or the iMessage email.")
                .font(.system(size: 10.5)).foregroundStyle(.secondary).padding(.horizontal, 10)
        }
    }
}
