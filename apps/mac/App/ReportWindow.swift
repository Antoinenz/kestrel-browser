import BrowserCore
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

/// Where a problem is described and sent. Everything that goes along can be read first, and most of it left out.
struct ReportView: View {
    @Bindable var report: Report
    let close: (_ isSent: Bool) -> Void
    @State private var state = Sending.writing
    @State var showsAll = false
    @FocusState private var isWriting: Bool

    private enum Sending: Equatable { case writing, sending, sent, failed(LocalizedStringKey) }

    var body: some View {
        Group { if state == .sent { thanks } else { form } }.frame(width: 600)
    }

    private var thanks: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green).accessibilityHidden(true)
            Text("Thank you").font(.title2.weight(.semibold))
            Text(report.email.isEmpty ? "The report has arrived." : "The report has arrived. If there is something to say about it, you get an email.")
                .foregroundStyle(.secondary)
            Button("Done") { close(true) }.keyboardShortcut(.defaultAction).padding(.top, 8)
        }
        .padding(40)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 20) {
            Page {
                Choices("What happened:") {
                    TextEditor(text: $report.what)
                        .font(.body).scrollContentBackground(.hidden).padding(.vertical, 6).padding(.horizontal, 2)
                        .frame(height: 110)
                        .background(alignment: .topLeading) {
                            if report.what.isEmpty {
                                Text("What did you do, and what happened instead of what you expected?").foregroundStyle(.tertiary).padding(.vertical, 6).padding(.horizontal, 7)
                            }
                        }
                        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
                        .focused($isWriting)
                        .alignmentGuide(.firstTextBaseline) { _ in 19 }
                }
                Choices("Pictures:") { pictures }
                Choices("Send along:") {
                    Toggle("The version of the app, and what Mac it runs on", isOn: $report.hasDetails)
                    Toggle("What you clicked last, without names or addresses", isOn: $report.hasTrail)
                    if let crash = report.crash { Toggle("The last crash, \(crash.time.formatted(.relative(presentation: .named)))", isOn: $report.hasCrash) }
                    if report.hasAnyExtensions { Toggle("Which extensions are on", isOn: $report.hasExtensions) }
                    Toggle("Errors from the log", isOn: $report.hasLog)
                    if report.hasLog { Note("Addresses are taken out, but other words from a site can be in it. Have a look below before you send it.").padding(.leading, 20) }
                }
                Choices("Your email:") {
                    TextField("Your email:", text: $report.email, prompt: Text("Optional")).labelsHidden().frame(width: 240)
                    Note("Only if you want an answer.")
                }
            }
            DisclosureGroup("Everything that is sent", isExpanded: $showsAll) {
                ScrollView {
                    Text(verbatim: report.text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: 170)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
                .padding(.top, 6)
            }
            HStack(alignment: .bottom, spacing: 16) {
                message.font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if state == .sending || report.isReading { ProgressView().controlSize(.small) }
                Button("Send") { send() }.keyboardShortcut(.defaultAction).disabled(report.isEmpty || report.isReading || state == .sending)
            }
        }
        .padding(.horizontal, 36).padding(.vertical, 24)
        .onDrop(of: [.image, .fileURL], isTargeted: nil) { take($0) }
        .onAppear { isWriting = true }
    }

    @ViewBuilder private var message: some View {
        if case .failed(let why) = state {
            VStack(alignment: .leading, spacing: 6) {
                Label(why, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                Button("Open an Issue on GitHub Instead…") { AppDelegate.shared?.openIssue() }.buttonStyle(.link)
            }
        } else {
            Text("Sealed on this Mac, so that only the maker of \(Report.name) can read it. It doesn’t say who you are, unless you do.").foregroundStyle(.secondary)
        }
    }

    // MARK: Pictures

    @ViewBuilder private var pictures: some View {
        if !report.shots.isEmpty {
            HStack(spacing: 8) { ForEach(report.shots) { ShotView(shot: $0) { [report] in report.remove($0) } } }
                .alignmentGuide(.firstTextBaseline) { _ in 14 }
        }
        if report.shots.count < Report.mostShots {
            Menu("Add a Picture") {
                Button("Of the Browser Window") { Task { if let image = await Self.browserWindow() { await report.add(image) } } }
                Button("From the Clipboard") { if let image = Self.image(on: .general) { add([image]) } }.disabled(Self.image(on: .general) == nil)
                Button("From a File…") { choose() }
            }
            .fixedSize()
        }
    }
    /// As it looks now, with the page in it. macOS lets every app have pictures of its own windows.
    static func browserWindow() async -> CGImage? {
        guard let window = AppDelegate.shared?.front?.window, let content = try? await SCShareableContent.currentProcess,
              let own = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { return nil }
        let c = SCStreamConfiguration()
        (c.width, c.height) = (Int(window.frame.width * window.backingScaleFactor), Int(window.frame.height * window.backingScaleFactor))
        (c.showsCursor, c.ignoreShadowsSingleWindow) = (false, true)
        return try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: own), configuration: c)
    }
    static func image(on board: NSPasteboard) -> CGImage? {
        (board.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    private func add(_ images: [CGImage]) { Task { for image in images { await report.add(image) } } }
    private func choose() {
        let panel = NSOpenPanel()
        (panel.allowedContentTypes, panel.allowsMultipleSelection) = ([.image], true)
        outsideOfTasks {
            guard panel.runModal() == .OK else { return }
            add(panel.urls.compactMap { (try? Data(contentsOf: $0)).flatMap(Picture.unpack) })
        }
    }
    private func take(_ dropped: [NSItemProvider]) -> Bool {
        let good = dropped.filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        for one in good {
            _ = one.loadDataRepresentation(for: .image) { data, _ in
                guard let image = data.flatMap(Picture.unpack) else { return }
                Task { @MainActor in add([image]) }
            }
        }
        return !good.isEmpty
    }

    private func send() {
        state = .sending
        Task {
            do throws(Report.Failure) {
                try await report.send()
                state = .sent
            } catch {
                state = switch error {
                case .tooMany: .failed("Many reports have come from here. Please try again in an hour.")
                case .full: .failed("There is no room for more reports right now. Please try again later.")
                case .unreachable: .failed("The report could not be sent. It stays here, so you can try again later.")
                }
            }
        }
    }
}

/// One picture, larger when clicked, with a button that takes it out.
private struct ShotView: View {
    let shot: Report.Shot, remove: (Report.Shot) -> Void
    @State private var isLarge = false

    var body: some View {
        Button { isLarge = true } label: {
            Image(nsImage: shot.image).resizable().scaledToFill().frame(width: 76, height: 52).clipShape(.rect(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.separator) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Picture")
        .overlay(alignment: .topTrailing) {
            Button { remove(shot) } label: { Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6)) }
                .buttonStyle(.plain).padding(3).accessibilityLabel("Remove Picture")
        }
        .popover(isPresented: $isLarge) { Image(nsImage: shot.image).resizable().scaledToFit().frame(maxWidth: 720, maxHeight: 520) }
    }
}
