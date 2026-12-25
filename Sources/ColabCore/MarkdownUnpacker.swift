import Foundation

/// 本地 Markdown 解包结果（零算力费，用于将 MinerU 生成的含 Base64 插图大文件拆分为阅读版与 NotebookLM 版）。
public struct MarkdownUnpackResult: Sendable, Equatable {
    public let sourceURL: URL
    public let readingDirectoryURL: URL
    public let readingMarkdownURL: URL
    public let notebookLMURL: URL
    public let extractedImageCount: Int
    public let notebookLMBytes: Int

    public init(
        sourceURL: URL,
        readingDirectoryURL: URL,
        readingMarkdownURL: URL,
        notebookLMURL: URL,
        extractedImageCount: Int,
        notebookLMBytes: Int
    ) {
        self.sourceURL = sourceURL
        self.readingDirectoryURL = readingDirectoryURL
        self.readingMarkdownURL = readingMarkdownURL
        self.notebookLMURL = notebookLMURL
        self.extractedImageCount = extractedImageCount
        self.notebookLMBytes = notebookLMBytes
    }
}

public enum MarkdownUnpackerError: Error, LocalizedError, Sendable {
    case unreadableFile(String)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let msg): return "无法读取 Markdown 文件：\(msg)"
        case .writeFailed(let msg): return "写出解包文件失败：\(msg)"
        }
    }
}

/// 纯原生 Swift 本地后处理器：
/// 1. 生成 `<stem>_reading/<stem>_reading.md` + `images/img_001.ext`（还原全部插图为本地独立文件，适合 Typora/Obsidian/转 PDF/EPUB）
/// 2. 生成 `<stem>_NotebookLM.md`（剔除所有 Base64 图片，专供 NotebookLM 精准检索）
public enum MarkdownUnpacker {
    public static func unpack(sourceURL: URL) throws -> MarkdownUnpackResult {
        let resolvedSource = sourceURL.standardizedFileURL
        let text: String
        do {
            text = try String(contentsOf: resolvedSource, encoding: .utf8)
        } catch {
            throw MarkdownUnpackerError.unreadableFile(error.localizedDescription)
        }

        let stem = resolvedSource.deletingPathExtension().lastPathComponent
        let parentDir = resolvedSource.deletingLastPathComponent()
        let readDir = parentDir.appendingPathComponent("\(stem)_reading", isDirectory: true)
        let imgDir = readDir.appendingPathComponent("images", isDirectory: true)
        let readingMDURL = readDir.appendingPathComponent("\(stem)_reading.md", isDirectory: false)
        let notebookLMURL = parentDir.appendingPathComponent("\(stem)_NotebookLM.md", isDirectory: false)

        do {
            try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)
        } catch {
            throw MarkdownUnpackerError.writeFailed(error.localizedDescription)
        }

        // 1. 提取 data:image/...;base64,... 为独立图片文件，并生成阅读版 Markdown
        let dataURIPattern = #"data:image/([a-zA-Z0-9.+-]+);base64,([A-Za-z0-9+/=\s]+)"#
        let dataURIRegex = try! NSRegularExpression(pattern: dataURIPattern)
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = dataURIRegex.matches(in: text, range: fullRange)

        var readingOutput = ""
        readingOutput.reserveCapacity(min(text.utf8.count, 4 * 1024 * 1024))

        var cursor = 0
        var imageCount = 0

        for match in matches {
            let matchRange = match.range
            if matchRange.location > cursor {
                readingOutput.append(nsText.substring(with: NSRange(location: cursor, length: matchRange.location - cursor)))
            }

            let rawSubtype = nsText.substring(with: match.range(at: 1)).lowercased()
            let rawB64 = nsText.substring(with: match.range(at: 2))
                .replacingOccurrences(of: "\n", with: "")
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: " ", with: "")

            let ext: String
            switch rawSubtype {
            case "jpeg": ext = "jpg"
            case "svg+xml": ext = "svg"
            default: ext = rawSubtype
            }

            if let decoded = Data(base64Encoded: rawB64) {
                imageCount += 1
                let fileName = String(format: "img_%03d.%@", imageCount, ext)
                let fileURL = imgDir.appendingPathComponent(fileName, isDirectory: false)
                do {
                    try decoded.write(to: fileURL, options: .atomic)
                } catch {
                    throw MarkdownUnpackerError.writeFailed(error.localizedDescription)
                }
                readingOutput.append("images/\(fileName)")
            } else {
                readingOutput.append(nsText.substring(with: matchRange))
            }

            cursor = matchRange.location + matchRange.length
        }

        if cursor < nsText.length {
            readingOutput.append(nsText.substring(from: cursor))
        }

        // 2. 生成 NotebookLM 纯文本版（移除 Markdown/HTML 内嵌 Base64 图片标签并折叠多余空行）
        let mdImgRegex = try! NSRegularExpression(pattern: #"!\[[^\]]*\]\(data:image/[^)]+\)"#)
        let htmlImgRegex = try! NSRegularExpression(
            pattern: #"<img\b[^>]*data:image/[^>]*>"#,
            options: [.caseInsensitive]
        )
        let multiNewlineRegex = try! NSRegularExpression(pattern: #"\n{3,}"#)

        var cleanText = mdImgRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: ""
        )
        cleanText = htmlImgRegex.stringByReplacingMatches(
            in: cleanText,
            range: NSRange(location: 0, length: (cleanText as NSString).length),
            withTemplate: ""
        )
        cleanText = multiNewlineRegex.stringByReplacingMatches(
            in: cleanText,
            range: NSRange(location: 0, length: (cleanText as NSString).length),
            withTemplate: "\n\n"
        )

        let nbData = Data(cleanText.utf8)
        do {
            try readingOutput.write(to: readingMDURL, atomically: true, encoding: .utf8)
            try nbData.write(to: notebookLMURL, options: .atomic)
        } catch {
            throw MarkdownUnpackerError.writeFailed(error.localizedDescription)
        }

        return MarkdownUnpackResult(
            sourceURL: resolvedSource,
            readingDirectoryURL: readDir,
            readingMarkdownURL: readingMDURL,
            notebookLMURL: notebookLMURL,
            extractedImageCount: imageCount,
            notebookLMBytes: nbData.count
        )
    }
}
