import OSLog
import SwiftUI

struct ContentView: View {
    @StateObject private var spotify: SpotifyController
    @StateObject private var visualizer: AudioVisualizerModel
    @StateObject private var context: PlaybackContextModel
    @State private var showingWebSetup = false
    @State private var volume = 60.0
    @AppStorage(RetroampTheme.storageKey) private var themeID = RetroampTheme.classic.rawValue
    @AppStorage(SignalStyle.storageKey) private var signalStyleID = SignalStyle.bars.rawValue

    init(
        spotify: @autoclosure @escaping () -> SpotifyController = SpotifyController(),
        visualizer: @autoclosure @escaping () -> AudioVisualizerModel = AudioVisualizerModel(),
        context: @autoclosure @escaping () -> PlaybackContextModel = PlaybackContextModel()
    ) {
        _spotify = StateObject(wrappedValue: spotify())
        _visualizer = StateObject(wrappedValue: visualizer())
        _context = StateObject(wrappedValue: context())
    }

    private var theme: RetroampTheme { RetroampTheme(storedValue: themeID) }
    private var palette: Palette { Palette(theme: theme.palette) }
    private var signalStyle: SignalStyle { SignalStyle(storedValue: signalStyleID) }
    private static let themeLogger = Logger(subsystem: "com.retroamp.app", category: "Theme")

    private var isPlaying: Bool {
        spotify.track.playerState == "playing"
    }

    var body: some View {
        ZStack {
            palette.background
                .ignoresSafeArea()

            VStack(spacing: 8) {
                header
                playerPanel
                trackPanel
                equalizerPanel
                footer
            }
            .padding(13)
        }
        .environment(\.palette, palette)
        .tint(palette.accent)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .task(id: theme) {
            Self.themeLogger.info("Theme applied: \(theme.rawValue, privacy: .public)")
        }
        .task {
            await spotify.startPolling()
        }
        .task {
            await visualizer.run()
        }
        .task {
            await context.run { [spotify] in spotify.track.uri }
        }
        .onChange(of: spotify.track.playerState) { state in
            visualizer.updateSpotifyPlayback(isPlaying: state == "playing", volume: spotify.volume)
        }
        .onChange(of: spotify.volume) { value in
            volume = value
            visualizer.updateSpotifyPlayback(isPlaying: isPlaying, volume: value)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            EqualizerMark()
                .frame(width: 30, height: 25)

            Text("RETROAMP")
                .font(.system(size: 16, weight: .black, design: .monospaced))
                .tracking(2)
                .foregroundStyle(palette.accent)

            Text("SPOTIFY DECK")
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .tracking(0.9)
                .foregroundStyle(palette.dim(0.35))

            Spacer()

            themePicker

            HStack(spacing: 6) {
                Circle()
                    .fill(spotify.hasConnection ? palette.success : palette.warning)
                    .frame(width: 6, height: 6)
                Text(spotify.hasConnection ? "LINK OK" : "CHECK LINK")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(palette.dim(0.68))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(palette.dim(0.045), in: Capsule())
            .overlay(Capsule().stroke(palette.dim(0.09), lineWidth: 1))
        }
    }

    private var themePicker: some View {
        Menu {
            ThemePicker(selection: $themeID)
        } label: {
            Text("THEME: \(theme.displayName.uppercased())")
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .tracking(0.4)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 160)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .foregroundStyle(palette.dim(0.75))
        .help("Choose a color theme. Current theme: \(theme.menuTitle). Your choice is remembered across launches.")
    }

    private var playerPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PanelLabel("PLAYER / SPOTIFY")
                Spacer()
                Text(spotify.hasConnection ? "CONNECTED" : "CONNECTING")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(spotify.hasConnection ? palette.accent : palette.dim(0.4))
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 9) {
                    Image(systemName: isPlaying ? "waveform" : "music.note")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.accent.opacity(isPlaying ? 0.9 : 0.5))
                        .frame(width: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(spotify.track.title)
                            .font(.system(size: 18, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.accent)
                            .shadow(color: palette.accent.opacity(0.28), radius: 3)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                        Text(spotify.track.artist)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.dim(0.58))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Text(isPlaying ? "PLAY" : spotify.track.playerState.uppercased())
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .tracking(0.6)
                        .foregroundStyle(isPlaying ? palette.accent : palette.dim(0.42))
                }

                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(palette.dim(0.12))
                        Capsule()
                            .fill(palette.accent)
                            .frame(width: progressWidth(in: geometry.size.width))
                    }
                }
                .frame(height: 3)

                HStack {
                    Text(timeString(spotify.track.position))
                    Spacer()
                    Text(timeString(spotify.track.duration))
                }
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(palette.accent.opacity(0.62))
            }

            controls
        }
        .padding(10)
        .background(panelFill, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(
                    LinearGradient(
                        colors: [palette.dim(0.25), palette.dim(0.05), palette.well.opacity(0.7)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
    }

    private var equalizerPanel: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                PanelLabel("SIGNAL")
                Text(signal.title)
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundStyle(signal.isLive ? palette.success : signal.isProblem ? palette.error : palette.dim(0.42))
                Text(signal.levelText)
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(palette.dim(0.38))
            }
            .frame(width: 92, alignment: .leading)

            if signal.showsSpectrum {
                SignalVisualization(style: signalStyle, bands: visualizer.bands, isLive: signal.isLive)
            } else {
                Text(signal.detail)
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(signal.isProblem ? palette.warning.opacity(0.9) : palette.dim(0.45))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .background(palette.well.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
            }

            VStack(alignment: .trailing, spacing: 4) {
                Menu {
                    Picker("Signal style", selection: $signalStyleID) {
                        ForEach(SignalStyle.allCases) { style in
                            Text(style.displayName).tag(style.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text("STYLE: \(signalStyle.displayName.uppercased())")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .tracking(0.3)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .help("Choose bars, wave, dots or combined. All use the same measured frequency bands.")
                Text("40 Hz–16 kHz\nANALYZER ONLY")
                    .lineSpacing(2)
                    .multilineTextAlignment(.trailing)
            }
            .font(.system(size: 7, weight: .medium, design: .monospaced))
            .foregroundStyle(palette.dim(0.45))
            .frame(width: 100, alignment: .trailing)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(height: 70)
        .background(panelFill, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(palette.dim(0.12), lineWidth: 1))
        .help("Live levels computed on this Mac from Spotify's audio only. Audio is never recorded or transmitted. There are no EQ controls.")
    }

    private var signal: SignalPresentation {
        SignalPresentation(status: visualizer.status, levelDBFS: visualizer.levelDBFS)
    }

    private var trackPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                PanelLabel("TRACK LIST")
                Text(source.badge)
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundStyle(source.isPlaylist ? palette.onAccent : palette.dim(0.6))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(source.isPlaylist ? palette.accent : palette.dim(0.08), in: RoundedRectangle(cornerRadius: 3))
                Spacer()
                if context.isConnected {
                    smallButton("REFRESH", help: "Reload the playback context and playlist from the Spotify Web API") {
                        Task { await context.refresh(force: true) }
                    }
                }
                smallButton(context.isConnected ? "WEB API" : "CONNECT…", help: "Set up Spotify Web API access for playlist listing") {
                    showingWebSetup = true
                }
            }

            Text(source.description)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(source.isWarning ? palette.warning.opacity(0.9) : palette.dim(0.5))
                .lineLimit(2)
                .help(source.description)

            if let request = context.playRequest {
                Text(request.displayText)
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundStyle(request.isFailure ? palette.warning : palette.accent.opacity(0.85))
                    .lineLimit(2)
                    .help(request.displayText)
            }

            Group {
                if let entries = context.playlist?.entries, !entries.isEmpty {
                    playlistRows(entries)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        currentItemRow
                        Text("CURRENT ITEM FROM LOCAL SPOTIFY · NOT A PLAYLIST LISTING")
                            .font(.system(size: 7, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.dim(0.28))
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(height: 124)
        }
        .padding(9)
        .background(panelFill, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(palette.dim(0.14), lineWidth: 1))
        .sheet(isPresented: $showingWebSetup) {
            SpotifyWebSetupView(context: context)
                .environment(\.palette, palette)
                .tint(palette.accent)
        }
    }

    private var currentItemRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isPlaying ? palette.accent : palette.dim(0.25))
                .frame(width: 5, height: 5)
                .frame(width: 18)
            Text("NOW")
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.accent.opacity(0.78))
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(spotify.track.title)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.dim(0.88))
                    .lineLimit(1)
                Text([spotify.track.artist, spotify.track.album].filter { !$0.isEmpty }.joined(separator: "  /  "))
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.dim(0.42))
                    .lineLimit(1)
            }

            Spacer(minLength: 3)

            Text(timeString(spotify.track.duration))
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(palette.dim(0.36))
                .frame(width: 35, alignment: .trailing)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(palette.well.opacity(0.36), in: RoundedRectangle(cornerRadius: 5))
    }

    private func playlistRows(_ entries: [PlaylistEntry]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(entries) { entry in
                        let isCurrent = isCurrentRow(entry, in: entries)
                        let isPlayable = PlaybackContextModel.isPlayable(entry)
                        let isStarting = context.playRequest?.entryID == entry.id && context.playRequest?.phase == .starting
                        Button {
                            Task { await context.play(entry, using: spotify) }
                        } label: {
                            HStack(spacing: 8) {
                                Text(PlaylistRows.numberText(entry, isStarting: isStarting))
                                    .foregroundStyle(isCurrent ? palette.onSelection : palette.accent.opacity(isPlayable ? 0.7 : 0.3))
                                    .frame(width: 30, alignment: .trailing)
                                Text(entry.title)
                                    .foregroundStyle(isCurrent ? palette.onSelection : palette.dim(isPlayable ? 0.85 : 0.35))
                                    .strikethrough(!isPlayable && !entry.isLocal, color: palette.dim(0.3))
                                    .lineLimit(1)
                                Text(PlaylistRows.subtitleText(entry))
                                    .foregroundStyle(isCurrent ? palette.onSelection.opacity(0.7) : palette.dim(isPlayable ? 0.38 : 0.22))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(entry.durationMs.map { timeString($0 / 1000) } ?? "—")
                                    .monospacedDigit()
                                    .foregroundStyle(isCurrent ? palette.onSelection.opacity(0.75) : palette.dim(0.36))
                            }
                            .font(.system(size: 9, weight: isCurrent ? .bold : .medium, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(isCurrent ? palette.selection : Color.clear, in: RoundedRectangle(cornerRadius: 3))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(PlaylistRows.helpText(entry))
                        .id(entry.id)
                    }
                }
            }
            .background(palette.well.opacity(0.36), in: RoundedRectangle(cornerRadius: 5))
            .onAppear { scrollToCurrent(entries, proxy: proxy) }
            .onChange(of: spotify.track.uri) { _ in scrollToCurrent(entries, proxy: proxy) }
        }
    }

    private func isCurrentRow(_ entry: PlaylistEntry, in entries: [PlaylistEntry]) -> Bool {
        PlaylistRows.isCurrent(entry, in: entries, playingURI: spotify.track.uri, selectedEntryID: context.selectedEntryID)
    }

    private func scrollToCurrent(_ entries: [PlaylistEntry], proxy: ScrollViewProxy) {
        guard let target = PlaylistRows.scrollTarget(in: entries, playingURI: spotify.track.uri, selectedEntryID: context.selectedEntryID) else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo(target, anchor: .center)
        }
    }

    private var source: SourcePresentation {
        SourcePresentation(
            status: context.status,
            player: context.player,
            playlist: context.playlist,
            playlistNotice: context.playlistNotice,
            localTrackURI: spotify.track.uri
        )
    }

    private func smallButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .tracking(0.4)
                .foregroundStyle(palette.dim(0.75))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(palette.dim(0.07), in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.dim(0.12), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var controls: some View {
        HStack(spacing: 6) {
            transportButton("backward.end.fill", help: "Previous track") {
                Task { await spotify.previousTrack() }
            }
            transportButton(isPlaying ? "pause.fill" : "play.fill", emphasized: true, help: isPlaying ? "Pause" : "Play") {
                Task { await spotify.playPause() }
            }
            transportButton("forward.end.fill", help: "Next track") {
                Task { await spotify.nextTrack() }
            }

            Spacer(minLength: 6)

            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 11))
                .foregroundStyle(palette.dim(0.42))
            Slider(value: $volume, in: 0...100, onEditingChanged: { isEditing in
                if !isEditing {
                    Task { await spotify.setVolume(volume) }
                }
            })
            .tint(palette.accent)
            .frame(width: 112)
            Text("\(Int(volume.rounded()))")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(palette.dim(0.42))
                .frame(width: 24, alignment: .trailing)
        }
        .padding(.horizontal, 1)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: spotify.needsAutomationPermission ? "exclamationmark.triangle" : "info.circle")
                .foregroundStyle(spotify.needsAutomationPermission ? palette.warning : palette.accent.opacity(0.7))
            if let errorMessage = spotify.errorMessage {
                if spotify.needsAutomationPermission {
                    Text("Allow Retroamp → Spotify in System Settings · ")
                }
                Text(errorMessage)
                    .foregroundStyle(spotify.needsAutomationPermission ? palette.warning.opacity(0.9) : palette.dim(0.47))
                    .lineLimit(1)
                    .help(errorMessage)
            } else {
                Text(context.isConnected ? "LOCAL APPLESCRIPT CONTROL  ·  WEB API PLAYLIST READ" : "LOCAL APPLESCRIPT LINK  ·  WEB API NOT CONNECTED")
                    .foregroundStyle(palette.dim(0.38))
            }
            Spacer(minLength: 0)
            Text("v0.1")
                .foregroundStyle(palette.dim(0.24))
        }
        .font(.system(size: 8, weight: .medium, design: .monospaced))
    }

    private func transportButton(
        _ symbol: String,
        emphasized: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: emphasized ? 13 : 11, weight: .bold))
                .foregroundStyle(emphasized ? palette.onAccent : palette.dim(0.78))
                .frame(width: emphasized ? 38 : 32, height: 32)
                .background(
                    emphasized ? palette.accent : palette.dim(0.055),
                    in: RoundedRectangle(cornerRadius: emphasized ? 8 : 6)
                )
                .overlay {
                    if !emphasized {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(palette.dim(0.08), lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func progressWidth(in width: CGFloat) -> CGFloat {
        width * PlaybackFormat.progress(position: spotify.track.position, duration: spotify.track.duration)
    }

    private func timeString(_ seconds: Int) -> String {
        PlaybackFormat.time(seconds)
    }

    private var panelFill: LinearGradient { palette.panelFill }
}

private struct PanelLabel: View {
    let title: String
    @Environment(\.palette) private var palette

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .tracking(1)
            .foregroundStyle(palette.accent)
    }
}

private struct EqualizerMark: View {
    @Environment(\.palette) private var palette
    private let heights: [CGFloat] = [9, 19, 13, 23, 11]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, height in
                Capsule()
                    .fill(palette.accent)
                    .frame(width: 3, height: height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.dim(0.045), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.dim(0.08), lineWidth: 1))
    }
}
