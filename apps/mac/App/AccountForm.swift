import BrowserCore
import CoreImage.CIFilterBuiltins
import SwiftUI

/// What is asked for step by step: for a new account, to sign in, and before the account is changed.
@Observable final class AccountForm: Identifiable {
    enum Purpose { case create, signIn, forgot, password, startCodes, stopCodes, delete }
    /// The recovery code comes with `keep`, the email's code with `mail`, that of an app with `second`.
    enum Step { case first, second, keep, mail, setUp, done }

    var purpose: Purpose
    private(set) var step = Step.first
    var email = ""
    var password = ""
    var newPassword = ""
    var code = ""
    /// Typed, for a forgotten password.
    var oldRecovery = ""
    private(set) var recovery = ""
    var hasKept = false
    private(set) var secret: CodesSecret?
    private(set) var isWorking = false
    private(set) var problem: SyncError?
    @ObservationIgnored private let syncer: Syncer

    init(_ purpose: Purpose, _ syncer: Syncer) {
        (self.purpose, self.syncer) = (purpose, syncer)
        email = syncer.email ?? syncer.lost
    }

    static let shortest = Int(shortestPassword())
    private var isAddress: Bool { email.trimmingCharacters(in: .whitespaces).wholeMatch(of: /[^\s@]+@[^\s@]+\.[^\s@]+/) != nil }
    var canGoOn: Bool {
        switch (purpose, step) {
        case _ where isWorking: false
        case (.create, .first): isAddress && password.count >= Self.shortest
        case (.signIn, .first): isAddress && !password.isEmpty
        case (.forgot, .first): isAddress && !oldRecovery.isEmpty && newPassword.count >= Self.shortest
        case (.password, .first): !password.isEmpty && newPassword.count >= Self.shortest
        case (_, .first): !password.isEmpty
        case (_, .keep): hasKept
        case (_, .second), (_, .mail), (_, .setUp): code.count { $0.isNumber } >= 6
        case (_, .done): true
        }
    }

    func forgot() { (purpose, password, problem) = (.forgot, "", nil) }

    func next() async {
        guard canGoOn, step != .done else { return }
        (isWorking, problem) = (true, nil)
        defer { isWorking = false }
        do throws(SyncError) {
            step = try await after(step)
            code = ""
        } catch {
            problem = error
            // It is only known to be wrong once the new one was kept.
            if purpose == .forgot { step = .first }
        }
    }

    private func after(_ step: Step) async throws(SyncError) -> Step {
        let (email, password, new, code) = (email, password, newPassword, code)
        switch (purpose, step) {
        case (.create, .first):
            try await syncer.ask { try $0.sendCode(email: email) }
            recovery = newRecoveryCode()
            return .keep
        case (.create, .keep): return .mail
        case (.create, _): try await syncer.signUp(code, password, recovery)
        case (.signIn, .first): if try await !syncer.signIn(email, password) { return .second }
        case (.signIn, _): try await syncer.second(code)
        case (.forgot, .first):
            recovery = newRecoveryCode()
            return .keep
        case (.forgot, _): try await syncer.recover(email, oldRecovery, new, next: recovery)
        case (_, .first):
            if try await syncer.ask({ try $0.prove(password: password) }) { return .second }
            return try await change()
        case (_, .second):
            try await syncer.ask { try $0.proveSecond(code: code) }
            return try await change()
        case (_, .setUp):
            guard let secret else { return .first }
            try await syncer.ask { try $0.startCodes(secret: secret, code: code) }
        default: break
        }
        return .done
    }
    /// The user has shown who it is.
    private func change() async throws(SyncError) -> Step {
        let new = newPassword
        switch purpose {
        case .password: try await syncer.ask { try $0.changePassword(password: new) }
        case .stopCodes: try await syncer.ask { try $0.stopCodes() }
        case .delete: try await syncer.delete()
        default:
            secret = try await syncer.ask { try $0.newCodes() }
            return .setUp
        }
        return .done
    }

    /// For an app that shows codes.
    var link: String {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""
        var link = URLComponents()
        (link.scheme, link.host, link.path) = ("otpauth", "totp", "/\(name):\(email)")
        link.queryItems = [URLQueryItem(name: "secret", value: secret?.secret), URLQueryItem(name: "issuer", value: name)]
        return link.string ?? ""
    }
}

extension SyncError {
    var message: LocalizedStringKey {
        switch self {
        case .Offline: "The server can’t be reached."
        case .Wrong: "That isn’t right. Check what you typed."
        case .WeakPassword: "The password is too short."
        case .SignedOut: "This Mac is no longer signed in."
        case .Prove: "That took too long. Type your password again."
        case .Slow: "Too many tries. Wait 15 minutes."
        case .Full: "Your account is full. Older things stay on this Mac."
        case .Closed: "New accounts can’t be made at the moment."
        case .Tampered: "What the server has doesn’t match what your devices have sent. Nothing was changed on this Mac."
        case .Broken: "Something went wrong. Try again later."
        }
    }
}

struct AccountView: View {
    @Bindable var form: AccountForm
    let close: () -> Void
    private enum Field { case email, password, new, code, recovery }
    @FocusState private var field: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title3.weight(.semibold))
                if let explanation { Text(explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            fields
            if let problem = form.problem {
                Label(problem.message, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if form.purpose == .signIn, form.step == .first { Button("Forgot Password…") { form.forgot() }.buttonStyle(.link) }
                Spacer()
                if form.isWorking { ProgressView().controlSize(.small) }
                if form.step != .done { Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction) }
                Button(button, role: isLast && form.purpose == .delete ? .destructive : nil) { next() }.keyboardShortcut(.defaultAction).disabled(!form.canGoOn)
            }
        }
        .padding(24)
        .frame(width: 440)
        .onAppear { focus() }
        .onChange(of: form.step) { focus() }
        .onChange(of: form.purpose) { focus() }
    }

    private func next() {
        if form.step == .done { return close() }
        Task {
            await form.next()
            // Nothing more to say.
            if form.step == .done, form.purpose != .create, form.purpose != .startCodes { close() }
        }
    }
    private func focus() {
        field = switch form.step {
        case .first: form.purpose == .create || form.purpose == .forgot || form.email.isEmpty ? .email : .password
        case .second, .mail, .setUp: .code
        default: nil
        }
    }

    // MARK: Words

    private var isLast: Bool { form.step == .second || form.step == .first && form.purpose == .delete }
    private var title: LocalizedStringKey {
        switch (form.purpose, form.step) {
        case (.create, .done): "Your account is ready"
        case (.startCodes, .done): "Codes are on"
        case (_, .keep): "Keep your recovery code"
        case (_, .mail): "Look into your email"
        case (_, .second): "Code from your app"
        case (_, .setUp): "Add it to your app"
        case (.create, _): "Create an account"
        case (.signIn, _): "Sign in"
        case (.forgot, _): "Set a new password"
        case (.password, _): "Change your password"
        case (.startCodes, _), (.stopCodes, _): "Is it you?"
        case (.delete, _): "Delete your account?"
        }
    }
    private var explanation: LocalizedStringKey? {
        switch (form.purpose, form.step) {
        case (.create, .done): "Sign in on your other Macs with the same email address and password."
        case (.startCodes, .done): "From now on, signing in needs your password and a code. If you lose your phone, the recovery code works too."
        case (_, .keep): "It is the only way back into your account if you forget your password. Write it down, or put it into a password manager."
        case (_, .mail): "A code is on its way to \(form.email). If you have an account already, the email says so."
        case (_, .second): "Type the code that your app shows for this account."
        case (_, .setUp): "Scan this with an app that shows codes, such as a password manager on your phone. Then type the code it shows."
        case (.create, _): "Your password also locks what you sync. With a good one nobody else can read it, not even whoever runs the server."
        case (.signIn, _): nil
        case (.forgot, _): "You need the recovery code from when you made the account. Your other Macs will have to sign in again."
        case (.password, _): "Your other Macs will have to sign in again."
        case (.startCodes, _), (.stopCodes, _): "Type your password to go on."
        case (.delete, _): "Everything on the server is deleted, and your other Macs stop syncing. What is on your Macs stays there."
        }
    }
    private var button: LocalizedStringKey {
        switch (form.purpose, form.step) {
        case (_, .done): "Done"
        case (.create, .mail): "Create Account"
        case (.signIn, _): "Sign In"
        case (.forgot, .keep): "Set Password"
        case (.password, _): "Change Password"
        case (.startCodes, .setUp): "Turn On"
        case (.stopCodes, .second): "Turn Off"
        case (.delete, _): "Delete Account"
        default: "Next"
        }
    }

    // MARK: Fields

    @ViewBuilder private var fields: some View {
        switch form.step {
        case .first:
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 10) {
                if [.create, .signIn, .forgot].contains(form.purpose) {
                    row("Email:") { TextField("Email:", text: $form.email).textContentType(.username).focused($field, equals: .email) }
                }
                if form.purpose == .forgot {
                    row("Recovery code:") { TextField("Recovery code:", text: $form.oldRecovery).font(.body.monospaced()).focused($field, equals: .recovery) }
                } else {
                    row("Password:") { SecureField("Password:", text: $form.password).textContentType(form.purpose == .create ? .newPassword : .password).focused($field, equals: .password) }
                }
                if [.password, .forgot].contains(form.purpose) {
                    row("New password:") { SecureField("New password:", text: $form.newPassword).textContentType(.newPassword).focused($field, equals: .new) }
                }
                if [.create, .password, .forgot].contains(form.purpose) {
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        Text("At least \(AccountForm.shortest) characters. A few words in a row are good.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .second, .mail:
            TextField("Code", text: $form.code).textContentType(.oneTimeCode).font(.title3.monospacedDigit()).multilineTextAlignment(.center).frame(width: 160)
                .focused($field, equals: .code).frame(maxWidth: .infinity)
        case .keep:
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: form.recovery.split(separator: "-").chunks(of: 5).map { $0.joined(separator: "-") }.joined(separator: "\n"))
                    .font(.title3.monospaced()).textSelection(.enabled).lineSpacing(4).fixedSize().frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                    .accessibilityLabel("Recovery code").accessibilityValue(form.recovery)
                HStack {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(form.recovery, forType: .string)
                    }
                    Button("Save…") { save() }
                }
                Toggle("If I lose my password and this code, nobody can bring my data back.", isOn: $form.hasKept).toggleStyle(.checkbox).fixedSize(horizontal: false, vertical: true)
            }
        case .setUp:
            VStack(spacing: 12) {
                if let image = Self.square(form.link) {
                    Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: 160, height: 160).padding(10).background(.white, in: .rect(cornerRadius: 8))
                }
                Text(verbatim: form.secret?.secret ?? "").font(.callout.monospaced()).textSelection(.enabled).foregroundStyle(.secondary).multilineTextAlignment(.center)
                TextField("Code", text: $form.code).font(.title3.monospacedDigit()).multilineTextAlignment(.center).frame(width: 160).focused($field, equals: .code)
            }
            .frame(maxWidth: .infinity)
        case .done: EmptyView()
        }
    }
    private func row(_ name: LocalizedStringKey, @ViewBuilder _ field: () -> some View) -> some View {
        GridRow {
            Text(name).gridColumnAlignment(.trailing).accessibilityHidden(true)
            field().labelsHidden().textFieldStyle(.roundedBorder)
        }
    }
    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(localized: "Recovery Code") + ".txt"
        let text = "\(form.email)\n\n\(form.recovery)\n"
        outsideOfTasks {
            guard panel.runModal() == .OK, let url = panel.url else { return }
            if (try? text.write(to: url, atomically: true, encoding: .utf8)) == nil { NSSound.beep() }
        }
    }
    private static func square(_ text: String) -> CGImage? {
        let code = CIFilter.qrCodeGenerator()
        code.message = Data(text.utf8)
        return code.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}

private extension Array {
    func chunks(of size: Int) -> [ArraySlice<Element>] { stride(from: 0, to: count, by: size).map { self[$0..<Swift.min($0 + size, count)] } }
}
