import AppKit
import SwiftUI
import Testing
@testable import Retroamp

/// Hosts a SwiftUI view in an offscreen window, lays it out and draws it so body and drawing code run.
@MainActor
final class RenderedView<Content: View> {
    let window: NSWindow
    let host: NSHostingView<Content>

    init(_ view: Content, size: CGSize = CGSize(width: 640, height: 620)) {
        _ = NSApplication.shared
        host = NSHostingView(rootView: view)
        window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -10_000, y: -10_000), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        draw()
    }

    func draw() {
        host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
    }

    func settle(_ milliseconds: Int = 80) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
        draw()
    }

    private static func call(_ object: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    /// Accessibility elements of the hosted view, depth first.
    func elements() -> [NSObject] {
        var result: [NSObject] = []
        func walk(_ element: NSObject, depth: Int) {
            guard depth < 40 else { return }
            result.append(element)
            for child in (Self.call(element, "accessibilityChildren") as? [NSObject]) ?? [] { walk(child, depth: depth + 1) }
        }
        walk(host, depth: 0)
        return result
    }

    func role(_ element: NSObject) -> String? { Self.call(element, "accessibilityRole") as? String }

    func names(_ element: NSObject) -> [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityHelp", "accessibilityValue"]
            .compactMap { Self.call(element, $0) as? String }
            .filter { !$0.isEmpty }
    }

    func labels() -> [String] { elements().flatMap(names) }

    @discardableResult
    func press(_ label: String) -> Bool {
        for element in elements() where names(element).contains(label) {
            let selector = NSSelectorFromString("accessibilityPerformPress")
            guard element.responds(to: selector) else { continue }
            element.perform(selector)
            return true
        }
        return false
    }

    func close() { window.close() }
}

@MainActor
@Suite(.serialized) struct ViewRenderingTests {
    @Test func allSignalStylesRenderLiveAndSilentData() async throws {
        let light = try #require(RetroampTheme(rawValue: "terminal:light"))
        for theme in [RetroampTheme.classic, light] {
            for style in SignalStyle.allCases {
                for live in [true, false] {
                    let view = SignalVisualization(style: style, bands: [0, 0.25, 0.75, 1], isLive: live)
                        .environment(\.palette, Palette(theme: theme.palette))
                    let rendered = RenderedView(view, size: CGSize(width: 300, height: 70))
                    await rendered.settle()
                    rendered.close()
                }
            }
        }
    }

    func render(
        spotify: SpotifyController,
        visualizer: AudioVisualizerModel = AudioVisualizerModel(backend: FakeBackend()),
        context: PlaybackContextModel,
        theme: RetroampTheme = .classic
    ) async -> RenderedView<some View> {
        let defaults = isolatedDefaults()
        defaults.set(theme.rawValue, forKey: RetroampTheme.storageKey)
        let view = ContentView(spotify: spotify, visualizer: visualizer, context: context)
            .defaultAppStorage(defaults)
        let rendered = RenderedView(view)
        await rendered.settle(120)
        return rendered
    }

    @Test func playingPlaylistWithLiveSignalInEveryTheme() async throws {
        for theme in RetroampTheme.allCases {
            let local = SimulatedSpotify()
            let controller = SpotifyController(scripting: local.fake, pollInterval: .milliseconds(20))
            await controller.refresh()
            let web = FakeSpotifyWeb()
            let context = web.model()
            await context.refresh(force: true)
            await context.play(context.playlist!.entries![1], using: controller)
            let backend = FakeBackend()
            let visualizer = AudioVisualizerModel(backend: backend)
            visualizer.updateSpotifyPlayback(isPlaying: true, volume: 50)
            await visualizer.step(0)
            try #require(backend.lastTap).feed(sine(frequency: 1_000, amplitude: 0.5))
            await visualizer.step(1)
            #expect(visualizer.status == .live)
            let rendered = await render(spotify: controller, visualizer: visualizer, context: context, theme: theme)
            #expect(controller.hasConnection)
            #expect(context.playlist != nil)
            rendered.close()
        }
    }

    @Test func automationPermissionAndErrorFooter() async {
        let denied = FakeScripting { _ in .failure("Not authorized to send Apple events to Spotify. (AppleScript error -1743)") }
        let controller = SpotifyController(scripting: denied, pollInterval: .milliseconds(20))
        let rendered = await render(spotify: controller, context: FakeSpotifyWeb().model(clientID: nil))
        #expect(controller.needsAutomationPermission)
        rendered.close()

        let failing = FakeScripting { _ in .failure("Spotify got an error") }
        let other = SpotifyController(scripting: failing, pollInterval: .milliseconds(20))
        let second = await render(spotify: other, context: FakeSpotifyWeb(tokens: nil).model())
        #expect(other.errorMessage == "Spotify got an error")
        second.close()
    }

    @Test func nonPlaylistContextsNoticesAndFailedPlayRequest() async {
        for player in [StubResponse.json(playerJSON(contextType: "album", contextURI: "spotify:album:1")), .json(playerJSON(contextURI: nil)), .empty(204), .empty(401), .empty(500)] {
            let web = FakeSpotifyWeb()
            web.state.withValue { $0.player = player }
            let context = web.model()
            await context.refresh(force: true)
            let rendered = await render(spotify: SpotifyController(scripting: SimulatedSpotify().fake), context: context)
            rendered.close()
        }

        let web = FakeSpotifyWeb()
        web.state.withValue { $0.playlist = .empty(403) }
        let context = web.model()
        await context.refresh(force: true)
        #expect(context.playlistNotice != nil)
        let controller = SpotifyController(scripting: SimulatedSpotify().fake)
        let rendered = await render(spotify: controller, context: context)
        rendered.close()

        let failing = FakeSpotifyWeb()
        let failingContext = failing.model()
        await failingContext.refresh(force: true)
        let broken = SpotifyController(scripting: FakeScripting { _ in .failure("nope") })
        await failingContext.play(failingContext.playlist!.entries![0], using: broken)
        let failedRender = await render(spotify: broken, context: failingContext)
        #expect(failingContext.playRequest?.isFailure == true)
        failedRender.close()
    }

    @Test func silentAndFailedSignals() async throws {
        let backend = FakeBackend()
        let visualizer = AudioVisualizerModel(backend: backend)
        visualizer.updateSpotifyPlayback(isPlaying: true, volume: 50)
        await visualizer.step(0)
        try #require(backend.lastTap).feed([Float](repeating: 0, count: SpectrumAnalyzer.fftSize))
        await visualizer.step(1)
        let rendered = await render(spotify: SpotifyController(scripting: SimulatedSpotify().fake), visualizer: visualizer, context: FakeSpotifyWeb().model())
        rendered.close()
    }

    @Test func setupSheetConfiguredAndUnconfigured() async {
        for (tokens, clientID) in [(SpotifyTokens?.none, String?.none), (.valid(), TestIDs.clientID)] {
            let web = FakeSpotifyWeb(tokens: tokens)
            let context = web.model(clientID: clientID)
            let view = SpotifyWebSetupView(context: context)
                .environment(\.palette, Palette(theme: RetroampTheme.dracula.palette))
            let rendered = RenderedView(view, size: CGSize(width: 520, height: 560))
            await rendered.settle()
            #expect(context.isConnected == (tokens != nil))
            rendered.close()
        }
    }
}
