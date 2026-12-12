import Foundation

enum FIT {
    static func encode(_ walk: Walk, heart: [HeartSample]) -> Data {
        var builder = Builder()
        let start = timestamp(walk.started)
        let end = timestamp(walk.exportEnd)
        let duration = scaled(walk.elapsed, by: 1_000)
        let elapsed = scaled(walk.exportEnd.timeIntervalSince(walk.started), by: 1_000)
        let distance = scaled(walk.distance, by: 100)

        let manufacturer: UInt32 = 255 // FIT's development manufacturer ID.
        let product: UInt32 = 0
        builder.define(0, message: 0, fields: [
            Field(0, .enum), Field(1, .uint16), Field(2, .uint16), Field(4, .uint32)
        ])
        builder.add(0, values: [4, manufacturer, product, start])

        builder.define(6, message: 23, fields: [
            Field(253, .uint32), Field(0, .uint8), Field(2, .uint16), Field(4, .uint16)
        ])
        builder.add(6, values: [start, 0, manufacturer, product])

        builder.define(1, message: 21, fields: [Field(253, .uint32), Field(0, .enum), Field(1, .enum)])
        let intervals = walk.exportIntervals
        var events: [(time: UInt32, type: UInt32)] = []
        for (index, interval) in intervals.enumerated() {
            let stop: UInt32 = index == intervals.count - 1 ? 4 : 1
            events.append((time: timestamp(interval.start), type: 0))
            events.append((time: timestamp(interval.end), type: stop))
        }
        if events.isEmpty {
            events = [(time: start, type: UInt32(0)), (time: end, type: UInt32(4))]
        }
        var pendingEvents = events[...]


        let records = trackRecords(walk, heart: heart)
        builder.define(2, message: 20, fields: [
            Field(253, .uint32), Field(0, .sint32), Field(1, .sint32), Field(2, .uint16),
            Field(3, .uint8), Field(5, .uint32)
        ])
        for time in records.keys.sorted() {
            while let event = pendingEvents.first, event.time <= time {
                builder.add(1, values: [event.time, 0, event.type])
                pendingEvents.removeFirst()
            }
            guard let record = records[time] else { continue }
            builder.add(2, values: [
                time,
                record.point.map { semicircles($0.coordinate.latitude) } ?? 0x7fff_ffff,
                record.point.map { semicircles($0.coordinate.longitude) } ?? 0x7fff_ffff,
                record.point?.altitude.map(altitude) ?? 0xffff,
                record.heart.map(UInt32.init) ?? 0xff,
                record.distance.map { scaled($0, by: 100) } ?? 0xffff_ffff
            ])
        }

        for event in pendingEvents { builder.add(1, values: [event.time, 0, event.type]) }

        builder.define(3, message: 19, fields: [
            Field(254, .uint16), Field(253, .uint32), Field(0, .enum), Field(1, .enum),
            Field(2, .uint32), Field(7, .uint32), Field(8, .uint32), Field(9, .uint32)
        ])
        builder.add(3, values: [0, end, 9, 1, start, elapsed, duration, distance])

        builder.define(4, message: 18, fields: [
            Field(253, .uint32), Field(0, .enum), Field(1, .enum), Field(2, .uint32),
            Field(5, .enum), Field(6, .enum), Field(7, .uint32), Field(8, .uint32), Field(9, .uint32),
            Field(25, .uint16), Field(26, .uint16)
        ])
        builder.add(4, values: [
            end, 8, 1, start, UInt32(walk.kind.fitSport), 0, elapsed, duration, distance, 0, 1
        ])

        builder.define(5, message: 34, fields: [
            Field(253, .uint32), Field(0, .uint32), Field(1, .uint16),
            Field(2, .enum), Field(3, .enum), Field(4, .enum)
        ])
        builder.add(5, values: [end, duration, 1, 0, 26, 1])
        return builder.file
    }

    private struct TrackRecord {
        var point: RoutePoint?
        var heart: Int?
        var distance: Double?
    }

    private static func trackRecords(_ walk: Walk, heart: [HeartSample]) -> [UInt32: TrackRecord] {
        var records: [UInt32: TrackRecord] = [
            timestamp(walk.started): TrackRecord(distance: 0)
        ]
        let intervals = walk.exportIntervals
        let last = timestamp(intervals.last?.end ?? walk.exportEnd)
        if walk.editedDistance == nil { records[last] = TrackRecord(distance: walk.distance) }
        for point in walk.exportPoints(until: walk.exportEnd) {
            let time = timestamp(point.date)
            records[time, default: TrackRecord()].point = point
            records[time, default: TrackRecord()].distance = point.distance
        }
        if walk.editedDistance != nil { records[last, default: TrackRecord()].distance = walk.distance }
        for sample in heart.map(walk.exportHeart) where intervals.contains(where: { $0.contains(sample.date) })
            && (1...254).contains(sample.bpm) {
            records[timestamp(sample.date), default: TrackRecord()].heart = sample.bpm
        }
        return records
    }

    private static func timestamp(_ date: Date) -> UInt32 {
        scaled(date.timeIntervalSince1970 - 631_065_600, by: 1)
    }

    private static func scaled(_ value: Double, by factor: Double) -> UInt32 {
        UInt32(min(max(0, (value * factor).rounded(.down)), Double(UInt32.max - 1)))
    }

    private static func semicircles(_ degrees: Double) -> UInt32 {
        let value = Int64((degrees * (2_147_483_648 / 180)).rounded())
        return UInt32(bitPattern: Int32(clamping: value))
    }

    private static func altitude(_ meters: Double) -> UInt32 {
        UInt32(min(65_534, max(0, ((meters + 500) * 5).rounded())))
    }

    private enum Base: UInt8 {
        case `enum` = 0, uint8 = 2, uint16 = 0x84, sint32 = 0x85, uint32 = 0x86

        var size: Int {
            switch self {
            case .enum, .uint8: return 1
            case .uint16: return 2
            case .sint32, .uint32: return 4
            }
        }
    }

    private struct Field {
        let number: UInt8
        let base: Base

        init(_ number: UInt8, _ base: Base) {
            self.number = number
            self.base = base
        }
    }

    private struct Builder {
        var payload = Data()
        var definitions: [UInt8: [Field]] = [:]

        mutating func define(_ local: UInt8, message: UInt16, fields: [Field]) {
            definitions[local] = fields
            payload.append(contentsOf: [0x40 | local, 0, 0])
            payload.appendLittleEndian(message)
            payload.append(UInt8(fields.count))
            for field in fields {
                payload.append(contentsOf: [field.number, UInt8(field.base.size), field.base.rawValue])
            }
        }

        mutating func add(_ local: UInt8, values: [UInt32]) {
            guard let fields = definitions[local] else { return }
            precondition(fields.count == values.count)
            payload.append(local)
            for (field, value) in zip(fields, values) {
                switch field.base.size {
                case 1: payload.append(UInt8(truncatingIfNeeded: value))
                case 2: payload.appendLittleEndian(UInt16(truncatingIfNeeded: value))
                default: payload.appendLittleEndian(value)
                }
            }
        }

        var file: Data {
            var bytes = Data([14, 0x10])
            bytes.appendLittleEndian(UInt16(2_100))
            bytes.appendLittleEndian(UInt32(payload.count))
            bytes.append(contentsOf: Data(".FIT".utf8))
            bytes.appendLittleEndian(FIT.crc(bytes))
            bytes.append(payload)
            bytes.appendLittleEndian(FIT.crc(bytes))
            return bytes
        }
    }

    private static func crc(_ data: Data) -> UInt16 {
        var value: UInt16 = 0
        for byte in data {
            value ^= UInt16(byte)
            for _ in 0..<8 {
                value = value & 1 == 1 ? (value >> 1) ^ 0xa001 : value >> 1
            }
        }
        return value
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}
