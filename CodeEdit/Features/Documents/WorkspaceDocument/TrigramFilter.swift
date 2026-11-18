//
//  TrigramFilter.swift
//  CodeEdit
//
//  Created by Claude on 17/11/2026.
//

import Foundation

/// A Bloom filter of the trigrams (runs of three bytes) in a text file, used to skip files that can't contain a
/// search query.
///
/// Text is read as UTF-8 with ASCII letters lowercased, and trigrams containing a space or a control character
/// aren't stored. A file that contains the query contains every trigram of it, and the filter never misses a
/// trigram it was given, so it never rules out a file that matches. It can wrongly report a trigram as present
/// (about 2% of the time for each trigram), so a file it lets through may still not match.
///
/// A filter takes about a byte for each distinct trigram in the file, a small fraction of the size of the text.
struct TrigramFilter: Sendable {
    private static let bitsPerTrigram = 10
    private static let hashCount: UInt32 = 3

    /// For each byte: the byte with ASCII letters lowercased, or 0 if trigrams containing it aren't stored.
    private static let byteTable: [UInt8] = (0...255).map { byte -> UInt8 in
        switch byte {
        case 0...0x20, 0x7F:
            return 0
        case 0x41...0x5A:
            return UInt8(byte | 0x20)
        default:
            return UInt8(byte)
        }
    }

    private let words: [UInt64]

    /// The memory the filter's bits take.
    var byteCount: Int {
        words.count * MemoryLayout<UInt64>.size
    }

    /// Builds the filter of a file's UTF-8 bytes.
    init(utf8 bytes: UnsafeRawBufferPointer, scratch: inout Scratch) {
        scratch.collectTrigrams(in: bytes)
        let bitCount = max(64, (scratch.trigrams.count * Self.bitsPerTrigram + 63) / 64 * 64)
        var words = [UInt64](repeating: 0, count: bitCount / 64)
        for trigram in scratch.trigrams {
            _ = Self.forEachBit(of: trigram, bitCount: bitCount) { bit in
                words[bit >> 6] |= 1 << UInt64(bit & 63)
                return true
            }
        }
        self.words = words
    }

    /// Whether the file may contain every one of `trigrams`. Always `true` for an empty array.
    func mayContain(allOf trigrams: [UInt32]) -> Bool {
        let bitCount = words.count * 64
        return trigrams.allSatisfy { trigram in
            Self.forEachBit(of: trigram, bitCount: bitCount) { bit in
                words[bit >> 6] & (1 << UInt64(bit & 63)) != 0
            }
        }
    }

    /// The trigrams that every file containing `query` has. Empty when there are none, for example when the query
    /// is shorter than three characters; then every file has to be read.
    ///
    /// When case is ignored, only characters whose case can't differ between the query and a match are used:
    /// ASCII characters, which filters fold to lowercase, and characters without case, such as Arabic, Persian,
    /// Hebrew and CJK letters, digits, and most symbols.
    static func trigrams(in query: String, caseSensitive: Bool) -> [UInt32] {
        // The query's bytes as stored in filters, with 0 for each byte that can't be used.
        var values: [UInt32] = []
        for character in query {
            let isUsable = caseSensitive || character.isASCII || hasNoCase(character)
            for byte in String(character).utf8 {
                values.append(isUsable ? UInt32(byteTable[Int(byte)]) : 0)
            }
        }
        guard values.count >= 3 else { return [] }

        var trigrams = Set<UInt32>()
        for index in 2..<values.count where values[index - 2] != 0 && values[index - 1] != 0 && values[index] != 0 {
            trigrams.insert(values[index - 2] << 16 | values[index - 1] << 8 | values[index])
        }
        return Array(trigrams)
    }

    private static func hasNoCase(_ character: Character) -> Bool {
        let text = String(character)
        return character.lowercased() == text && character.uppercased() == text
    }

    /// Calls `body` with each bit that stands for `trigram` in a filter of `bitCount` bits. Stops and returns
    /// `false` as soon as `body` does.
    @inline(__always)
    private static func forEachBit(of trigram: UInt32, bitCount: Int, _ body: (Int) -> Bool) -> Bool {
        let first = mix(trigram)
        let step = mix(trigram ^ 0x9E37_79B9) | 1
        for round in 0..<hashCount {
            let hash = first &+ step &* round
            // Maps the hash onto the bits without the bias of `%`.
            if !body(Int((UInt64(hash) &* UInt64(bitCount)) >> 32)) {
                return false
            }
        }
        return true
    }

    /// The MurmurHash3 finalizer, which spreads every bit of the trigram over the whole hash.
    @inline(__always)
    private static func mix(_ value: UInt32) -> UInt32 {
        var hash = value
        hash ^= hash >> 16
        hash &*= 0x85EB_CA6B
        hash ^= hash >> 13
        hash &*= 0xC2B2_AE35
        hash ^= hash >> 16
        return hash
    }

    /// Working memory for building filters, reused from one file to the next.
    struct Scratch {
        /// A bit for every possible trigram, set for the ones already seen in the current file.
        private var seen: [UInt64] = []
        private(set) var trigrams: [UInt32] = []

        /// Collects the distinct trigrams of UTF-8 text into ``trigrams``.
        mutating func collectTrigrams(in bytes: UnsafeRawBufferPointer) {
            trigrams.removeAll(keepingCapacity: true)
            guard bytes.count >= 3 else { return }
            if seen.isEmpty {
                seen = [UInt64](repeating: 0, count: (1 << 24) / 64)
            }

            let table = TrigramFilter.byteTable
            var first = UInt32(table[Int(bytes[0])])
            var second = UInt32(table[Int(bytes[1])])
            for index in 2..<bytes.count {
                let third = UInt32(table[Int(bytes[index])])
                defer {
                    first = second
                    second = third
                }
                guard first != 0, second != 0, third != 0 else { continue }

                let trigram = first << 16 | second << 8 | third
                let word = Int(trigram >> 6)
                let bit = UInt64(1) << UInt64(trigram & 63)
                if seen[word] & bit == 0 {
                    seen[word] |= bit
                    trigrams.append(trigram)
                }
            }

            // Clears only what this file set, so the next file starts from an empty bitmap.
            for trigram in trigrams {
                seen[Int(trigram >> 6)] = 0
            }
        }
    }
}
