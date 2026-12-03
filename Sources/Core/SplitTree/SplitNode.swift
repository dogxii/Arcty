import Foundation

public enum SplitAxis: String, Codable, Sendable {
    case horizontal // left | right
    case vertical   // top / bottom
}

public enum PreviewKind: String, Codable, Sendable {
    case markdown
    case image
    case pdf
    case quickLook
    case gitDiff
}

public struct PreviewTarget: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var kind: PreviewKind
    public var highlightLine: Int?

    public init(path: String, kind: PreviewKind, highlightLine: Int? = nil) {
        self.path = path
        self.kind = kind
        self.highlightLine = highlightLine
    }
}

public enum PaneContent: Codable, Equatable, Hashable, Sendable {
    case terminal(paneID: String)
    case preview(PreviewTarget)

    public var id: String {
        switch self {
        case .terminal(let paneID):
            return "term:\(paneID)"
        case .preview(let target):
            return "prev:\(target.kind.rawValue):\(target.path)"
        }
    }
}

/// Serializable recursive binary split tree supporting mixed Terminal & Preview leaves.
public indirect enum SplitNode: Codable, Equatable, Sendable {
    case leaf(id: String, content: PaneContent)
    case split(id: String, axis: SplitAxis, ratio: Double, first: SplitNode, second: SplitNode)

    public var nodeID: String {
        switch self {
        case .leaf(let id, _): return id
        case .split(let id, _, _, _, _): return id
        }
    }

    public var allTerminalPaneIDs: [String] {
        switch self {
        case .leaf(_, .terminal(let paneID)):
            return [paneID]
        case .leaf(_, .preview):
            return []
        case .split(_, _, _, let first, let second):
            return first.allTerminalPaneIDs + second.allTerminalPaneIDs
        }
    }

    public var allLeafIDs: [String] {
        switch self {
        case .leaf(let id, _):
            return [id]
        case .split(_, _, _, let first, let second):
            return first.allLeafIDs + second.allLeafIDs
        }
    }

    public func content(forLeafID targetID: String) -> PaneContent? {
        switch self {
        case .leaf(let id, let content):
            return id == targetID ? content : nil
        case .split(_, _, _, let first, let second):
            return first.content(forLeafID: targetID) ?? second.content(forLeafID: targetID)
        }
    }

    public func leafID(forPaneID paneID: String) -> String? {
        switch self {
        case .leaf(let id, .terminal(let candidate)):
            return candidate == paneID ? id : nil
        case .leaf:
            return nil
        case .split(_, _, _, let first, let second):
            return first.leafID(forPaneID: paneID) ?? second.leafID(forPaneID: paneID)
        }
    }

    public func splitting(
        leafID: String,
        axis: SplitAxis,
        newLeafID: String = UUID().uuidString.lowercased(),
        newContent: PaneContent,
        ratio: Double = 0.5
    ) -> SplitNode {
        switch self {
        case .leaf(let id, _) where id == leafID:
            return .split(
                id: UUID().uuidString.lowercased(),
                axis: axis,
                ratio: ratio,
                first: self,
                second: .leaf(id: newLeafID, content: newContent)
            )
        case .leaf:
            return self
        case .split(let id, let existingAxis, let existingRatio, let first, let second):
            return .split(
                id: id,
                axis: existingAxis,
                ratio: existingRatio,
                first: first.splitting(leafID: leafID, axis: axis, newLeafID: newLeafID, newContent: newContent, ratio: ratio),
                second: second.splitting(leafID: leafID, axis: axis, newLeafID: newLeafID, newContent: newContent, ratio: ratio)
            )
        }
    }

    /// Removes a leaf; collapses its parent split so the sibling takes full space.
    /// Returns nil if this leaf was the only node in the tree.
    public func removing(leafID: String) -> SplitNode? {
        switch self {
        case .leaf(let id, _):
            return id == leafID ? nil : self
        case .split(let id, let axis, let ratio, let first, let second):
            let newFirst = first.removing(leafID: leafID)
            let newSecond = second.removing(leafID: leafID)
            switch (newFirst, newSecond) {
            case (nil, nil):
                return nil
            case (let remaining?, nil):
                return remaining
            case (nil, let remaining?):
                return remaining
            case (let f?, let s?):
                return .split(id: id, axis: axis, ratio: ratio, first: f, second: s)
            }
        }
    }

    public func updatingRatio(splitID: String, ratio: Double) -> SplitNode {
        let clamped = min(max(ratio, 0.12), 0.88)
        switch self {
        case .leaf:
            return self
        case .split(let id, let axis, let existingRatio, let first, let second):
            if id == splitID {
                return .split(id: id, axis: axis, ratio: clamped, first: first, second: second)
            }
            return .split(
                id: id,
                axis: axis,
                ratio: existingRatio,
                first: first.updatingRatio(splitID: splitID, ratio: clamped),
                second: second.updatingRatio(splitID: splitID, ratio: clamped)
            )
        }
    }
}
