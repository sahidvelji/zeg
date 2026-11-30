---
name: zeg-review
description: >-
  Review zeg dictations not yet reviewed: find likely mistranscriptions,
  ask the user what they meant, record corrections with zeg correct,
  and propose replacement rules.
  Use when the user asks to review, check or correct their zeg dictations,
  dictation history or transcripts.
argument-hint: "[batch size, default 20]"
---

# Review zeg dictations

zeg appends every dictation to a history file.
This review finds the phrases zeg probably got wrong,
asks the user what they meant,
records the answers with `zeg correct`,
and turns repeated mistakes into replacement rules,
so the same mistake is fixed next time.

Dictations are private.
Keep them on this machine:
never put their text in web searches, issues, commits or messages,
and quote only the phrase being asked about and as little context as needed.

Batch size: `$ARGUMENTS`, 20 if empty.

## 1. Find the files and the batch

Resolve paths exactly as zeg does.
An environment variable below counts only when it is an absolute path;
otherwise use its default.

- **Config file**: `$XDG_CONFIG_HOME/zeg/config.toml`,
  by default `~/.config/zeg/config.toml`.
- **Data directory**: `$XDG_DATA_HOME/zeg`,
  by default `~/.local/share/zeg`.

Read the config file if it exists; every key is optional.
These are the keys this review uses and their defaults:

```toml
replacements = ["<config directory>/replacements.tsv"]  # applied in order
history = "<data directory>/history.jsonl"
corrections = "<data directory>/corrections.jsonl"
```

In the config, `~/` is the home directory,
and a relative path is relative to the config file's directory.
Rule files that don't exist are skipped.

Stop with an error, rather than guess,
if the config can't be read or names a path you can't resolve,
or if the corrections file's directory doesn't exist.
If the history file doesn't exist, say there is nothing to review and stop.
A corrections file that doesn't exist yet,
at a path resolved as above, means nothing is reviewed yet.

A history record is unreviewed when no correction record has its `id`.
`digest.jq`, next to this file,
prints one compact line per unreviewed record, oldest first, with
`id` and `final` text,
`low`: words of `final` below the confidence threshold,
punctuation stripped and words a replacement changed left out,
`alternatives`: the engine's other transcriptions
of the segments that have a `low` word,
and `replacements`: each replacement with its rule and rule file.
Shell state may not carry over between commands,
so set the variables in the same command:

```sh
history=...; corrections=...; size=20
batch="${TMPDIR:-/tmp}/zeg-review-batch.jsonl"
[ -e "$corrections" ] && done_file="$corrections" || done_file=/dev/null
digest() {
  jq --compact-output --null-input --rawfile corrections "$done_file" \
    --argjson limit "$1" --argjson threshold 0.5 \
    --from-file "${CLAUDE_SKILL_DIR}/digest.jq" "$history"
}
digest "$size" >"$batch" || { rm -f "$batch"; exit 1; }
wc -l -c <"$batch"      # entries and bytes in this batch
digest 1e9 | wc -l      # 1e9: no limit, so this counts every unreviewed entry
```

If the batch is empty, delete it, say everything is reviewed and stop.
Tell the user how many entries the batch has
and how many unreviewed entries there are in all.
Read the batch file with the Read tool in line ranges,
about 10 entries at a time.

The batch file is the only file this review creates.
Delete it however the review ends, finished or not:
`rm -f "${TMPDIR:-/tmp}/zeg-review-batch.jsonl"`.

## 2. Find suspect phrases

Suspects always come from an entry's `final` text,
since that is what `zeg correct` changes.
Skip any text a replacement already changed,
unless the replacement itself was wrong.
Collect phrases that are probably wrong, in this order of priority:

1. **Low-confidence words** (`low`).
   Ask about these first, lowest confidence first.
   Take the whole phrase around the word, such as "far gate", not just "far".

2. **Alternatives** (`alternatives`).
   Where an alternative differs from the text in `final`,
   the differing words are suspect,
   and the alternative's wording is an answer choice.

3. **Unknown words**:
   words in neither the system dictionary nor the rule files.
   The dictionary lacks many plurals, verb forms and names,
   so use judgement on what this prints:

   ```sh
   rule_files=(...)  # the rule files that exist, from `replacements`
   jq --raw-output .final "$batch" | tr -cs "[:alpha:]'" '\n' \
     | tr '[:upper:]' '[:lower:]' | sort -u \
     | comm -23 - <(cat /usr/share/dict/words "${rule_files[@]}" \
       | tr -cs "[:alpha:]'" '\n' | tr '[:upper:]' '[:lower:]' | sort -u)
   ```

4. **Phrases that sound like the user's terms**:
   a project, tool, service or identifier
   the user works with, such as "far gate" for Fargate
   or "get hub actions" for GitHub Actions.
   Check a guess against the user's code directories
   (`~/repos`; ask once where they are if it doesn't exist)
   by searching for the joined or respelled term,
   with `rg`, or `grep` if `rg` isn't installed:

   ```sh
   rg --ignore-case --fixed-strings --files-with-matches --max-count 1 \
     fargate ~/repos | head
   grep --recursive --ignore-case --fixed-strings --files-with-matches \
     --max-count 1 fargate ~/repos | head
   ```

   Search only for the term, never for the dictated sentence.

Also flag replacements whose result reads wrong in its sentence:
a rule that fired where it shouldn't have.

Leave out phrases that read correctly in context,
even with a low confidence.

## 3. Group by phrase

Group the suspects by distinct phrase, ignoring case,
and keep for each:
the count of entries it appears in,
the ids of those entries,
one short example sentence,
and the candidate answers
(the engine's alternatives and your own best guess).
Order the groups by priority, then by count.

## 4. Ask in batches

Ask with the AskUserQuestion tool,
up to four phrases per call,
one question each, such as
"'far gate' appears 7 times, as in 'Deploy far gate to staging.' What was meant?"
Offer up to four choices:
the best candidates first,
and the phrase as written, labelled as correct.
The tool adds a free-text answer, which the user may dictate.

If the user says a phrase meant different things in different entries,
ask about those entries one at a time.
If an answer suggests the whole sentence is garbled,
ask for the sentence as meant and correct it whole.

## 5. Write the corrections

When every group is answered,
gather each entry's changes from all the groups it appears in,
and write them in a single `zeg correct` call per entry,
one `heard<TAB>meant` change per line on stdin:

```sh
printf 'far gate\tFargate\nget hub\tGitHub\n' | zeg correct --source review "$id"
```

A later correction of an entry replaces the earlier one entirely,
so a second call for the same entry would undo the first.

- `heard` is matched against the entry's original `final` text,
  never against the result of other changes,
  so the order of the lines doesn't matter.
- `heard` matches whole words only, with the same case,
  as in "Far gate" at the start of a sentence,
  and every match is replaced.
  If only some matches were wrong,
  widen `heard` with surrounding words until it matches only those.
- Each `heard` must appear in `final`,
  and no two may be the same or overlap.
  Merge fixes that overlap, or that share a word,
  into one wider `heard` covering both.
- An empty `meant` deletes the text.

Entries with nothing wrong are reviewed too.
Before marking them, say how many there are
and ask once whether to mark them all as right;
the user can name any that aren't.
Then mark each with empty input:

```sh
zeg correct --source review "$id" </dev/null
```

If `zeg correct` fails, show its error and fix the input.
It writes nothing on failure,
so retry with the entry's full list of changes, not just the one that failed.

## 6. Propose rule changes

Propose replacement rules for mistakes likely to recur:
a phrase corrected in two or more entries,
or a term the engine is unlikely ever to spell right.
Each rule file line is `heard<TAB>meant`;
`zeg` matches phrase rules on whole words, ignoring case and punctuation,
and the longest phrase wins.
A third column of `regex` makes the first column a regular expression,
which is rarely needed.
Show the exact lines, with `<TAB>` written out, such as

```tsv
far gate	Fargate
```

and say how often each would have fired in this batch.
Don't propose a rule that would also change legitimate uses of the phrase,
such as "far gate" in a sentence about a gate that is far away;
say why instead.

Also propose fixes to rules that made wrong replacements:
find each through the replacement's `rule` and `file`,
by searching the file for the rule's `heard` text,
and propose editing or removing that line.

Ask for approval with AskUserQuestion, one question per rule or fix.
Append approved rules to the first rule file in `replacements`,
creating it if needed, after making sure it ends with a newline.
Keep the tab after `heard`, even when `meant` is empty.
Then run

```sh
zeg check
```

which prints nothing if every rule file loads.
If it reports a mistake, fix the line it names and run it again.

## 7. Wrap up

Delete the batch file and report:
entries reviewed, entries corrected, rules added or changed,
and how many unreviewed entries remain.

Then run `zeg accuracy` and show its table as printed.
In one sentence, point out what it says:
WER is the share of words each engine got wrong against the corrected text,
the `+rules` row shows how much the rules lowered it,
and `right` counts the corrected phrases an engine heard correctly,
which on another engine's row are ones the primary engine missed.
