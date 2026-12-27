import Foundation

public struct IORate: Equatable, Sendable {
    public let bytesRead: Double
    public let bytesWritten: Double
    public let reads: Double
    public let writes: Double
    /// How long the average operation took, in seconds. Nil when there were none, or no
    /// time was recorded for them.
    public let readTime: Double?
    public let writeTime: Double?
    /// How many operations were in progress at once, on average.
    public let readQueue: Double
    public let writeQueue: Double

    public init(
        bytesRead: Double, bytesWritten: Double, reads: Double, writes: Double,
        readTime: Double? = nil, writeTime: Double? = nil, readQueue: Double = 0, writeQueue: Double = 0
    ) {
        self.bytesRead = bytesRead
        self.bytesWritten = bytesWritten
        self.reads = reads
        self.writes = writes
        self.readTime = readTime
        self.writeTime = writeTime
        self.readQueue = readQueue
        self.writeQueue = writeQueue
    }

    /// Nil when no time has passed or the counters restarted.
    init?(from old: IOCounters, to new: IOCounters, seconds: Double) {
        guard seconds > 0, new.bytesRead >= old.bytesRead, new.bytesWritten >= old.bytesWritten,
              new.reads >= old.reads, new.writes >= old.writes,
              new.readNanoseconds >= old.readNanoseconds, new.writeNanoseconds >= old.writeNanoseconds
        else { return nil }
        bytesRead = Double(new.bytesRead - old.bytesRead) / seconds
        bytesWritten = Double(new.bytesWritten - old.bytesWritten) / seconds
        reads = Double(new.reads - old.reads) / seconds
        writes = Double(new.writes - old.writes) / seconds

        // The time counters add up every operation, so overlapping ones count more than once.
        let reading = Double(new.readNanoseconds - old.readNanoseconds) / 1e9
        let writing = Double(new.writeNanoseconds - old.writeNanoseconds) / 1e9
        readTime = new.reads > old.reads && reading > 0 ? reading / Double(new.reads - old.reads) : nil
        writeTime = new.writes > old.writes && writing > 0 ? writing / Double(new.writes - old.writes) : nil
        readQueue = reading / seconds
        writeQueue = writing / seconds
    }
}

/// Turns the counters of each drive into rates per second between readings.
public struct RateMeter: Sendable {
    private var last: [UInt64: (time: Date, counters: IOCounters)] = [:]

    public init() {}

    /// The average rate since the last reading of the same drive. Nil for the first reading.
    public mutating func rate(drive id: UInt64, counters: IOCounters, at time: Date) -> IORate? {
        defer { last[id] = (time, counters) }
        return last[id].flatMap {
            IORate(from: $0.counters, to: counters, seconds: time.timeIntervalSince($0.time))
        }
    }
}
