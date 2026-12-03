import SwiftUI

/// Lightweight native SwiftUI Markdown block renderer (0 WebView memory!).
/// Renders headings, GFM tables, Mermaid flowcharts (pure SwiftUI), fenced code blocks,
/// blockquotes, lists, dividers, and inline markdown cleanly.
public struct MarkdownBlockView: View {
    public let markdown: String
    public let palette: ThemeEngine.Palette

    public init(markdown: String, palette: ThemeEngine.Palette) {
        self.markdown = markdown
        self.palette = palette
    }

    private enum Block: Identifiable {
        case heading(id: Int, level: Int, text: String)
        case code(id: Int, language: String, content: String)
        case mermaid(id: Int, content: String)
        case table(id: Int, headers: [String], rows: [[String]])
        case quote(id: Int, text: String)
        case bullet(id: Int, indent: Int, text: String)
        case divider(id: Int)
        case paragraph(id: Int, text: String)

        var id: Int {
            switch self {
            case .heading(let id, _, _),
                 .code(let id, _, _),
                 .mermaid(let id, _),
                 .table(let id, _, _),
                 .quote(let id, _),
                 .bullet(let id, _, _),
                 .divider(let id),
                 .paragraph(let id, _):
                return id
            }
        }
    }

    public var body: some View {
        let blocks = parseBlocks(markdown)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.Space.md) {
                ForEach(blocks) { block in
                    renderBlock(block)
                }
            }
            .padding(DS.Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func renderBlock(_ block: Block) -> some View {
        switch block {
        case .heading(_, let level, let text):
            inlineText(text)
                .font(.system(size: level == 1 ? 17 : (level == 2 ? 14.5 : 13), weight: .semibold))
                .foregroundColor(palette.textPrimary.swiftUIColor)
                .padding(.top, level == 1 ? DS.Space.sm : DS.Space.xs)
                .textSelection(.enabled)

        case .mermaid(_, let content):
            NativeMermaidDiagramView(source: content, palette: palette)

        case .table(_, let headers, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    // Header row
                    HStack(spacing: 0) {
                        ForEach(Array(headers.enumerated()), id: \.offset) { idx, cell in
                            inlineText(cell)
                                .font(DS.ui(DS.Text.caption, .semibold))
                                .foregroundColor(palette.textPrimary.swiftUIColor)
                                .padding(.horizontal, DS.Space.md)
                                .padding(.vertical, DS.Space.sm)
                                .frame(minWidth: 96, alignment: .leading)
                            if idx < headers.count - 1 {
                                Rectangle().fill(palette.hairlineBorder.swiftUIColor).frame(width: 1)
                            }
                        }
                    }
                    .background(palette.surfaceHover.swiftUIColor.opacity(0.65))

                    ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                        Rectangle().fill(palette.hairlineBorder.swiftUIColor).frame(height: 1)
                        HStack(spacing: 0) {
                            ForEach(0..<headers.count, id: \.self) { cIdx in
                                let val = cIdx < row.count ? row[cIdx] : ""
                                inlineText(val)
                                    .font(DS.ui(DS.Text.caption))
                                    .foregroundColor(palette.textSecondary.swiftUIColor)
                                    .padding(.horizontal, DS.Space.md)
                                    .padding(.vertical, DS.Space.sm)
                                    .frame(minWidth: 96, alignment: .leading)
                                    .textSelection(.enabled)
                                if cIdx < headers.count - 1 {
                                    Rectangle().fill(palette.hairlineBorder.swiftUIColor).frame(width: 1)
                                }
                            }
                        }
                        .background(rIdx % 2 == 1 ? palette.surfaceElevated.swiftUIColor.opacity(0.45) : Color.clear)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: DS.radiusSmall)
                        .stroke(palette.hairlineBorder.swiftUIColor, lineWidth: 1)
                )
                .cornerRadius(DS.radiusSmall)
            }

        case .code(_, let lang, let content):
            VStack(alignment: .leading, spacing: 0) {
                if !lang.isEmpty {
                    Text(lang)
                        .font(DS.ui(DS.Text.caption, .medium))
                        .foregroundColor(palette.textMuted.swiftUIColor)
                        .padding(.horizontal, DS.Space.md)
                        .padding(.top, DS.Space.sm)
                        .padding(.bottom, DS.Space.xxs)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(content)
                        .font(DS.code(DS.Text.caption))
                        .foregroundColor(palette.textPrimary.swiftUIColor)
                        .textSelection(.enabled)
                        .padding(.horizontal, DS.Space.md)
                        .padding(.vertical, DS.Space.md)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surfaceElevated.swiftUIColor)
            .overlay(
                RoundedRectangle(cornerRadius: DS.radiusSmall)
                    .stroke(palette.hairlineBorder.swiftUIColor, lineWidth: 1)
            )
            .cornerRadius(DS.radiusSmall)

        case .quote(_, let text):
            HStack(alignment: .top, spacing: DS.Space.md) {
                Rectangle()
                    .fill(palette.accent.swiftUIColor.opacity(0.6))
                    .frame(width: 2.5)
                inlineText(text)
                    .font(DS.ui(DS.Text.small))
                    .foregroundColor(palette.textSecondary.swiftUIColor)
                    .textSelection(.enabled)
            }
            .padding(.vertical, DS.Space.xxs)

        case .bullet(_, let indent, let text):
            HStack(alignment: .top, spacing: DS.Space.sm) {
                Text("•")
                    .font(DS.ui(DS.Text.small, .bold))
                    .foregroundColor(palette.accent.swiftUIColor)
                inlineText(text)
                    .font(DS.ui(DS.Text.small))
                    .foregroundColor(palette.textPrimary.swiftUIColor)
                    .textSelection(.enabled)
            }
            .padding(.leading, CGFloat(indent) * DS.Space.lg)

        case .divider:
            Rectangle()
                .fill(palette.hairlineBorder.swiftUIColor)
                .frame(height: 1)
                .padding(.vertical, DS.Space.xs)

        case .paragraph(_, let text):
            inlineText(text)
                .font(DS.ui(DS.Text.small))
                .foregroundColor(palette.textPrimary.swiftUIColor)
                .lineSpacing(3)
                .textSelection(.enabled)
        }
    }

    private func inlineText(_ raw: String) -> Text {
        if let attr = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attr)
        }
        return Text(raw)
    }

    private func parseTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private func parseBlocks(_ source: String) -> [Block] {
        var result: [Block] = []
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        var nextID = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code / Mermaid block
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                i += 1
                let body = codeLines.joined(separator: "\n")
                if lang.lowercased() == "mermaid" {
                    result.append(.mermaid(id: nextID, content: body))
                } else {
                    result.append(.code(id: nextID, language: lang, content: body))
                }
                nextID += 1
                continue
            }

            // GFM Table
            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                let headers = parseTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrim.isEmpty || !rowTrim.contains("|") { break }
                    rows.append(parseTableRow(rowTrim))
                    i += 1
                }
                result.append(.table(id: nextID, headers: headers, rows: rows))
                nextID += 1
                continue
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                result.append(.divider(id: nextID))
                nextID += 1
                i += 1
                continue
            }

            // Heading
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }.count
                if hashes <= 6 && trimmed.count > hashes && trimmed[trimmed.index(trimmed.startIndex, offsetBy: hashes)] == " " {
                    let text = String(trimmed.dropFirst(hashes + 1))
                    result.append(.heading(id: nextID, level: hashes, text: text))
                    nextID += 1
                    i += 1
                    continue
                }
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    let q = lines[i].trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces)
                    quoteLines.append(q)
                    i += 1
                }
                result.append(.quote(id: nextID, text: quoteLines.joined(separator: "\n")))
                nextID += 1
                continue
            }

            // Unordered list item
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let leadingSpaces = line.prefix { $0 == " " }.count
                let text = String(trimmed.dropFirst(2))
                result.append(.bullet(id: nextID, indent: leadingSpaces / 2, text: text))
                nextID += 1
                i += 1
                continue
            }

            // Paragraph
            var paraLines: [String] = [trimmed]
            i += 1
            while i < lines.count {
                let nextTrim = lines[i].trimmingCharacters(in: .whitespaces)
                if nextTrim.isEmpty || nextTrim.hasPrefix("#") || nextTrim.hasPrefix("```") || nextTrim.hasPrefix(">") || nextTrim.hasPrefix("- ") || nextTrim.hasPrefix("* ") || nextTrim == "---" || (nextTrim.contains("|") && i + 1 < lines.count && isTableSeparator(lines[i + 1])) {
                    break
                }
                paraLines.append(nextTrim)
                i += 1
            }
            result.append(.paragraph(id: nextID, text: paraLines.joined(separator: " ")))
            nextID += 1
        }

        return result
    }
}

/// Zero-WebView native SwiftUI Mermaid Flowchart visualizer (`flowchart LR/TD`, `graph LR/TD`)
/// with instant 120Hz rendering and a Source/Diagram toggle.
private struct NativeMermaidDiagramView: View {
    let source: String
    let palette: ThemeEngine.Palette

    @State private var showSource = false

    private struct Edge: Identifiable {
        let id: Int
        let from: String
        let label: String?
        let to: String
    }

    private var parsed: (horizontal: Bool, nodes: [String: String], edges: [Edge]) {
        let lines = source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let first = lines.first?.lowercased() ?? ""
        let horizontal = first.contains(" lr") || first.contains(" rl")

        var nodes: [String: String] = [:]
        var edges: [Edge] = []
        var idx = 0

        let nodeRegex = try? NSRegularExpression(pattern: #"([A-Za-z0-9_]+)\s*[\[\(\{]\"?([^\]\)\}\"]+)\"?[\]\)\}]"#)

        func registerNodes(in str: String) {
            guard let nodeRegex else { return }
            let ns = str as NSString
            for m in nodeRegex.matches(in: str, range: NSRange(location: 0, length: ns.length)) {
                let id = ns.substring(with: m.range(at: 1))
                let rawLabel = ns.substring(with: m.range(at: 2))
                    .replacingOccurrences(of: "<br/>", with: "\n")
                    .replacingOccurrences(of: "<br>", with: "\n")
                nodes[id] = rawLabel
            }
        }

        func extractNodeID(_ part: String) -> String {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            let idChars = trimmed.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            return String(idChars)
        }

        for line in lines.dropFirst() {
            if line.isEmpty || line.hasPrefix("%%") { continue }
            registerNodes(in: line)
            if line.contains("-->") {
                let parts = line.components(separatedBy: "-->")
                if parts.count >= 2 {
                    for p in 0..<(parts.count - 1) {
                        let lhs = extractNodeID(parts[p])
                        var rhsPart = parts[p + 1].trimmingCharacters(in: .whitespaces)
                        var edgeLabel: String?
                        if rhsPart.hasPrefix("|"), let endPipe = rhsPart.dropFirst().firstIndex(of: "|") {
                            edgeLabel = String(rhsPart[rhsPart.index(after: rhsPart.startIndex)..<endPipe])
                            rhsPart = String(rhsPart[rhsPart.index(after: endPipe)...]).trimmingCharacters(in: .whitespaces)
                        }
                        let rhs = extractNodeID(rhsPart)
                        if !lhs.isEmpty && !rhs.isEmpty {
                            if nodes[lhs] == nil { nodes[lhs] = lhs }
                            if nodes[rhs] == nil { nodes[rhs] = rhs }
                            edges.append(Edge(id: idx, from: lhs, label: edgeLabel, to: rhs))
                            idx += 1
                        }
                    }
                }
            }
        }
        return (horizontal, nodes, edges)
    }

    var body: some View {
        let graph = parsed
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: DS.Space.xs) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 10))
                        .foregroundColor(palette.accent.swiftUIColor)
                    Text("mermaid")
                        .font(DS.ui(DS.Text.caption, .semibold))
                        .foregroundColor(palette.textMuted.swiftUIColor)
                }
                Spacer()
                if !graph.edges.isEmpty {
                    Button(showSource ? "Diagram" : "Source") {
                        showSource.toggle()
                    }
                    .buttonStyle(.borderless)
                    .font(DS.ui(DS.Text.caption, .medium))
                    .foregroundColor(palette.accent.swiftUIColor)
                }
            }
            .padding(.horizontal, DS.Space.md)
            .padding(.vertical, DS.Space.sm)

            Rectangle().fill(palette.hairlineBorder.swiftUIColor).frame(height: 1)

            if showSource || graph.edges.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(source)
                        .font(DS.code(DS.Text.caption))
                        .foregroundColor(palette.textPrimary.swiftUIColor)
                        .textSelection(.enabled)
                        .padding(DS.Space.md)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: DS.Space.md) {
                        ForEach(graph.edges) { edge in
                            HStack(spacing: DS.Space.md) {
                                nodePill(graph.nodes[edge.from] ?? edge.from)
                                VStack(spacing: DS.Space.xxs) {
                                    if let label = edge.label {
                                        Text(label)
                                            .font(DS.ui(DS.Text.caption))
                                            .foregroundColor(palette.textMuted.swiftUIColor)
                                    }
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(palette.accent.swiftUIColor)
                                }
                                nodePill(graph.nodes[edge.to] ?? edge.to)
                            }
                        }
                    }
                    .padding(DS.Space.lg)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceElevated.swiftUIColor)
        .overlay(
            RoundedRectangle(cornerRadius: DS.radiusSmall)
                .stroke(palette.hairlineBorder.swiftUIColor, lineWidth: 1)
        )
        .cornerRadius(DS.radiusSmall)
    }

    private func nodePill(_ text: String) -> some View {
        Text(text)
            .font(DS.ui(DS.Text.small, .medium))
            .foregroundColor(palette.textPrimary.swiftUIColor)
            .multilineTextAlignment(.center)
            .padding(.horizontal, DS.Space.md)
            .padding(.vertical, DS.Space.sm)
            .background(
                RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                    .fill(palette.surfaceRaised.swiftUIColor)
                    .shadow(color: .black.opacity(palette.isDark ? 0.3 : 0.08), radius: 2, y: 1)
            )
    }
}
