import Foundation

/// 把 GitHub 版本說明（Markdown）整理成更新視窗要顯示的內容。
///
/// 只留「這一版改了什麼」：使用者已經裝好 Lisvo，安裝步驟、限制和檔案指紋到發佈頁再看。
public enum ReleaseNotes {
    public struct Line: Sendable, Equatable {
        public enum Kind: Sendable { case heading, bullet, text }
        public let kind: Kind
        /// 去掉行首記號、粗體與連結已轉成樣式的文字。
        public let text: AttributedString
    }

    public static func lines(from markdown: String) -> [Line] {
        var result: [Line] = []
        var inCode = false
        for raw in markdown.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode || line.isEmpty { continue }

            if line.hasPrefix("#") {
                let title = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                // 從安裝說明開始，後面都不是這一版的變更。
                if title.hasPrefix("安裝") { break }
                result.append(Line(kind: .heading, text: styled(title)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                result.append(Line(kind: .bullet, text: styled(String(line.dropFirst(2)))))
            } else {
                let text = line.hasPrefix(">") ? line.dropFirst().trimmingCharacters(in: .whitespaces) : line
                if !text.isEmpty { result.append(Line(kind: .text, text: styled(text))) }
            }
        }
        return result
    }

    private static func styled(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        // 粗體記號緊鄰中文標點時，Markdown 規則有時不認得，會留下「**」。
        while let marker = result.range(of: "**") { result.removeSubrange(marker) }
        return result
    }
}
