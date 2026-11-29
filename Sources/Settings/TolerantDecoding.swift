// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension KeyedDecodingContainer {
    /// Decodes `key`, or returns `fallback` when it is missing or invalid (tolerant settings decoding).
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }

    func optional<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }
}
