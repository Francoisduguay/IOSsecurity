import Foundation

extension Data {
    /// `value` as bytes, most significant first (big-endian, the usual "network order").
    init<T: FixedWidthInteger & UnsignedInteger>(bigEndian value: T) {
        self.init(Swift.withUnsafeBytes(of: value.bigEndian) { Array($0) })
    }

    /// Reads a big-endian number from the first bytes, or returns nil if there are too few bytes.
    func readBigEndian<T: FixedWidthInteger & UnsignedInteger>(_ type: T.Type) -> T? {
        guard count >= MemoryLayout<T>.size else {
            return nil
        }
        return prefix(MemoryLayout<T>.size).reduce(T(0)) { $0 << 8 | T($1) }
    }
}
