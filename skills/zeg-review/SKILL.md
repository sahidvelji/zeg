---
name: zeg-review
description: >-
  Review zeg dictations not yet reviewed: find likely mistranscriptions,
  ask the user what they meant, record corrections with zeg correct,
  and propose replacement rules.
  Use when the user asks to review, check or correct their zeg dictations,
  dictation history or transcripts.
argument-hint: "[batch size, default 40]"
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
Keep temporary files in `$TMPDIR` and delete them when done.

Reviewing Wispr Flow history is planned, not yet supported.

## 1. Find the files and the batch

The config is `$XDG_CONFIG_HOME/zeg/config.toml`
when that variable is set, otherwise `~/.config/zeg/config.toml`.
Read it if it exists; every key is optional.
These are the keys and defaults this review uses:

```toml
replacements = ["replacements.tsv"]  # rule files, applied in order
history = "~/.local/share/zeg/history.jsonl"
corrections = "~/.local/share/zeg/corrections.jsonl"
```

Expand `~`,
and resolve relative paths against the config file's directory.
Rule files that don't exist are skipped.
If the history file doesn't exist, say there is nothing to review and stop.

A history record is unreviewed when no correction record has its `id`.
Take a batch of them, oldest first:
the size given as this skill's argument, or 40 (`size` below).
`digest.jq`, next to this file, prints one compact line per record
with its `id` and `final` text,
`low`: words below the confidence threshold,
`alternatives`: the engine's other transcriptions of a segment,
`engines`: every engine's raw text, when shadow engines ran,
`replacements`: each replacement with its rule and rule file,
and `warnings` when the record has any.
Shell state may not carry over between commands,
so set `history`, `corrections` and `size` in the same command:

```sh
digest() {
  jq --compact-output --null-input \
    --rawfile corrections <(cat "$corrections" 2>/dev/null) \
    --argjson limit "$1" --argjson threshold 0.5 \
    --from-file "${CLAUDE_SKILL_DIR}/digest.jq" "$history"
}
batch="$(mktemp)"
echo "$batch"           # use this path in later commands
digest "$size" >"$batch"
wc -l <"$batch"         # entries in this batch
digest 1e9 | wc -l      # all unreviewed entries
```

If the batch is empty, say everything is reviewed and stop.
Tell the user how many entries the batch has
and how many unreviewed entries there are in all.

## 2. Find suspect phrases

Read the batch and collect phrases that are probably wrong,
in this order of priority:

1. **Low-confidence words** (`low`).
   Ask about these first, lowest confidence first.
   Take the whole phrase around the word, such as "far gate", not just "far".

2. **Alternatives** (`alternatives`).
   Where an alternative differs from the chosen text,
   the differing words are suspect, and the alternatives are answer choices.

3. **Engine disagreements** (`engines`).
   Where engines' raw texts differ, the differing words are suspect,
   and each engine's version is an answer choice.

4. **Unknown words**:
   words in neither the system dictionary nor the rule files
   (`rule_files`: the existing ones).
   The dictionary lacks many plurals, verb forms and names,
   so use judgement on what this prints:

   ```sh
   jq --raw-output .final "$batch" | tr -cs "[:alpha:]'" '\n' \
     | tr '[:upper:]' '[:lower:]' | sort -u \
     | comm -23 - <(cat /usr/share/dict/words "${rule_files[@]}" \
       | tr -cs "[:alpha:]'" '\n' | tr '[:upper:]' '[:lower:]' | sort -u)
   ```

5. **Phrases that sound like the user's terms**:
   a project, tool, service or identifier
   the user works with, such as "far gate" for Fargate
   or "get hub actions" for GitHub Actions.
   Check a guess against the user's repositories
   (under `~/repos` if it exists)
   by searching for the joined or respelled term, for example:

   ```sh
   rg --ignore-case --fixed-strings --files-with-matches fargate ~/repos | head
   ```

   Search only for the term, never for the dictated sentence.

Also flag replacements whose result reads wrong in its sentence:
a rule that fired where it shouldn't have.

If a record's `warnings` say a rule file failed to load,
no rules ran on that dictation:
skip phrases that an existing rule would normally have fixed,
since they are not new mistakes.

Leave out phrases that read correctly in context,
even with a low confidence.

## 3. Group by phrase

Group the suspects by distinct phrase, ignoring case,
and keep for each:
the count of entries it appears in,
the ids of those entries,
one short example sentence,
and the candidate answers
(alternatives, other engines' versions, and your own best guess).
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
write one correction per entry in the batch with `zeg correct`,
reading one `heard<TAB>meant` change per line from stdin:

```sh
printf 'far gate\tFargate\n' | zeg correct --source review "$id"
```

- `heard` must appear in the entry's `final` text exactly, with the same case,
  as in "Far gate" at the start of a sentence:
  write one change per case that appears.
- Every occurrence of `heard` is replaced, and changes apply in order.
  If only some occurrences were wrong,
  widen `heard` with surrounding words until it matches only those.
- An empty `meant` deletes the text.

Entries with nothing wrong are reviewed too.
Before marking them, list how many there are
and ask once whether to mark them all as right;
the user can name any that aren't.
Then mark each with empty input:

```sh
zeg correct --source review "$id" </dev/null
```

If `zeg correct` fails, show its error and fix the input;
it writes nothing on failure, so retrying is safe.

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

Delete the temporary batch file and report:
entries reviewed, entries corrected, rules added or changed,
and how many unreviewed entries remain.
When shadow engines ran,
also report for each engine how many disagreements it had right.
