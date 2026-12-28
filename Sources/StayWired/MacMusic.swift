import Foundation

/// Pauses the Mac's "Now Playing" app. It is a pause, not a toggle, so it can never start playback.
enum MacMusic {
    private typealias SendCommand = @convention(c) (UInt32, CFDictionary?) -> Bool
    private static let send: SendCommand? = {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY),
              let symbol = dlsym(lib, "MRMediaRemoteSendCommand") else { return nil }
        return unsafeBitCast(symbol, to: SendCommand.self)
    }()

    @discardableResult static func pause() -> Bool {
        let pauseCommand: UInt32 = 1
        return send?(pauseCommand, nil) ?? false
    }
}
