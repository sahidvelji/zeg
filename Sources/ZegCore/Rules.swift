import Foundation

/// A `heard → meant` pair that a rule applied to a transcript.
package struct Replacement: Equatable, Sendable {
  /// The text as it appeared in the transcript.
  package let heard: String
  /// The text it was replaced with.
  package let meant: String

  package init(heard: String, meant: String) {
    self.heard = heard
    self.meant = meant
  }
}

/// A rule file that could not be parsed.
package struct RuleError: Error, Equatable, CustomStringConvertible {
  /// The file the rule came from, as given to ``RuleSet/parse(_:source:)``.
  package let source: String
  /// The 1-based line number of the rule.
  package let line: Int
  /// What is wrong with the line.
  package let reason: String

  package init(source: String, line: Int, reason: String) {
    self.source = source
    self.line = line
    self.reason = reason
  }

  package var description: String { "\(source):\(line): \(reason)" }
}

/// Replacement rules loaded from one or more TSV files.
///
/// Each non-blank line not starting with `#` is `heard<TAB>meant`,
/// optionally followed by `<TAB>regex`.
///
/// Phrase rules match whole words, ignoring case and punctuation,
/// in a single left-to-right pass where the longest phrase starting at a word wins.
/// Punctuation inside a match is dropped; punctuation around it is kept.
/// Regex rules then run in file order on the result, ignoring case;
/// `$1` in `meant` inserts the first capture group.
/// When two rules have the same `heard`, the later one wins.
package struct RuleSet {
  private struct PhraseRule {
    let words: [String]
    let meant: String
  }

  private struct RegexRule {
    let pattern: String
    let regex: NSRegularExpression
    let meant: String
  }

  /// Phrase rules keyed by their first word, longest phrase first.
  private let phrases: [String: [PhraseRule]]
  private let regexes: [RegexRule]

  /// A rule set with no rules, which leaves text unchanged.
  package static let empty = RuleSet()

  private init() {
    phrases = [:]
    regexes = []
  }

  /// Parses the rule files in order; rules in later files override earlier ones.
  package init(files: [(source: String, contents: String)]) throws {
    var phrasesByKey: [String: PhraseRule] = [:]
    var phraseOrder: [String] = []
    var regexesByPattern: [String: RegexRule] = [:]
    var regexOrder: [String] = []

    for file in files {
      // Accept files saved with a byte-order mark or Windows line endings.
      var contents = Substring(file.contents)
      if contents.first == "\u{FEFF}" { contents = contents.dropFirst() }
      let lines = contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      for (index, line) in lines.enumerated() {
        let location = (source: file.source, line: index + 1)
        guard let rule = try Self.parseLine(String(line), at: location) else { continue }
        switch rule {
        case .phrase(let phrase):
          let key = phrase.words.joined(separator: " ")
          if phrasesByKey.updateValue(phrase, forKey: key) == nil {
            phraseOrder.append(key)
          }
        case .regex(let regex):
          if regexesByPattern.updateValue(regex, forKey: regex.pattern) == nil {
            regexOrder.append(regex.pattern)
          }
        }
      }
    }

    phrases = Dictionary(
      grouping: phraseOrder.compactMap { phrasesByKey[$0] },
      by: { $0.words[0] }
    ).mapValues { $0.sorted { $0.words.count > $1.words.count } }
    regexes = regexOrder.compactMap { regexesByPattern[$0] }
  }

  /// Applies every rule to `text`, returning the result and the replacements made.
  package func apply(to text: String) -> (text: String, replacements: [Replacement]) {
    var replacements: [Replacement] = []
    var result = applyPhrases(to: text, recording: &replacements)
    for rule in regexes {
      result = Self.applyRegex(rule, to: result, recording: &replacements)
    }
    return (result, replacements)
  }

  // MARK: Parsing

  private enum ParsedRule {
    case phrase(PhraseRule)
    case regex(RegexRule)
  }

  private static func parseLine(
    _ line: String,
    at location: (source: String, line: Int)
  ) throws -> ParsedRule? {
    func fail(_ reason: String) -> RuleError {
      RuleError(source: location.source, line: location.line, reason: reason)
    }

    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }

    let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard columns.count == 2 || columns.count == 3 else {
      throw fail("expected heard<TAB>meant or heard<TAB>meant<TAB>regex")
    }
    let heard = columns[0].trimmingCharacters(in: .whitespaces)
    let meant = columns[1].trimmingCharacters(in: .whitespaces)
    guard !heard.isEmpty else { throw fail("heard is empty") }
    guard !meant.isEmpty else { throw fail("meant is empty") }

    guard columns.count == 3 else {
      let words = words(in: heard).map(\.normalized)
      guard !words.isEmpty else { throw fail("heard has no words") }
      return .phrase(PhraseRule(words: words, meant: meant))
    }

    let kind = columns[2].trimmingCharacters(in: .whitespaces)
    guard !kind.isEmpty else {
      throw fail("the third column is empty; remove the trailing tab or write \"regex\"")
    }
    guard kind == "regex" else {
      throw fail("unknown rule type \"\(kind)\"; the third column can only be \"regex\"")
    }
    let regex: NSRegularExpression
    do {
      regex = try NSRegularExpression(pattern: heard, options: [.caseInsensitive])
    } catch {
      throw fail("invalid regex: \(heard)")
    }
    if let group = highestGroupReference(in: meant), group > regex.numberOfCaptureGroups {
      throw fail(
        "meant uses $\(group), but the regex has \(regex.numberOfCaptureGroups) capture groups;"
          + " write \\$ for a literal $"
      )
    }
    return .regex(RegexRule(pattern: heard, regex: regex, meant: meant))
  }

  /// Returns the highest `$N` in a replacement template, ignoring escaped `\$`.
  private static func highestGroupReference(in template: String) -> Int? {
    var highest: Int?
    var characters = template.makeIterator()
    var pending = characters.next()
    while let character = pending {
      pending = characters.next()
      if character == "\\" {
        pending = characters.next()
      } else if character == "$" {
        var digits = ""
        while let next = pending, next.isASCII, next.isNumber {
          digits.append(next)
          pending = characters.next()
        }
        if let group = Int(digits) {
          highest = max(highest ?? group, group)
        }
      }
    }
    return highest
  }

  // MARK: Phrase rules

  private struct Word {
    let range: Range<String.Index>
    let normalized: String
  }

  /// Splits `text` into words: runs of letters, digits and apostrophes,
  /// without apostrophes at either end, so quoted phrases still match.
  private static func words(in text: String) -> [Word] {
    var words: [Word] = []
    var start: String.Index?
    for index in text.indices {
      let character = text[index]
      let isWordCharacter =
        character.isLetter || character.isNumber || character == "'"
        || character == "\u{2019}"
      if isWordCharacter {
        if start == nil { start = index }
      } else if let wordStart = start {
        words += word(in: text, range: wordStart..<index).map { [$0] } ?? []
        start = nil
      }
    }
    if let wordStart = start {
      words += word(in: text, range: wordStart..<text.endIndex).map { [$0] } ?? []
    }
    return words
  }

  private static func word(in text: String, range: Range<String.Index>) -> Word? {
    let isApostrophe: (Character) -> Bool = { $0 == "'" || $0 == "\u{2019}" }
    var range = range
    while !range.isEmpty, isApostrophe(text[range.lowerBound]) {
      range = text.index(after: range.lowerBound)..<range.upperBound
    }
    while !range.isEmpty, isApostrophe(text[text.index(before: range.upperBound)]) {
      range = range.lowerBound..<text.index(before: range.upperBound)
    }
    guard !range.isEmpty else { return nil }
    let normalized = text[range].lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    return Word(range: range, normalized: normalized)
  }

  private func applyPhrases(to text: String, recording replacements: inout [Replacement]) -> String
  {
    let words = Self.words(in: text)
    var result = ""
    var copiedUpTo = text.startIndex
    var index = 0
    while index < words.count {
      guard let rule = longestMatch(in: words, at: index) else {
        index += 1
        continue
      }
      let end = index + rule.words.count - 1
      let span = words[index].range.lowerBound..<words[end].range.upperBound
      result += text[copiedUpTo..<span.lowerBound]
      result += rule.meant
      replacements.append(Replacement(heard: String(text[span]), meant: rule.meant))
      copiedUpTo = span.upperBound
      index = end + 1
    }
    result += text[copiedUpTo...]
    return result
  }

  private func longestMatch(in words: [Word], at index: Int) -> PhraseRule? {
    phrases[words[index].normalized]?.first { rule in
      index + rule.words.count <= words.count
        && zip(rule.words, words[index...]).allSatisfy { $0 == $1.normalized }
    }
  }

  // MARK: Regex rules

  private static func applyRegex(
    _ rule: RegexRule,
    to text: String,
    recording replacements: inout [Replacement]
  ) -> String {
    let whole = NSRange(text.startIndex..., in: text)
    let matches = rule.regex.matches(in: text, range: whole)
    guard !matches.isEmpty else { return text }

    let source = text as NSString
    let result = NSMutableString()
    var copiedUpTo = 0
    for match in matches {
      let meant = rule.regex.replacementString(
        for: match,
        in: text,
        offset: 0,
        template: rule.meant
      )
      result.append(source.substring(with: NSRange(copiedUpTo..<match.range.location)))
      result.append(meant)
      replacements.append(Replacement(heard: source.substring(with: match.range), meant: meant))
      copiedUpTo = match.range.location + match.range.length
    }
    result.append(source.substring(from: copiedUpTo))
    return result as String
  }
}
