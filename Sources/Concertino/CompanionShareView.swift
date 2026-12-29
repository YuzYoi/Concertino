import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

enum CompanionQR {
    static func image(for invitation: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(invitation.utf8)
        filter.correctionLevel = "Q"
        guard let matrix = filter.outputImage else { return nil }
        let large = matrix.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])
            .createCGImage(large, from: large.extent)
    }
}

struct RemoteAccessSettings: View {
    @ObservedObject var host: RemoteHost
    let language: AppLanguage
    @ViewState private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if adding {
                RemotePairing(host: host, language: language) { adding = false }
            } else {
                devices
            }
            if let issue = host.issue {
                Label(language.text(issue), systemImage: "exclamationmark.circle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .privacySensitive()
        .onDisappear(perform: cancel)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in cancel() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in cancel() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in cancel() }
    }

    private func cancel() {
        guard adding else { return }
        host.cancelOffer()
        adding = false
    }

    private var addButton: some View {
        Button {
            guard !adding else { return }
            adding = true
            host.offer(name: RemotePairing.defaultAlias, alternate: nil)
        } label: {
            Label(language.text("Add iPhone"), systemImage: "plus")
        }
        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 28))
    }

    @ViewBuilder private var devices: some View {
        if host.peers.isEmpty {
            addButton
        } else {
            SettingsHeading(language.text("Paired devices")) { addButton }
            VStack(spacing: 0) {
                ForEach(host.peers) { peer in
                    RemoteDeviceRow(host: host, language: language, id: peer.id, name: peer.name, canSend: peer.canSend)
                }
            }
        }
    }
}

private struct RemoteDeviceRow: View {
    @ObservedObject var host: RemoteHost
    let language: AppLanguage
    let id: UUID
    let name: String
    let canSend: Bool
    @ViewState private var removing = false
    @ViewState private var granting = false
    @ViewState private var copied: Bool?

    private var permission: Binding<Bool> {
        Binding(get: { canSend }, set: { enabled in
            guard enabled != canSend else { return }
            if enabled { granting = true }
            else { host.allow(id, canSend: false) }
        })
    }

    private var relayPeer: RemotePeer? {
        guard let peer = host.peers.first(where: { $0.id == id }),
              let address = peer.alternate, RemoteRelay.valid(address) else { return nil }
        return peer
    }

    private func copyRegistration() {
        guard let peer = relayPeer else { return }
        let code = RemoteRelay.registration(for: peer)
        guard !code.isEmpty else { copied = false; return }
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        copied = board.setString(code, forType: .string)
    }

    var body: some View {
        let online = host.online.contains(id)
        let remove = language.text("Remove %@", name)
        HStack(spacing: 10) {
            Image(systemName: "iphone").font(.system(size: 18)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name)
                if let copied {
                    Text(language.text(copied ? "Registration code copied" : "Copy failed"))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 5) {
                        Circle().fill(online ? Color.green : Color.secondary.opacity(0.5))
                            .frame(width: 6, height: 6).accessibilityHidden(true)
                        Text(language.text(online ? "Online" : "Offline")).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            let title = language.text("Access for %@", name)
            InlineValueMenu(title: title, value: language.text(canSend ? "Tasks & appearance" : "Read only")) {
                Picker(title, selection: permission) {
                    Text(language.text("Read only")).tag(false)
                    Text(language.text("Tasks & appearance")).tag(true)
                }
                .pickerStyle(.inline).labelsHidden()
                if relayPeer != nil {
                    Divider()
                    Button(language.text("Copy relay registration code"), action: copyRegistration)
                        .help(language.text("Give this code to your relay administrator to allow this device."))
                }
            }
            .fixedSize()
            .confirmationDialog(language.text("Allow %@ to send tasks and change appearance?", name), isPresented: $granting, titleVisibility: .visible) {
                Button(language.text("Allow tasks and appearance changes")) { host.allow(id, canSend: true) }
                Button(language.text("Cancel"), role: .cancel) {}
            } message: {
                Text(language.text("Tasks sent from an iPhone can run commands and change files on this Mac."))
            }
            Button { removing = true } label: { Image(systemName: "trash") }
                .buttonStyle(DetailIconStyle()).accessibilityLabel(remove).help(remove)
                .confirmationDialog(language.text("Remove %@?", name), isPresented: $removing, titleVisibility: .visible) {
                    Button(language.text("Remove"), role: .destructive) { host.revoke(id) }
                    Button(language.text("Cancel"), role: .cancel) {}
                } message: {
                    Text(language.text("This iPhone will need to pair again to access this Mac."))
                }
        }
        .frame(minHeight: 48)
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
        }
    }
}

private struct RemotePairing: View {
    static let defaultAlias = "Concertino Mac"
    @ObservedObject var host: RemoteHost
    let language: AppLanguage
    let close: () -> Void

    private enum Stage { case requested, options, approving }
    @ViewState private var stage = Stage.requested
    @ViewState private var alias = RemotePairing.defaultAlias
    @ViewState private var address = ""
    @ViewState private var qrFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsHeading(language.text(stage == .options ? "Connection options" : "Add iPhone")) {
                Button(language.text("Cancel")) {
                    host.cancelOffer()
                    close()
                }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 28))
            }
            if stage == .options {
                options
            } else if stage == .approving {
                ProgressView(language.text("Pairing iPhone…")).controlSize(.small)
            } else if let code = host.code, let name = host.pendingName {
                RemoteVerification(language: language, name: name, code: code) { canSend in
                    guard stage == .requested, host.issue == nil, host.code == code, host.pendingName == name else { return }
                    stage = .approving
                    host.approve(canSend: canSend)
                }
                .id([name, code])
            } else {
                if let invitation = host.invitation {
                    RemotePairingCode(language: language, invitation: invitation) {
                        guard host.invitation == invitation else { return }
                        host.cancelOffer()
                        stage = .options
                        qrFailed = true
                    }
                } else if host.issue == nil {
                    ProgressView(language.text("Connecting…")).controlSize(.small)
                        .frame(maxWidth: .infinity)
                }
                Button(language.text("Connection options")) {
                    host.cancelOffer()
                    stage = .options
                }
                .font(.callout).buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 26))
                .frame(maxWidth: .infinity)
            }
        }
        .onChange(of: host.peers.map(\.id)) { before, after in
            if stage == .approving, after.contains(where: { !before.contains($0) }) { close() }
        }
        .onChange(of: host.issue, initial: true) { _, issue in
            if issue != nil { stage = .options }
        }
    }

    @ViewBuilder private var options: some View {
        let name = try? RemotePair.macName(alias)
        let alternate = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let validAddress = alternate.isEmpty || RemotePair.alternate(alternate)
        let addressHelp = language.text("When pairing, you can enter this Mac’s Tailscale IPv4 address or your own WSS relay URL to connect from another network.")
        VStack(alignment: .leading, spacing: 6) {
            Text(language.text("Mac alias"))
            TextField(language.text("Mac alias"), text: $alias).textFieldStyle(FormFieldStyle())
            if name == nil {
                Text(language.text("Enter a name with 1 to 32 characters.")).font(.callout).foregroundStyle(.secondary)
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            Text(language.text("Remote address (optional)"))
            TextField(language.text("Remote address (optional)"), text: $address,
                      prompt: Text(language.text("100.x.x.x or wss://your.domain/relay")).foregroundColor(.secondary))
                .textFieldStyle(FormFieldStyle()).disableAutocorrection(true)
                .accessibilityHint(addressHelp)
            if !validAddress {
                Text(language.text("Check the private address or WSS relay URL.")).font(.callout)
            }
        }
        .help(addressHelp)
        if qrFailed {
            Text(language.text("Couldn’t create the QR code. Try again.")).font(.callout)
        }
        Button(language.text("Save and regenerate QR code")) {
            guard let name, validAddress, stage == .options else { return }
            qrFailed = false
            stage = .requested
            host.offer(name: name, alternate: alternate.isEmpty ? nil : alternate)
            if host.issue != nil { stage = .options }
        }
        .buttonStyle(InlineActionStyle(appearance: .primary, inset: 14, minimumHeight: 32))
        .disabled(name == nil || !validAddress).frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct RemotePairingCode: View {
    let language: AppLanguage
    let invitation: String
    let unavailable: () -> Void

    var body: some View {
        if let image = CompanionQR.image(for: invitation) {
            let hint = language.text("Pair on the same Wi-Fi the first time. Keep the QR code private.")
            VStack(spacing: 10) {
                Image(decorative: image, scale: 1).resizable().interpolation(.none)
                    .frame(width: 186, height: 186)
                    .padding(22).background(.white, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityElement(children: .ignore).accessibilityLabel(language.text("Pairing QR code"))
                    .accessibilityHint(hint)
                Text(language.text("Scan with Concertino Companion on your iPhone."))
            }
            .help(hint)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
        } else {
            Color.clear.frame(height: 1).onAppear(perform: unavailable)
        }
    }
}

private struct RemoteVerification: View {
    let language: AppLanguage
    let name: String
    let code: String
    let approve: (Bool) -> Void
    @ViewState private var canSend = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 8) {
                Text(verbatim: name).lineLimit(2).truncationMode(.middle).help(name)
                Text(verbatim: code).font(.system(size: 32, design: .rounded))
                    .monospacedDigit().tracking(3).accessibilityLabel(code.map(String.init).joined(separator: " "))
                Text(language.text("Check the code on your iPhone. Cancel if it differs."))
            }
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            Hairline()
            Toggle(language.text("Allow tasks and appearance changes"), isOn: $canSend)
                .toggleStyle(AppSwitchStyle(labeled: true))
            Text(language.text("This iPhone can read chats until unpaired. If enabled, it can also change Concertino’s appearance and send tasks that may run commands or change files."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(language.text("Codes match — pair")) { approve(canSend) }
                .buttonStyle(InlineActionStyle(appearance: .primary, inset: 14, minimumHeight: 32))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}
