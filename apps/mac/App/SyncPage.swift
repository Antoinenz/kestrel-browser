import BrowserCore
import SwiftUI

/// The account and what is synced. A page of the settings.
struct SyncPage: View {
    let syncer: Syncer
    @AppStorage("syncsBookmarks") private var bookmarks = true
    @AppStorage("syncsHistory") private var history = true
    @State private var form: AccountForm?
    @State private var info: AccountInfo?
    @State private var isLeaving = false

    var body: some View {
        Page {
            if let email = syncer.email { account(email) } else { signedOut }
        }
        .sheet(item: $form) { form in
            AccountView(form: form) {
                self.form = nil
                Task { await load() }
            }
        }
        .alert("Sign out?", isPresented: $isLeaving) {
            Button("Sign Out") { Task { await syncer.signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your bookmarks and history stay on this Mac and in your account.") }
        // Also after every sync, which another Mac may be new in.
        .task(id: syncer.last) { await load() }
        .task(id: syncer.email) { await load() }
    }

    @ViewBuilder private var signedOut: some View {
        Choices("Account:") {
            if syncer.problem == .SignedOut { Text("This Mac was signed out. Sign in again to go on.") }
            HStack {
                Button("Create Account…") { ask(.create) }
                Button("Sign In…") { ask(.signIn) }
            }
            Note("Keeps your profiles, bookmarks and history the same on all your Macs. They are locked with your password before they leave this Mac, so only your own Macs can read them.")
        }
    }

    @ViewBuilder private func account(_ email: String) -> some View {
        Choices("Account:") {
            Text(verbatim: email)
            state
            if syncer.problem == .Tampered { Button("Merge Again From the Start") { Task { await syncer.startOver() } } } else {
                Button("Sync Now") { Task { await syncer.sync() } }.disabled(syncer.isRunning)
            }
        }
        Choices("Sync:") {
            Toggle("Bookmarks", isOn: $bookmarks)
            Toggle("History", isOn: $history)
            Note("The last 90 days. Older pages stay on the Mac they are on.").padding(.leading, 20)
        }
        .onChange(of: [bookmarks, history]) { Task { await syncer.sync() } }
        Divider()
        Choices("Macs:") {
            ForEach(info?.devices ?? [], id: \.id) { device in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: device.name).lineLimit(1)
                        Text(device.isThis ? "This Mac" : "Last used \(Self.day(device.seen))").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !device.isThis {
                        Button("Sign Out") { Task { _ = try? await syncer.ask { try $0.removeDevice(id: device.id) }; await load() } }
                            .help("It keeps what it has, and gets nothing new.")
                    }
                }
                .frame(width: 330)
            }
            if info == nil { Text("…").foregroundStyle(.secondary) }
        }
        Choices("Security:") {
            HStack {
                Button("Change Password…") { ask(.password) }
                if let info { Button(info.hasCodes ? "Turn Off Codes…" : "Ask for a Code Too…") { ask(info.hasCodes ? .stopCodes : .startCodes) } }
            }
            HStack {
                Button("Sign Out…") { isLeaving = true }
                Button("Delete Account…") { ask(.delete) }
            }
        }
    }

    @ViewBuilder private var state: some View {
        if syncer.isRunning { Text("Syncing…").foregroundStyle(.secondary) } else if let problem = syncer.problem {
            Label(problem.message, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).frame(maxWidth: 330, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        } else if let last = syncer.last {
            TimelineView(.everyMinute) { _ in Text("Synced \(last.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary) }
        }
    }

    private func ask(_ purpose: AccountForm.Purpose) { form = AccountForm(purpose, syncer) }
    private func load() async { info = syncer.email == nil ? nil : try? await syncer.ask { try $0.info() } }
    private static func day(_ seconds: Int64) -> String {
        let day = Date(timeIntervalSince1970: Double(seconds)), today = Calendar.current.startOfDay(for: .now)
        return -day.timeIntervalSince(today) < 86_400 ? String(localized: "today") : day.formatted(date: .abbreviated, time: .omitted)
    }
}
