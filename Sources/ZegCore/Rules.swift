import Foundation

/// A replacement rule as written in its file, so a replacement can be traced to it.
package struct Rule: Codable, Equatable, Sendable {
  /// The `heard` column: a phrase, or a regex when ``regex`` is true.
  package let heard: String
  /// The `meant` column as written, escapes included;
  /// for a regex rule, a template that may use `$1`.
  package let meant: String
  /// Whether this is a regex rule.
  package let regex: Bool
  /// The file the rule came from, as given to ``RuleSet/init(files:)``.
  package let file: String

  package init(heard: String, meant: String, regex: Bool, file: String) {
    self.heard = heard
    self.meant = meant
    self.regex = regex
    self.file = file
  }
}

/// A `heard → meant` pair that a rule applied to a transcript.
package struct Replacement: Codable, Equatable, Sendable {
  /// The text as it appeared in the transcript.
  package let heard: String
  /// The text it was replaced with.
  package let meant: String
  /// The rule that made the replacement.
  package let rule: Rule

  package init(heard: String, meant: String, rule: Rule) {
    self.heard = heard
    self.meant = meant
    self.rule = rule
  }
}

/// A rule file that could not be parsed.
package struct RuleError: Error, Equatable, CustomStringConvertible {
  /// The file the rule came from, as given to ``RuleSet/init(files:)``.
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
/// A match spans a sentence break (a line break, or `.`, `?`, `!` or `…` followed by whitespace)
/// only where `heard` has one too, so `mr. smith` matches "Mr. Smith".
/// Punctuation inside a match is dropped; punctuation around it is kept.
/// An empty `meant` deletes the phrase and tidies the punctuation and spacing around it,
/// unless it touches other text, as in "um.js" or "(um)".
///
/// Regex rules then run in file order on the result, ignoring case;
/// `$1` in `meant` inserts the first capture group.
/// Their columns keep their spaces exactly as written,
/// and an empty `meant` deletes only what the regex matched.
/// When two rules have the same `heard`, the later one wins.
///
/// In `meant`, `\n` is a line break and `\t` a tab, so a rule can insert a snippet;
/// `\\` is a backslash and `\$` a dollar sign.
/// Any other backslash is kept as written in a phrase rule,
/// and in a regex rule makes the next character literal.
package struct RuleSet {
  private struct PhraseRule {
    let words: [String]
    /// Whether each word follows a sentence break in `heard`, as in "mr. smith".
    let allowsBreakBefore: [Bool]
    let meant: String
    let rule: Rule
  }

  private struct RegexRule {
    let pattern: String
    let regex: NSRegularExpression
    let meant: String
    let rule: Rule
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

    // A regex that must start with "#" can escape it as "\#".
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }

    let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard columns.count != 1 else {
      throw fail(
        "expected heard<TAB>meant or heard<TAB>meant<TAB>regex;"
          + " a rule that deletes needs a tab after heard, which some editors strip"
      )
    }
    guard columns.count <= 3 else {
      throw fail("expected heard<TAB>meant or heard<TAB>meant<TAB>regex")
    }

    guard columns.count == 3 else {
      let heard = columns[0].trimmingCharacters(in: .whitespaces)
      let meant = columns[1].trimmingCharacters(in: .whitespaces)
      guard !heard.isEmpty else { throw fail("heard is empty") }
      let words = words(in: heard)
      guard !words.isEmpty else { throw fail("heard has no words") }
      return .phrase(
        PhraseRule(
          words: words.map(\.normalized),
          allowsBreakBefore: words.map(\.startsSentence),
          meant: unescape(meant, isTemplate: false),
          rule: Rule(heard: heard, meant: meant, regex: false, file: location.source)
        )
      )
    }

    // Spaces in a regex rule are significant, so its columns are not trimmed.
    let heard = columns[0]
    let meant = columns[1]
    guard !heard.isEmpty else { throw fail("heard is empty") }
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
    let template = unescape(meant, isTemplate: true)
    if let group = missingGroupReference(in: template, groupCount: regex.numberOfCaptureGroups) {
      throw fail(
        "meant uses $\(group), but the regex has \(regex.numberOfCaptureGroups) capture"
          + " group\(regex.numberOfCaptureGroups == 1 ? "" : "s"); write \\$ for a literal $"
      )
    }
    return .regex(
      RegexRule(
        pattern: heard,
        regex: regex,
        meant: template,
        rule: Rule(heard: heard, meant: meant, regex: true, file: location.source)
      )
    )
  }

  /// Turns `\n` and `\t` in a meant column into a line break and a tab.
  ///
  /// For a phrase rule, `\\` and `\$` become `\` and `$`, and any other backslash stays.
  /// A regex rule's template keeps every other escape, `\\` and `\$` included,
  /// for NSRegularExpression, which reads a backslash as making the next character literal;
  /// a trailing backslash is escaped so it stays.
  /// Escapes are read left to right, so `\\n` is a backslash followed by `n`.
  /// Like NSRegularExpression, it reads Unicode scalars, so a combining mark
  /// after a backslash is what the backslash escapes.
  private static func unescape(_ meant: String, isTemplate: Bool) -> String {
    var result = String.UnicodeScalarView()
    var scalars = meant.unicodeScalars.makeIterator()
    while let scalar = scalars.next() {
      guard scalar == "\\" else {
        result.append(scalar)
        continue
      }
      guard let next = scalars.next() else {
        // A template would drop a trailing backslash, so escape it to keep it as written.
        result.append(contentsOf: isTemplate ? "\\\\".unicodeScalars : "\\".unicodeScalars)
        break
      }
      switch next {
      case "n": result.append("\n")
      case "t": result.append("\t")
      case "\\", "$":
        // NSRegularExpression reads these escapes itself, giving the same result.
        if isTemplate { result.append(scalar) }
        result.append(next)
      default:
        result.append(scalar)
        result.append(next)
      }
    }
    return String(result)
  }

  /// Returns the first `$N` in a replacement template that names a missing capture group,
  /// ignoring escaped `\$`.
  ///
  /// Like NSRegularExpression, it reads up to as many digits as the group count has,
  /// at least one, so with 1 group `$12` is group 1 followed by "2",
  /// and with 10 groups `$11` is a missing group 11.
  private static func missingGroupReference(in template: String, groupCount: Int) -> Int? {
    let maxDigits = String(groupCount).count
    var scalars = template.unicodeScalars.makeIterator()
    var pending = scalars.next()
    while let scalar = pending {
      pending = scalars.next()
      if scalar == "\\" {
        pending = scalars.next()
      } else if scalar == "$" {
        var group: Int?
        var digits = 0
        while digits < maxDigits, let next = pending, let digit = asciiDigit(next) {
          group = (group ?? 0) * 10 + digit
          digits += 1
          pending = scalars.next()
        }
        if let group, group > groupCount { return group }
      }
    }
    return nil
  }

  private static func asciiDigit(_ scalar: Unicode.Scalar) -> Int? {
    ("0"..."9").contains(scalar) ? Int(scalar.value - Unicode.Scalar("0").value) : nil
  }

  // MARK: Phrase rules

  private struct Word {
    let range: Range<String.Index>
    let normalized: String
    /// Whether this is the first word or follows a sentence break.
    let startsSentence: Bool
  }

  /// Splits `text` into words: runs of letters, digits and apostrophes,
  /// without apostrophes at either end, so quoted phrases still match.
  private static func words(in text: String) -> [Word] {
    var ranges: [Range<String.Index>] = []
    var start: String.Index?
    for index in text.indices {
      let character = text[index]
      let isWordCharacter =
        character.isLetter || character.isNumber || isApostrophe(character)
      if isWordCharacter {
        if start == nil { start = index }
      } else if let wordStart = start {
        ranges += trimmingApostrophes(wordStart..<index, in: text).map { [$0] } ?? []
        start = nil
      }
    }
    if let wordStart = start {
      ranges += trimmingApostrophes(wordStart..<text.endIndex, in: text).map { [$0] } ?? []
    }

    var previousEnd: String.Index?
    return ranges.map { range in
      defer { previousEnd = range.upperBound }
      return Word(
        range: range,
        normalized: text[range].lowercased().replacingOccurrences(of: "\u{2019}", with: "'"),
        startsSentence: previousEnd.map { isSentenceBreak(text[$0..<range.lowerBound]) } ?? true
      )
    }
  }

  private static func isApostrophe(_ character: Character) -> Bool {
    character == "'" || character == "\u{2019}"
  }

  private static func trimmingApostrophes(
    _ range: Range<String.Index>,
    in text: String
  ) -> Range<String.Index>? {
    var range = range
    while !range.isEmpty, isApostrophe(text[range.lowerBound]) {
      range = text.index(after: range.lowerBound)..<range.upperBound
    }
    while !range.isEmpty, isApostrophe(text[text.index(before: range.upperBound)]) {
      range = range.lowerBound..<text.index(before: range.upperBound)
    }
    return range.isEmpty ? nil : range
  }

  /// Whether the text between two words ends a sentence or line, as in "done. Next".
  /// A terminator without whitespace, as in "node.js", is not a break.
  private static func isSentenceBreak(_ gap: Substring) -> Bool {
    guard !gap.contains(where: \.isNewline) else { return true }
    guard let terminator = gap.lastIndex(where: isSentenceTerminator) else { return false }
    return gap[terminator...].contains(where: \.isWhitespace)
  }

  private static func isSentenceTerminator(_ character: Character) -> Bool {
    ".?!\u{2026}".contains(character)
  }

  private func applyPhrases(to text: String, recording replacements: inout [Replacement]) -> String
  {
    let words = Self.words(in: text)
    var result = ""
    var copiedUpTo = text.startIndex
    // Set when a deletion removed the capitalized first word of a sentence,
    // so the word copied next is capitalized if it is a lowercase word.
    var capitalizeNext = false
    // Set while deletions have removed everything since the start of a sentence.
    var atSentenceStart = false

    func copyText(upTo end: String.Index) {
      var chunk = text[copiedUpTo..<end]
      copiedUpTo = end
      if chunk.contains(where: { !$0.isWhitespace }) { atSentenceStart = false }
      if capitalizeNext, let start = chunk.firstIndex(where: { !$0.isWhitespace }) {
        capitalizeNext = false
        // Leave "3pm", "eBay" and emoji as they are.
        let word = chunk[start...].prefix(while: \.isLetter)
        if !word.isEmpty, !word.contains(where: \.isUppercase) {
          result += chunk[..<start]
          result += chunk[start].uppercased()
          chunk = chunk[chunk.index(after: start)...]
        }
      }
      result += chunk
    }

    /// Tidies around a deleted phrase, given the text after it and the word that follows.
    func deletePhrase(startsSentence: Bool, capitalized: Bool, after: Substring, next: Word?) {
      if next != nil, !Self.isSentenceBreak(after) {
        if startsSentence {
          // Take the commas and spaces after it: "Um, so we" → "So we".
          atSentenceStart = true
          if capitalized { capitalizeNext = true }
        } else if after.contains(",") {
          // A filler between commas goes with both: "Is it, um, ready?" → "Is it ready?"
          trimCommasAndSpaces()
          result += " "
        }
        copiedUpTo = after.firstIndex { !$0.isWhitespace && $0 != "," } ?? after.endIndex
      } else if startsSentence {
        // The phrase is a whole sentence: "Done. Um. Next" → "Done. Next".
        // Keep a line break that followed it, unless one precedes it already.
        let lastVisible = after.lastIndex { !$0.isWhitespace }
        let trailingSpace = after[(lastVisible.map(after.index(after:)) ?? after.startIndex)...]
        let precedingSpace = result.reversed().prefix(while: \.isWhitespace)
        if precedingSpace.count == result.count {
          // Nothing but space precedes it, so nothing should.
          result = ""
        } else if next == nil
          || (trailingSpace.contains(where: \.isNewline)
            && !precedingSpace.contains(where: \.isNewline))
        {
          result.removeLast(precedingSpace.count)
          result += trailingSpace
        }
        copiedUpTo = next?.range.lowerBound ?? text.endIndex
        atSentenceStart = true
        if capitalized { capitalizeNext = true }
      } else {
        // Take the comma and spaces before it: "I think, um." → "I think."
        trimCommasAndSpaces()
      }
    }

    /// Removes commas and spaces, but not line breaks, from the end of the result.
    func trimCommasAndSpaces() {
      while let character = result.last,
        character == "," || (character.isWhitespace && !character.isNewline)
      {
        result.removeLast()
      }
    }

    var index = 0
    while index < words.count {
      guard let rule = longestMatch(in: words, at: index) else {
        index += 1
        continue
      }
      let first = words[index]
      let last = words[index + rule.words.count - 1]
      let previous = index > 0 ? words[index - 1] : nil
      let next =
        words.indices.contains(index + rule.words.count)
        ? words[index + rule.words.count] : nil
      let before = text[(previous?.range.upperBound ?? text.startIndex)..<first.range.lowerBound]
      let after = text[last.range.upperBound..<(next?.range.lowerBound ?? text.endIndex)]
      let span = first.range.lowerBound..<last.range.upperBound

      // Delete only freestanding words: never the "um" in "um.js", "um-hmm" or "(um)".
      // Only sentence punctuation may follow directly, as in "um," or "um.".
      let touchesTextBefore = before.last.map { !$0.isWhitespace } ?? false
      let touchesTextAfter =
        (after.first.map { !$0.isWhitespace && !",.?!\u{2026}".contains($0) } ?? false)
        || (next != nil && !after.contains(where: \.isWhitespace))
      if rule.meant.isEmpty, touchesTextBefore || touchesTextAfter {
        index += 1
        continue
      }

      copyText(upTo: span.lowerBound)
      replacements.append(
        Replacement(heard: String(text[span]), meant: rule.meant, rule: rule.rule))
      copiedUpTo = span.upperBound
      index += rule.words.count

      guard rule.meant.isEmpty else {
        // Replacement text is kept exactly as written, never capitalized.
        result += rule.meant
        capitalizeNext = false
        atSentenceStart = false
        continue
      }

      deletePhrase(
        startsSentence: first.startsSentence || atSentenceStart,
        capitalized: text[span].first?.isUppercase == true,
        after: after,
        next: next
      )
    }
    copyText(upTo: text.endIndex)
    return result
  }

  private func longestMatch(in words: [Word], at index: Int) -> PhraseRule? {
    phrases[words[index].normalized]?.first { rule in
      index + rule.words.count <= words.count
        && zip(rule.words.indices, words[index...]).allSatisfy { position, word in
          word.normalized == rule.words[position]
            && (position == 0 || !word.startsSentence || rule.allowsBreakBefore[position])
        }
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
      replacements.append(
        Replacement(heard: source.substring(with: match.range), meant: meant, rule: rule.rule))
      copiedUpTo = match.range.location + match.range.length
    }
    result.append(source.substring(from: copiedUpTo))
    return result as String
  }
}
