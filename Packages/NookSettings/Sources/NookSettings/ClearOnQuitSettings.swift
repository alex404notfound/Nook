// Licensed under GPL-3.0. See LICENSE.

import Foundation

public struct ClearOnQuitSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var history = true
    public var siteData = true
    public var cache = true
    public var downloads = false
    public var exceptions: Set<String> = []

    public init() {}

    public var hasAnyCategory: Bool { history || siteData || cache || downloads }
}
