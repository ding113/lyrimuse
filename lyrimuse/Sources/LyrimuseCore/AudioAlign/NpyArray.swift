import Foundation

/// 读写 numpy `.npy`(只支持 float32 小端、C 顺序;模型目录里的前端常量表、测试向量都是这种)。
public struct NpyArray: Equatable, Sendable {
    public var shape: [Int]
    public var values: [Float]

    public init(shape: [Int], values: [Float]) {
        self.shape = shape
        self.values = values
    }

    public enum ReadError: Error, Equatable {
        case notNpy, unsupported(String), truncated
    }

    public static func read(_ url: URL) throws -> NpyArray {
        guard let data = FileIO.read(url) else { throw ReadError.notNpy }
        return try parse(data)
    }

    public static func parse(_ data: Data) throws -> NpyArray {
        let bytes = [UInt8](data)
        guard bytes.count >= 10, bytes[0] == 0x93, Array(bytes[1...5]) == Array("NUMPY".utf8) else { throw ReadError.notNpy }
        let major = bytes[6]
        let headerLength: Int
        let headerStart: Int
        if major == 1 {
            headerLength = Int(bytes[8]) | Int(bytes[9]) << 8
            headerStart = 10
        } else {
            guard bytes.count >= 12 else { throw ReadError.truncated }
            headerLength = Int(bytes[8]) | Int(bytes[9]) << 8 | Int(bytes[10]) << 16 | Int(bytes[11]) << 24
            headerStart = 12
        }
        guard bytes.count >= headerStart + headerLength else { throw ReadError.truncated }
        let header = String(decoding: bytes[headerStart..<(headerStart + headerLength)], as: UTF8.self)
        guard header.contains("'<f4'") || header.contains("\"<f4\"") else { throw ReadError.unsupported(header) }
        guard header.contains("'fortran_order': False") || header.contains("\"fortran_order\": false") else {
            throw ReadError.unsupported("fortran order")
        }
        guard let open = header.range(of: "("), let close = header.range(of: ")", range: open.upperBound..<header.endIndex) else {
            throw ReadError.unsupported(header)
        }
        let dims = header[open.upperBound..<close.lowerBound].split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let count = dims.reduce(1, *)
        let start = headerStart + headerLength
        guard bytes.count >= start + count * 4 else { throw ReadError.truncated }
        var values = [Float](repeating: 0, count: count)
        _ = values.withUnsafeMutableBytes { dst in
            data.copyBytes(to: dst, from: start..<(start + count * 4))
        }
        return NpyArray(shape: dims, values: values)
    }

    /// 写成 .npy(v1.0,float32 小端,C 顺序)。
    public func encoded() -> Data {
        let dims = shape.count == 1 ? "(\(shape[0]),)" : "(" + shape.map(String.init).joined(separator: ", ") + ")"
        var header = "{'descr': '<f4', 'fortran_order': False, 'shape': \(dims), }"
        let total = 10 + header.utf8.count + 1
        header += String(repeating: " ", count: (64 - total % 64) % 64) + "\n"
        var out = Data([0x93] + Array("NUMPY".utf8) + [1, 0])
        let len = UInt16(header.utf8.count)
        out.append(contentsOf: [UInt8(len & 0xFF), UInt8(len >> 8)])
        out.append(contentsOf: Array(header.utf8))
        values.withUnsafeBytes { out.append(contentsOf: $0) }
        return out
    }
}
