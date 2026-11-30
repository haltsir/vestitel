import SwiftUI

/// Settings → Sync: the devices this Mac syncs with directly (PeerSync.swift).
/// While this is on screen in the open popover, pairing requests from other
/// devices are accepted (`AppStore.acceptsPairing`).
struct PeerSyncSection: View {
    @EnvironmentObject var store: AppStore
    @State private var address = ""
    @State private var outsideAddress = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingRow(
                title: "Sync with nearby devices",
                subtitle: "Macs and phones you pair exchange changes directly while they share a network. No cloud folder needed; both kinds of sync can run together.",
                onTap: { store.settings.peerSyncEnabled.toggle() }
            ) {
                Toggle("", isOn: $store.settings.peerSyncEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            if store.settings.peerSyncEnabled {
                if let prompt = store.pairingPrompt {
                    pairingCard(prompt)
                }
                ForEach(store.peers) { peer in
                    PeerRow(peer: peer)
                }
                ForEach(unpairedNearby) { nearby in
                    HStack(spacing: 8) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text(nearby.name)
                            .font(.system(size: 13))
                            .lineLimit(1)
                        Spacer()
                        Button("Pair") {
                            Task { await store.pair(with: nearby.endpoint) }
                        }
                        .buttonStyle(HoverButtonStyle())
                        .disabled(pairingUnderWay)
                    }
                }
                HStack(spacing: 8) {
                    TextField("Address of another Vestitel, e.g. 192.168.1.20", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onSubmit(pairByAddress)
                    Button("Pair", action: pairByAddress)
                        .buttonStyle(HoverButtonStyle())
                        .disabled(pairingUnderWay || AppStore.peerEndpoint(from: address) == nil)
                    if !store.peers.isEmpty {
                        Button {
                            Task { await store.syncNow() }
                        } label: {
                            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(HoverButtonStyle())
                    }
                }
                if let message = store.peerMessage {
                    StatusNote(text: message, kind: .problem)
                }
                Text(footnote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)

                SettingRow(
                    title: "Reachable from other networks",
                    subtitle: "Asks the router to forward a port to this Mac and tells paired devices its outside address, so a phone can sync from anywhere. The port is open to the internet, but answers only devices you paired, and new pairings only while this page is open.",
                    onTap: { store.settings.peerOutsideAccess.toggle() }
                ) {
                    Toggle("", isOn: $store.settings.peerOutsideAccess)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                if store.settings.peerOutsideAccess {
                    if let status = store.peerOutsideStatus {
                        StatusNote(text: status, kind: status.hasPrefix("Not reachable") ? .warning : .fine)
                    } else {
                        Text("Asking the router…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 8) {
                        TextField("Announce this instead: host or host:port", text: $outsideAddress)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .onSubmit(setOutsideAddress)
                        Button("Set", action: setOutsideAddress)
                            .buttonStyle(HoverButtonStyle())
                            .disabled(outsideAddressUnchanged || (!outsideAddressIsEmpty && AppStore.hostAndPort(outsideAddress) == nil))
                    }
                    Text("Leave it empty to announce what the router reports. Enter a dynamic-DNS name if your address changes, or the address and port of a forward you set up by hand.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear {
            outsideAddress = store.settings.peerOutsideAddress
            store.peerSettingsVisible = true
        }
        .onDisappear { store.peerSettingsVisible = false }
    }

    private var pairingUnderWay: Bool { store.peerPairingBusy || store.pairingPrompt != nil }

    private var unpairedNearby: [NearbyPeer] {
        store.nearbyPeers.filter { nearby in !store.peers.contains { $0.id == nearby.id } }
    }

    private var footnote: String {
        var text = "This Mac is “\(AppStore.machineName)”"
        if let port = store.peerListeningPort { text += ", listening on port \(port)" }
        text += ". Other devices can pair with it while this page is open: start on either one, compare the six-digit code on both screens, and confirm on both."
        return text
    }

    private var outsideAddressIsEmpty: Bool { outsideAddress.trimmingCharacters(in: .whitespaces).isEmpty }

    private var outsideAddressUnchanged: Bool {
        outsideAddress.trimmingCharacters(in: .whitespaces) == store.settings.peerOutsideAddress
    }

    private func setOutsideAddress() {
        let typed = outsideAddress.trimmingCharacters(in: .whitespaces)
        guard typed.isEmpty || AppStore.hostAndPort(typed) != nil else { return }
        store.settings.peerOutsideAddress = typed
    }

    private func pairByAddress() {
        guard !pairingUnderWay, let endpoint = AppStore.peerEndpoint(from: address) else { return }
        address = ""
        Task { await store.pair(with: endpoint) }
    }

    private func pairingCard(_ prompt: PairingPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pairing with \(prompt.peer.name)")
                .font(.system(size: 13, weight: .semibold))
            Text(prompt.code.prefix(3) + " " + prompt.code.suffix(3))
                .font(.system(size: 30, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
            if prompt.confirmed {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for \(prompt.peer.name) to confirm…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Does \(prompt.peer.name) show the same code? Confirm only if it does.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Codes Match") { store.answerPairing(true) }
                        .buttonStyle(HoverButtonStyle(prominent: true))
                    Button("Cancel") { store.answerPairing(false) }
                        .buttonStyle(HoverButtonStyle())
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
    }
}

private struct PeerRow: View {
    @EnvironmentObject var store: AppStore
    let peer: PeerRecord

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: nearby ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(nearby ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                .frame(width: 18)
                .help(nearby ? "On this network now" : "Not in sight right now")
            VStack(alignment: .leading, spacing: 1) {
                Text(peer.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                if let status = store.peerStatus[peer.id] {
                    StatusNote(text: status, kind: .problem, size: 11)
                } else {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Button {
                store.forgetPeer(peer.id)
            } label: {
                Label("Forget", systemImage: "trash")
            }
            .buttonStyle(HoverButtonStyle())
            .help("Stop syncing with \(peer.name) and delete the shared key")
        }
    }

    private var nearby: Bool { store.nearbyPeers.contains { $0.id == peer.id } }

    private var detail: String {
        if let date = peer.lastSyncedAt { return "Synced \(date.articleDisplay)" }
        return "Paired, not synced yet"
    }
}

/// A status line whose colour sits in its icon, never in its text: red or
/// orange type over the popover's translucent grey is hard to read (the
/// user's words: "reads extremely bad").
struct StatusNote: View {
    enum Kind { case fine, warning, problem }
    let text: String
    let kind: Kind
    var size: CGFloat = 11.5

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: size))
                .foregroundStyle(kind == .fine ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private var symbol: String {
        switch kind {
        case .fine: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .problem: return "exclamationmark.circle.fill"
        }
    }

    private var tint: Color {
        switch kind {
        case .fine: return .green
        case .warning: return .orange
        case .problem: return .red
        }
    }
}
