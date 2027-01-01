import Foundation
import IOKit

/// Tells the app straight away when a drive is attached or goes away.
public final class DriveArrivals {
    private let port: IONotificationPortRef
    private var iterators: [io_iterator_t] = []
    private let onChange: @Sendable () -> Void

    /// `onChange` is called on the main queue. Nil when macOS refuses.
    public init?(onChange: @escaping @Sendable () -> Void) {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        self.onChange = onChange
        IONotificationPortSetDispatchQueue(port, .main)

        let callback: IOServiceMatchingCallback = { context, iterator in
            DriveArrivals.drain(iterator)
            guard let context else { return }
            Unmanaged<DriveArrivals>.fromOpaque(context).takeUnretainedValue().onChange()
        }
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(
                port, kind, IOServiceMatching("IOBlockStorageDevice"), callback,
                Unmanaged.passUnretained(self).toOpaque(), &iterator) == kIOReturnSuccess
            else { continue }
            // Nothing is reported until the drives that are already there have been read.
            Self.drain(iterator)
            iterators.append(iterator)
        }
    }

    deinit {
        iterators.forEach { IOObjectRelease($0) }
        IONotificationPortDestroy(port)
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let entry = IOIteratorNext(iterator), entry != 0 { IOObjectRelease(entry) }
    }
}
