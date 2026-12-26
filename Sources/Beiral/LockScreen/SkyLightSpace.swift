import AppKit

/// A window server Space above the lock screen, using the private SkyLight API. This is the only way to draw there:
/// macOS provides no public API. If the library or any function disappears in a new version, `shared` is `nil` and
/// nothing is shown.
@MainActor
final class SkyLightSpace {
    /// `BEIRAL_NO_SKYLIGHT` (only with BEIRAL_DEBUG=1) pretends the API is unavailable.
    static let shared: SkyLightSpace? = {
        let env = ProcessInfo.processInfo.environment
        if env["BEIRAL_DEBUG"] != nil, env["BEIRAL_NO_SKYLIGHT"] != nil { return nil }
        return SkyLightSpace()
    }()

    nonisolated static let library = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    /// Absolute Space level: above the lock screen.
    private static let lockScreenLevel: Int32 = 400

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Void
    private typealias AddWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void

    private let connection: Int32
    private let space: UInt64
    private let addWindows: AddWindows

    /// `library` only changes in tests.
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

    /// Move the window (already on screen) to the Space above the lock screen.
    func add(_ window: NSWindow) {
        // 7: remove the window from all other Spaces, regardless of type.
        addWindows(connection, space, [NSNumber(value: window.windowNumber)] as CFArray, 7)
    }
}
