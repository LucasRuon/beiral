import AppKit
import CoreAudio
import Foundation
import Testing
@testable import Beiral

@Suite struct LRCTests {
    @Test func parsesTimestampsRepeatsAndSkipsMetadata() {
        let lines = LRC.parse("[ar:Alguém]\n[00:12.50] primeira\n[00:30.00][00:05] refrão\nsem carimbo\n[01:02.00]\n")
        #expect(lines.map(\.time) == [5, 12.5, 30, 62])
        #expect(lines.map(\.text) == ["refrão", "primeira", "refrão", ""])
    }

    @Test func currentLine() {
        let lines = [LyricLine(time: 5, text: "a"), LyricLine(time: 10, text: "b")]
        #expect(LRC.index(at: 0, in: lines) == nil)
        #expect(LRC.index(at: 5, in: lines) == 0)
        #expect(LRC.index(at: 9.9, in: lines) == 0)
        #expect(LRC.index(at: 100, in: lines) == 1)
        #expect(LRC.index(at: 3, in: []) == nil)
    }

    @Test func urlEscapesPlus() {
        let url = LyricsService.url("search", [("track_name", "a+b & c")])
        #expect(url?.absoluteString == "https://lrclib.net/api/search?track_name=a%2Bb%20%26%20c")
    }

    @Test func searchPicksSyncedWithSimilarDuration() {
        let json = Data(#"[{"duration":300,"syncedLyrics":"[00:01]outra"},{"duration":201,"syncedLyrics":null},{"duration":199,"syncedLyrics":"[00:02]certa"}]"#.utf8)
        #expect(LyricsService.pick(search: json, duration: 200) == [LyricLine(time: 2, text: "certa")])
        #expect(LyricsService.pick(search: json, duration: 100) == [])
        #expect(LyricsService.pick(search: json, duration: 0)?.first?.text == "outra")
        #expect(LyricsService.pick(search: Data("x".utf8), duration: 0) == nil)
    }

    @Test func queryNeedsTitleAndArtist() {
        func track(_ title: String, _ artist: String, _ d: Double) -> NowPlayingService.Track {
            .init(title: title, artist: artist, album: "", duration: d)
        }
        #expect(LyricsService.Query(track("t", " ", 10)) == nil)
        #expect(LyricsService.Query(track("t", "a", .infinity))?.duration == 0)
        #expect(LyricsService.Query(track("t", "a", 10.4))?.duration == 10)
    }
}

@Suite @MainActor struct LyricsServiceTests {
    private final class Counter: @unchecked Sendable { var n = 0 }
    private let track = NowPlayingService.Track(title: "t", artist: "a", album: "", duration: 10)

    @Test func nothingLeavesWithoutATrackAndResultIsCached() async throws {
        let calls = Counter()
        let service = LyricsService(fetch: { _ in calls.n += 1; return .none })
        service.load(nil, from: nil)
        #expect(service.state == .idle && calls.n == 0)
        service.load(track, from: .music)
        // Espera pelo resultado, não por um tempo fixo: com a máquina carregada a tarefa demora mais.
        for _ in 0..<100 where service.state != .none { try await Task.sleep(for: .milliseconds(50)) }
        #expect(service.state == .none && calls.n == 1)
        service.load(nil, from: nil)
        service.load(track, from: .music)
        #expect(service.state == .none && calls.n == 1)
    }

    @Test func skippingTracksFetchesOnlyTheLast() async throws {
        let calls = Counter()
        let service = LyricsService(fetch: { _ in calls.n += 1; return .none })
        for title in ["1", "2", "3"] { service.load(.init(title: title, artist: "a", album: "x", duration: 1), from: nil) }
        // Espera a busca acontecer (a máquina ocupada atrasa os 400 ms) e dá tempo de uma segunda aparecer.
        for _ in 0..<500 where calls.n == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(calls.n == 1)
    }
}

@Suite struct LyricsPrivacyTests {
    @Test func videosWithoutAlbumStayHome() {
        let safari = NowPlayingService.Source(rawValue: "com.apple.Safari")
        let video = NowPlayingService.Track(title: "Reunião", artist: "Canal", album: " ", duration: 10)
        let song = NowPlayingService.Track(title: "t", artist: "a", album: "Disco", duration: 10)
        #expect(!LyricsService.mayLookUp(video, from: safari))
        #expect(!LyricsService.mayLookUp(video, from: nil))
        #expect(LyricsService.mayLookUp(video, from: .spotify))
        #expect(LyricsService.mayLookUp(song, from: safari))
    }
}

@Suite struct PlayerActionTests {
    @Test func onlyWhatThePlayerScripts() {
        #expect(PlayerAction.shuffle.supports(.music) && PlayerAction.shuffle.supports(.spotify))
        #expect(PlayerAction.favorite.supports(.music))
        #expect(!PlayerAction.favorite.supports(.spotify))
        let browser = NowPlayingService.Source(rawValue: "com.apple.Safari")
        for action in PlayerAction.allCases { #expect(!action.supports(browser)) }
        #expect(!PlayerAction.none.supports(.music))
    }

    /// Cada script tem de compilar no dicionário do player que estiver instalado (não executa nada).
    @Test func scriptsCompile() {
        for source in [NowPlayingService.Source.music, .spotify] {
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.rawValue) != nil else { continue }
            for action in PlayerAction.allCases {
                for text in [action.stateScript(for: source), action.toggleScript(for: source)].compactMap({ $0 }) {
                    var error: NSDictionary?
                    #expect(NSAppleScript(source: text)?.compileAndReturnError(&error) == true, "\(text): \(error ?? [:])")
                }
            }
        }
    }

    @Test func stateFromScript() {
        #expect(PlayerActionState(script: "true") == .on)
        #expect(PlayerActionState(script: "all") == .on)
        #expect(PlayerActionState(script: "one") == .one)
        #expect(PlayerActionState(script: "off") == .off)
        #expect(PlayerActionState(script: "erro") == nil)
    }

    @Test func fixedSourceAsksOnlyThatApp() {
        #expect(MediaSource.spotify.candidates == [.spotify])
        #expect(MediaSource.music.candidates == [.music])
        #expect(MediaSource.system.candidates.count == 2)
    }
}

@Suite struct AppVolumeTests {
    @Test func savedVolumesAndGain() {
        #expect(AppVolumeService.parse(["a": 0.5, "b": 1.0, "c": -1, "d": "x"]) == ["a": 0.5])
        #expect(AppVolumeService.gain(for: 0.5) == 0.25)
        #expect(AppVolumeService.gain(for: 2) == 1)
        #expect(AppVolumeService.gain(for: -1) == 0)
    }

    @Test func listsPlayingAndAdjusted() {
        func app(_ id: String, _ name: String, playing: Bool) -> AudioApp { .init(id: id, name: name, objects: [], playing: playing) }
        let apps = [app("z", "Zeta", playing: true), app("a", "Alfa", playing: false), app("m", "Meio", playing: false)]
        #expect(AppVolumeService.listed(apps, volumes: ["m": 0.2]).map(\.id) == ["m", "z"])
    }

    private func render(_ source: [Float], outputs: [Int], frames: Int, from: Float, to: Float) -> [[Float]] {
        var source = source
        let list = AudioBufferList.allocate(maximumBuffers: outputs.count)
        var storage = outputs.map { UnsafeMutableBufferPointer<Float>.allocate(capacity: $0 * frames) }
        defer { storage.forEach { $0.deallocate() }; free(list.unsafeMutablePointer) }
        for (i, channels) in outputs.enumerated() {
            storage[i].initialize(repeating: 9)
            list[i] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(channels * frames * 4),
                                  mData: UnsafeMutableRawPointer(storage[i].baseAddress))
        }
        source.withUnsafeMutableBytes { raw in
            AppTap.render(AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress),
                          into: list, from: from, to: to)
        }
        return storage.map(Array.init)
    }

    @Test func stereoIntoInterleavedSplitAndMono() {
        let source: [Float] = [1, -1, 1, -1]
        #expect(render(source, outputs: [2], frames: 2, from: 0.5, to: 0.5) == [[0.5, -0.5, 0.5, -0.5]])
        #expect(render(source, outputs: [1, 1], frames: 2, from: 1, to: 1) == [[1, 1], [-1, -1]])
        // Seis canais: só a frente toca, o resto fica em silêncio.
        #expect(render(source, outputs: [6], frames: 1, from: 1, to: 1) == [[1, -1, 0, 0, 0, 0]])
        #expect(render(source, outputs: [1], frames: 2, from: 1, to: 1) == [[0, 0]])
    }

    @Test func gainRampsAcrossTheBlock() {
        #expect(render([1, 1, 1, 1], outputs: [2], frames: 2, from: 0, to: 1) == [[0.5, 0.5, 1, 1]])
    }

    @Test func tapPlaysWhereTheAppPlays() {
        let known: Set = ["caixa", "fone"]
        #expect(AppVolumeService.output(for: ["fone", "caixa"], default: "caixa", known: known) == "caixa")
        #expect(AppVolumeService.output(for: ["fone"], default: "caixa", known: known) == "fone")
        // Aparelho agregado do próprio app, que não está na lista: volta para a padrão.
        #expect(AppVolumeService.output(for: ["oculto"], default: "caixa", known: known) == "caixa")
        #expect(AppVolumeService.output(for: [], default: "caixa", known: known) == "caixa")
    }

    @Test func volumeWidgetJoinsTheRow() {
        #expect(NookItem(widget: .volume) == .volume)
        #expect(NookLayout.parse(["volume"]) == [.volume])
    }
}

/// A remoção de um listener do CoreAudio recebe de novo a closure do Swift; aqui se confere que ela funciona.
/// Um aparelho agregado privado e vazio muda a lista de aparelhos só para este processo.
@Suite @MainActor struct AudioListenerTests {
    private final class Counter { var n = 0 }

    private func toggleDevices() async throws {
        var device = AudioObjectID(kAudioObjectUnknown)
        let composition: [String: Any] = [kAudioAggregateDeviceNameKey: "teste",
                                          kAudioAggregateDeviceUIDKey: "beiral-teste-" + UUID().uuidString,
                                          kAudioAggregateDeviceIsPrivateKey: true]
        try #require(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device) == noErr)
        try await Task.sleep(for: .milliseconds(300))
        AudioHardwareDestroyAggregateDevice(device)
        try await Task.sleep(for: .milliseconds(300))
    }

    @Test func releasingStopsTheCallbacks() async throws {
        let counter = Counter()
        var listener = CoreAudioProperty.listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices) { counter.n += 1 }
        #expect(listener != nil)
        try await toggleDevices()
        #expect(counter.n > 0)
        listener = nil
        let before = counter.n
        try await toggleDevices()
        #expect(counter.n == before)
    }
}
