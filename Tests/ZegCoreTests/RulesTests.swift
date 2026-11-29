import Testing
import ZegCore

/// Builds a rule set from one file's contents.
private func rules(_ contents: String) throws -> RuleSet {
  try RuleSet(files: [(source: "rules.tsv", contents: contents)])
}

/// A rule as ``rules(_:)`` parses it from rules.tsv.
private func rule(_ heard: String, _ meant: String, regex: Bool = false) -> Rule {
  Rule(heard: heard, meant: meant, regex: regex, file: "rules.tsv")
}

@Suite struct PhraseRuleTests {
  @Test(arguments: [
    ("I use dynamo db daily.", "I use DynamoDB daily."),
    ("Dynamo DB is up.", "DynamoDB is up."),
    ("DYNAMO db", "DynamoDB"),
    ("Use dynamo-db now", "Use DynamoDB now"),
    ("dynamodb stays", "dynamodb stays"),
    ("The dynamo dbs are", "The dynamo dbs are"),
  ])
  func matchesWholeWordsIgnoringCase(input: String, expected: String) throws {
    let set = try rules("dynamo db\tDynamoDB")
    #expect(set.apply(to: input).text == expected)
  }

  @Test func dropsPunctuationInsideAMatchAndKeepsItAround() throws {
    let set = try rules("go land sea island\tgolangci-lint")
    let result = set.apply(to: "Run Go, land sea Island. Then commit.")
    #expect(result.text == "Run golangci-lint. Then commit.")
    #expect(
      result.replacements == [
        Replacement(
          heard: "Go, land sea Island", meant: "golangci-lint",
          rule: rule("go land sea island", "golangci-lint"))
      ])
  }

  @Test func prefersTheLongestPhraseAtAWord() throws {
    let set = try rules(
      """
      far gate\tFargate
      far gate task\tFargate task definition
      """
    )
    #expect(set.apply(to: "a far gate task here").text == "a Fargate task definition here")
    #expect(set.apply(to: "a far gate there").text == "a Fargate there")
  }

  @Test func replacesInOnePassWithoutCascading() throws {
    let set = try rules(
      """
      cat\tdog
      dog\tbird
      """
    )
    #expect(set.apply(to: "cat and dog").text == "dog and bird")
  }

  @Test func treatsCurlyAndStraightApostrophesAlike() throws {
    let set = try rules("it's fine\tit is fine")
    #expect(set.apply(to: "Well it\u{2019}s fine.").text == "Well it is fine.")
  }

  @Test(arguments: ["say 'git hub' now", "say \u{2018}git hub\u{2019} now"])
  func matchesInsideQuotes(input: String) throws {
    let set = try rules("git hub\tGitHub")
    #expect(set.apply(to: input).text.contains("GitHub"))
  }

  @Test func recordsEveryReplacementInOrder() throws {
    let set = try rules(
      """
      sqs\tSQS
      s three\tS3
      """
    )
    let result = set.apply(to: "From sqs to S three and sqs.")
    #expect(result.text == "From SQS to S3 and SQS.")
    #expect(
      result.replacements == [
        Replacement(heard: "sqs", meant: "SQS", rule: rule("sqs", "SQS")),
        Replacement(heard: "S three", meant: "S3", rule: rule("s three", "S3")),
        Replacement(heard: "sqs", meant: "SQS", rule: rule("sqs", "SQS")),
      ]
    )
  }

  @Test(arguments: [
    ("I use git. Hub is down", "I use git. Hub is down"),
    ("Is it git? Hub, maybe", "Is it git? Hub, maybe"),
    ("Try git! Hub", "Try git! Hub"),
    ("Wait for git\u{2026} hub", "Wait for git\u{2026} hub"),
    ("I use git\nHub is down", "I use git\nHub is down"),
    ("I use git, hub", "I use GitHub"),
    ("I use git.hub", "I use GitHub"),
  ])
  func neverMatchesAcrossASentenceBreak(input: String, expected: String) throws {
    let set = try rules("git hub\tGitHub")
    #expect(set.apply(to: input).text == expected)
  }

  @Test func spansASentenceBreakWhereHeardHasOne() throws {
    let set = try rules("mr. smith\tMr Smith")
    #expect(set.apply(to: "Ask Mr. Smith now.").text == "Ask Mr Smith now.")
    #expect(set.apply(to: "Ask mr smith now.").text == "Ask Mr Smith now.")
  }

  @Test func matchesAtTheStartOfASentence() throws {
    let set = try rules("git hub\tGitHub")
    #expect(set.apply(to: "Done. Git hub is up.").text == "Done. GitHub is up.")
  }

  @Test(arguments: [
    ("deploy \u{1F680}dynamo db\u{1F680} now", "deploy \u{1F680}DynamoDB\u{1F680} now"),
    ("\u{1F44D}\u{1F3FD}dynamo db", "\u{1F44D}\u{1F3FD}DynamoDB"),
    ("dynamo\u{1F680}db", "DynamoDB"),
  ])
  func treatsEmojiAsPunctuation(input: String, expected: String) throws {
    let set = try rules("dynamo db\tDynamoDB")
    #expect(set.apply(to: input).text == expected)
  }

  @Test func leavesTextWithoutMatchesUnchanged() throws {
    let set = try rules("far gate\tFargate")
    let result = set.apply(to: "Nothing to see here.")
    #expect(result.text == "Nothing to see here.")
    #expect(result.replacements.isEmpty)
  }
}

@Suite struct DeletionTests {
  @Test(arguments: [
    ("I um think so", "I think so"),
    ("So, um, I think so.", "So I think so."),
    ("Um, so we went.", "So we went."),
    ("um, so we went.", "so we went."),
    ("Done. Um, next one.", "Done. Next one."),
    ("I think, um.", "I think."),
    ("I think um", "I think"),
    ("Done. Um. Next one.", "Done. Next one."),
    ("Done. Um.", "Done."),
    ("Um.", ""),
    ("So, um, uh, I think.", "So I think."),
    ("Is it, um, ready?", "Is it ready?"),
    ("We met, uh, yesterday, um, at noon.", "We met yesterday at noon."),
    ("Well, you know, I, um, think so.", "Well, you know, I think so."),
    ("Hello .NET is fine", "Hello .NET is fine"),
    ("Um, uh, so.", "So."),
    ("Is it, um?", "Is it?"),
    ("Done. Um, uh. Next one.", "Done. Next one."),
    ("Done! Um, uh, um? Okay.", "Done! Okay."),
    ("Um, um.", ""),
    ("Um um um.", ""),
    ("Um... so I think.", "So I think."),
    ("Done. Um... so I think.", "Done. So I think."),
    ("So, um\nNext line.", "So\nNext line."),
    ("So, um\n\nNext line.", "So\n\nNext line."),
    ("Done. Um.\n\nNext.", "Done.\n\nNext."),
    ("Done.\n\nUm.\nNext.", "Done.\n\nNext."),
    ("Done.\nUm.\n", "Done.\n"),
    ("\"Um,\" she said.", "\"Um,\" she said."),
    ("(Um) next.", "(Um) next."),
    ("word \u{2014}um next", "word \u{2014}um next"),
    ("Hello\nUm.\nNext.", "Hello\nNext."),
    ("Hello\nUm\nNext.", "Hello\nNext."),
    ("Hello\n\nUm\n\nNext.", "Hello\n\nNext."),
    ("Fine\nUm, ok\nUm\n", "Fine\nOk\n"),
    ("Hello\nUm, so we went.", "Hello\nSo we went."),
    ("Um,\nnext", "Next"),
    ("Um, uh.\nNext.", "Next."),
    ("Um\n", ""),
    ("Um, 3pm works.", "3pm works."),
    ("Um, 42, uh, things.", "42 things."),
    ("Um \u{1F389} next.", "\u{1F389} next."),
    ("Um, eBay works.", "eBay works."),
    ("I use um.js daily", "I use um.js daily"),
    ("It was um-hmm fine", "It was um-hmm fine"),
  ])
  func deletesThePhraseAndTidiesAroundIt(input: String, expected: String) throws {
    let set = try rules(
      """
      um\t
      uh\t
      """
    )
    #expect(set.apply(to: input).text == expected)
  }

  @Test func keepsAReplacementThatNowStartsTheSentenceAsWritten() throws {
    let set = try rules(
      """
      um\t
      iphone\tiPhone
      """
    )
    #expect(set.apply(to: "Um, iphone is great.").text == "iPhone is great.")
  }

  @Test func recordsDeletions() throws {
    let set = try rules("you know\t")
    let result = set.apply(to: "It was, you know, fine.")
    #expect(result.text == "It was fine.")
    #expect(
      result.replacements == [Replacement(heard: "you know", meant: "", rule: rule("you know", ""))]
    )
  }
}

@Suite struct RegexRuleTests {
  @Test func matchesIgnoringCase() throws {
    let set = try rules("go ?land? (c|sea|see) ?(i|eye|island)? lint\tgolangci-lint\tregex")
    #expect(set.apply(to: "Run Go land see eye lint now").text == "Run golangci-lint now")
  }

  @Test func expandsCaptureGroups() throws {
    let set = try rules("version (\\d+) point (\\d+)\tv$1.$2\tregex")
    let result = set.apply(to: "Ship version 2 point 5 today.")
    #expect(result.text == "Ship v2.5 today.")
    #expect(
      result.replacements == [
        Replacement(
          heard: "version 2 point 5", meant: "v2.5",
          rule: rule("version (\\d+) point (\\d+)", "v$1.$2", regex: true))
      ])
  }

  @Test func readsDigitsAfterTheLastGroupAsText() throws {
    let set = try rules("x(abc)\t$12\tregex")
    #expect(set.apply(to: "xabc").text == "abc2")
  }

  /// NSRegularExpression reads as many digits as the group count has.
  @Test(arguments: [("$10", "j"), ("$100", "j0"), ("$010", "a0"), ("$0", "abcdefghij")])
  func readsAsManyDigitsAsTheGroupCountHas(meant: String, expected: String) throws {
    let set = try rules("(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)\t\(meant)\tregex")
    #expect(set.apply(to: "abcdefghij").text == expected)
  }

  @Test(arguments: [("x\t$0\tregex", "x"), ("x\tend$\tregex", "end$")])
  func acceptsTheWholeMatchAndATrailingDollarSign(contents: String, expected: String) throws {
    #expect(try rules(contents).apply(to: "x").text == expected)
  }

  @Test func keepsAnEscapedDollarSign() throws {
    let set = try rules("five dollars\t\\$5\tregex")
    #expect(set.apply(to: "pay five dollars").text == "pay $5")
  }

  @Test func runsAfterPhraseRules() throws {
    let set = try rules(
      """
      two percent\t2%
      (\\d+)%\t$1 percent sign\tregex
      """
    )
    #expect(set.apply(to: "up two percent").text == "up 2 percent sign")
  }

  @Test func keepsSpacesInBothColumns() throws {
    let set = try rules(" dash \t-\tregex")
    #expect(set.apply(to: "pre dash commit").text == "pre-commit")
    #expect(set.apply(to: "dash").text == "dash")
  }

  @Test func deletesExactlyWhatMatched() throws {
    let set = try rules("\\s*\\bbasically\\b,?\t\tregex")
    #expect(set.apply(to: "It is, basically, done.").text == "It is, done.")
  }

  @Test func matchesAnEscapedLeadingHash() throws {
    let set = try rules("\\#(\\d+)\tissue $1\tregex")
    #expect(set.apply(to: "see #12").text == "see issue 12")
  }

  @Test func runsInFileOrder() throws {
    let set = try rules(
      """
      a\tb\tregex
      b\tc\tregex
      """
    )
    #expect(set.apply(to: "a").text == "c")
  }
}

@Suite struct EscapeTests {
  @Test func insertsLineBreaksAndTabsFromAPhraseRule() throws {
    let set = try rules(#"sign off\#tCheers,\nThe team\t(made up)"#)
    let result = set.apply(to: "Thanks for the help. Sign off")
    #expect(result.text == "Thanks for the help. Cheers,\nThe team\t(made up)")
    #expect(
      result.replacements == [
        Replacement(
          heard: "Sign off", meant: "Cheers,\nThe team\t(made up)",
          rule: rule("sign off", #"Cheers,\nThe team\t(made up)"#))
      ])
  }

  @Test func keepsALineBreakAtTheEndOfAPhraseRule() throws {
    // Surrounding spaces are trimmed before escapes are read, so `\n` survives.
    let set = try rules(#"new line\#t\n  "#)
    #expect(set.apply(to: "one new line two").text == "one \n two")
  }

  @Test(arguments: [
    (#"C:\\new"#, #"C:\new"#),
    (#"a \\\\ b"#, #"a \\ b"#),
    (#"\\n"#, #"\n"#),
    (#"costs \$5"#, "costs $5"),
    ("costs $1", "costs $1"),
    (#"C:\Users"#, #"C:\Users"#),
    (#"ends with \"#, #"ends with \"#),
  ])
  func readsBackslashesInAPhraseRule(meant: String, expected: String) throws {
    let set = try rules("say it\t\(meant)")
    #expect(set.apply(to: "say it").text == expected)
  }

  @Test func insertsLineBreaksAroundACaptureGroupInARegexRule() throws {
    let set = try rules(#"todo (\w+)\#t- [ ] $1\n\#tregex"#)
    let result = set.apply(to: "todo laundry")
    #expect(result.text == "- [ ] laundry\n")
    #expect(result.replacements.map(\.meant) == ["- [ ] laundry\n"])
    #expect(result.replacements.map(\.rule.meant) == [#"- [ ] $1\n"#])
  }

  @Test(arguments: [
    (#"\\n"#, #"\n"#),
    (#"\$1"#, "$1"),
    (#"\\$1"#, #"\abc"#),
    (#"\t$1"#, "\tabc"),
    (#"\\\n"#, "\\\n"),
    (#"end\"#, #"end\"#),
    (#"end\\"#, #"end\"#),
    (#"\a$1"#, "aabc"),
    (##"\#$1"##, "#abc"),
  ])
  func readsBackslashesInARegexRule(meant: String, expected: String) throws {
    let set = try rules("x(abc)\t\(meant)\tregex")
    #expect(set.apply(to: "xabc").text == expected)
  }

  @Test func rejectsAMissingGroupAfterAnEscapedBackslash() throws {
    #expect(throws: RuleError.self) { try rules(#"(a)\#t\\$2\#tregex"#) }
    #expect(try rules(#"(a)\#t\$2\n\#tregex"#).apply(to: "a").text == "$2\n")
  }
}

@Suite struct RuleFileTests {
  @Test func skipsBlankLinesAndComments() throws {
    let set = try rules(
      """
      # AWS services

      sqs\tSQS
        # indented comment
      """
    )
    #expect(set.apply(to: "sqs").text == "SQS")
  }

  @Test func readsALeadingHashAsAComment() throws {
    let set = try rules("#tag\tTag")
    #expect(set.apply(to: "tag").text == "tag")
  }

  @Test func acceptsWindowsLineEndingsAndAByteOrderMark() throws {
    let set = try rules("\u{FEFF}# comment\r\ngit hub\tGitHub\r\nsqs\tSQS\r\n")
    let result = set.apply(to: "git hub and sqs")
    #expect(result.text == "GitHub and SQS")
  }

  @Test func laterFilesOverrideEarlierOnes() throws {
    let set = try RuleSet(files: [
      (source: "general.tsv", contents: "far gate\tfar gate"),
      (source: "extra.tsv", contents: "  Far Gate \tFargate"),
    ])
    let result = set.apply(to: "far gate")
    #expect(result.text == "Fargate")
    // The replacement names the rule that won, as written apart from the trimmed spaces.
    #expect(
      result.replacements.map(\.rule) == [
        Rule(heard: "Far Gate", meant: "Fargate", regex: false, file: "extra.tsv")
      ])
  }

  @Test func laterLinesOverrideEarlierOnesInAFile() throws {
    let set = try rules(
      """
      far gate\tfar gate
      far gate\tFargate
      """
    )
    #expect(set.apply(to: "far gate").text == "Fargate")
  }

  @Test(arguments: [
    (
      "only one column", 1,
      "expected heard<TAB>meant or heard<TAB>meant<TAB>regex;"
        + " a rule that deletes needs a tab after heard, which some editors strip"
    ),
    ("a\tb\tc\td", 1, "expected heard<TAB>meant or heard<TAB>meant<TAB>regex"),
    ("\tmeant", 1, "heard is empty"),
    ("\tx\tregex", 1, "heard is empty"),
    ("...\tdots", 1, "heard has no words"),
    ("a\tb\tglob", 1, "unknown rule type \"glob\"; the third column can only be \"regex\""),
    ("# ok\n(unclosed\tx\tregex", 2, "invalid regex: (unclosed"),
    ("a\tb\t", 1, "the third column is empty; remove the trailing tab or write \"regex\""),
    (
      "five dollars\t$5\tregex", 1,
      "meant uses $5, but the regex has 0 capture groups; write \\$ for a literal $"
    ),
    (
      "f(ive) dollars\t$5\tregex", 1,
      "meant uses $5, but the regex has 1 capture group; write \\$ for a literal $"
    ),
    (
      "(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)\t$11\tregex", 1,
      "meant uses $11, but the regex has 10 capture groups; write \\$ for a literal $"
    ),
    (
      // A combining mark after the digit doesn't hide it.
      "x\t$1\u{20E3}\tregex", 1,
      "meant uses $1, but the regex has 0 capture groups; write \\$ for a literal $"
    ),
  ])
  func reportsTheFileAndLineOfBadRules(contents: String, line: Int, reason: String) {
    #expect(throws: RuleError(source: "rules.tsv", line: line, reason: reason)) {
      try rules(contents)
    }
  }
}
