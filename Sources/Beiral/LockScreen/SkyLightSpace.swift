import AppKit

/// Um Space do servidor de janelas acima da tela de bloqueio, pela API privada do SkyLight.
/// É o único jeito de desenhar ali: o macOS não oferece API pública. Se a biblioteca ou qualquer função sumir
/// numa versão nova, `shared` é `nil` e nada é mostrado.
@MainActor
final class SkyLightSpace {
    /// `BEIRAL_NO_SKYLIGHT` (só com BEIRAL_DEBUG=1) finge que a API não existe.
    static let shared: SkyLightSpace? = {
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, env["BEIRAL_NO_SKYLIGHT"] != nil { return nil }
        return SkyLightSpace()
    }()

    nonisolated static let library = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    /// Nível absoluto do Space: acima da tela de bloqueio.
    private static let lockScreenLevel: Int32 = 400

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Void
    private typealias AddWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void

    private let connection: Int32
    private let space: UInt64
    private let addWindows: AddWindows

    /// `library` só muda nos testes.
    init?(library: String = SkyLightSpace.library) {
        guard let handle = dlopen(library, RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, as: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let main = symbol("SLSMainConnectionID", as: MainConnection.self),
              let create = symbol("SLSSpaceCreate", as: SpaceCreate.self),
              let setLevel = symbol("SLSSpaceSetAbsoluteLevel", as: SetLevel.self),
              let show = symbol("SLSShowSpaces", as: ShowSpaces.self),
              let add = symbol("SLSSpaceAddWindowsAndRemoveFromSpaces", as: AddWindows.self) else { return nil }
        connection = main()
        guard connection != 0 else { return nil }
        space = create(connection, 1, nil)
        guard space != 0, setLevel(connection, space, Self.lockScreenLevel) == 0 else { return nil }
        show(connection, [NSNumber(value: space)] as CFArray)
        addWindows = add
    }

    /// Move a janela (já na tela) para o Space acima do bloqueio.
    func add(_ window: NSWindow) {
        // 7: tira a janela dos outros Spaces, de qualquer tipo.
        addWindows(connection, space, [NSNumber(value: window.windowNumber)] as CFArray, 7)
    }
}
