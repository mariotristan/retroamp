import AppKit
import SwiftUI

/// Guides the user through creating their own Spotify app and authorizing it with PKCE.
struct SpotifyWebSetupView: View {
    @ObservedObject var context: PlaybackContextModel
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var clientIDInput = ""

    private var trimmedInput: String {
        clientIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Spotify Web API — playlist listing")
                .font(.headline)

            Text("Local Spotify control can't tell which playlist is playing. Retroamp reads that from the Spotify Web API with your own Spotify app. Only a Client ID is needed; Retroamp never asks for a client secret.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                step(1, "Open the Spotify Developer Dashboard and create an app. Select **Web API**.")
                step(2, "Add this exact Redirect URI to the app's settings:")
                HStack {
                    Text(SpotifyWebConfiguration.redirectURI)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(SpotifyWebConfiguration.redirectURI, forType: .string)
                    }
                }
                .padding(.leading, 22)
                step(3, "Development-mode apps need the app owner to have Spotify Premium. If you sign in with a different account, add it under **User Management**.")
                step(4, "Paste the app's Client ID below, then choose **Save & Connect** and approve access in your browser.")
            }

            HStack {
                TextField("Client ID (32 hex characters)", text: $clientIDInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                Button("Open Dashboard") {
                    NSWorkspace.shared.open(SpotifyWebConfiguration.dashboardURL)
                }
            }
            if !trimmedInput.isEmpty && !SpotifyWebConfiguration.isValidClientID(trimmedInput) {
                Text("A Spotify Client ID is 32 hexadecimal characters.")
                    .font(.caption)
                    .foregroundStyle(palette.warning)
            }

            Text("Requested access: read playback state and your private and collaborative playlists, and start playback when you click a playlist row. Exact-occurrence playback via the Web API requires Premium; otherwise Retroamp starts the song through local Spotify. Tokens are stored in your macOS Keychain. Spotify only lists items for playlists you own or collaborate on; other playlists show metadata only.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Status: \(context.status.setupDescription)")
                .font(.caption.monospaced())

            HStack {
                if context.isConnected {
                    Button("Disconnect", role: .destructive) {
                        Task { await context.disconnect() }
                    }
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save & Connect") {
                    if trimmedInput != context.clientID {
                        context.configure(clientID: trimmedInput)
                    }
                    Task { await context.connect() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!SpotifyWebConfiguration.isValidClientID(trimmedInput) || context.status == .authorizing)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { clientIDInput = context.clientID ?? "" }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).")
                .font(.callout.monospacedDigit())
                .frame(width: 14, alignment: .trailing)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
