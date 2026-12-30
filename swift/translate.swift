// Translates on this Mac with Apple's Translation framework.
//
// Usage: translate LANGUAGE, such as "es".
// Reads one JSON object a line, {"id": 1, "text": "…"}, and answers each with
// {"id": 1, "text": "…"} or {"id": 1, "error": "…"}. It uses only languages
// that are already installed, and never the network.
import Foundation
import NaturalLanguage
import Translation

struct Request: Decodable { let id: Int; let text: String }
struct Answer: Encodable { let id: Int; var text: String?; var error: String? }

/// What must come through unchanged: code in backticks and addresses.
let kept = try! NSRegularExpression(pattern: "`[^`]+`|https?://[^)\\s]+")
/// The Markdown in front of the words of a line, and the words.
let lead = try! NSRegularExpression(
  pattern: "^(\\s*(?:(?:[-*+]|\\d+[.)]|>|#{1,6})\\s+)*)(.*)$")

func matches(_ regex: NSRegularExpression, _ s: String) -> [String] {
  regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).map {
    String(s[Range($0.range, in: s)!])
  }
}

func split(_ line: String) -> (String, String) {
  guard let m = lead.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
    let a = Range(m.range(at: 1), in: line), let b = Range(m.range(at: 2), in: line)
  else { return ("", line) }
  return (String(line[a]), String(line[b]))
}

@main struct Main {
  static func main() async {
    guard CommandLine.arguments.count == 2 else { exit(2) }
    let target = Locale.Language(identifier: CommandLine.arguments[1])
    var sessions: [String: TranslationSession] = [:]
    setvbuf(stdout, nil, _IOLBF, 0)

    /// The session for the language of a text, or nil if it needs none.
    func session(for text: String) async throws -> TranslationSession? {
      let guess = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? "en"
      if guess == target.languageCode?.identifier { return nil }
      for code in [guess, "en"] {
        if let open = sessions[code] { return open }
        let source = Locale.Language(identifier: code)
        if await LanguageAvailability().status(from: source, to: target) == .installed {
          sessions[code] = TranslationSession(installedSource: source, target: target)
          return sessions[code]
        }
      }
      throw CocoaError(.featureUnsupported)
    }

    func translate(_ text: String) async throws -> String {
      guard let session = try await session(for: text) else { return text }
      var lines = text.components(separatedBy: "\n")
      var code = false
      var asked: [TranslationSession.Request] = []
      var place: [String: (line: Int, cell: Int?)] = [:]
      var cells: [Int: [String]] = [:]
      func ask(_ words: String, _ line: Int, _ cell: Int?) {
        guard words.contains(where: \.isLetter) else { return }
        let id = "\(asked.count)"
        place[id] = (line, cell)
        asked.append(.init(sourceText: words, clientIdentifier: id))
      }
      for (i, line) in lines.enumerated() {
        let start = line.trimmingCharacters(in: .whitespaces)
        if start.hasPrefix("```") { code.toggle(); continue }
        if code { continue }
        if start.hasPrefix("|") {
          cells[i] = line.components(separatedBy: "|")
          for (c, cell) in cells[i]!.enumerated() {
            ask(cell.trimmingCharacters(in: .whitespaces), i, c)
          }
        } else {
          ask(split(line).1, i, nil)
        }
      }
      if asked.isEmpty { return text }
      for answer in try await session.translations(from: asked) {
        // Keep the original where code or an address did not survive.
        guard let id = answer.clientIdentifier, let at = place[id],
          matches(kept, answer.sourceText).sorted() == matches(kept, answer.targetText).sorted()
        else { continue }
        if let cell = at.cell {
          cells[at.line]![cell] = " \(answer.targetText) "
        } else {
          lines[at.line] = split(lines[at.line]).0 + answer.targetText
        }
      }
      for (i, row) in cells { lines[i] = row.joined(separator: "|") }
      return lines.joined(separator: "\n")
    }

    while let line = readLine() {
      guard let request = try? JSONDecoder().decode(Request.self, from: Data(line.utf8))
      else { continue }
      var answer = Answer(id: request.id)
      do {
        answer.text = try await translate(request.text)
      } catch let error as CocoaError where error.code == .featureUnsupported {
        answer.error = "not-installed"
      } catch {
        answer.error = "\(error)"
      }
      print(String(decoding: try! JSONEncoder().encode(answer), as: UTF8.self))
    }
  }
}
