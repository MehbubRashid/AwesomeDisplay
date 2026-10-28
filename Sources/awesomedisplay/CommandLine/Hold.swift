import Foundation

/// Keeps the process alive for effects that macOS ties to its lifetime.
///
/// Two features here do not survive the process that created them:
///
/// * **Gamma tables.** CoreGraphics restores the calibrated ramp when the
///   process that called `CGSetDisplayTransferByTable` exits. A one-shot
///   command that sets gamma and returns has done nothing.
/// * **Virtual displays.** `CGVirtualDisplay` disconnects when released.
///
/// Rather than let either silently no-op, the commands that use them hold the
/// terminal and say so.
enum Hold {
    /// Block until Ctrl-C, or until `seconds` elapses if given.
    ///
    /// - Parameter message: what the effect is, so the "press Ctrl-C" line can
    ///   name it.
    static func untilInterrupted(
        seconds: Double?, message: String, onRelease: () -> Void
    ) {
        if let seconds {
            Thread.sleep(forTimeInterval: seconds)
            onRelease()
            return
        }

        print("")
        print(Output.styled("\(message) Press Ctrl-C to undo it.", .dim))

        let semaphore = DispatchSemaphore(value: 0)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        source.setEventHandler { semaphore.signal() }
        source.resume()
        // The dispatch source only sees the signal if the default handler is
        // out of the way.
        signal(SIGINT, SIG_IGN)
        semaphore.wait()

        print("")
        onRelease()
    }
}
