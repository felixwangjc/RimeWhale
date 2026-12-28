"""Compile local Rime Ice, Frost and Lokey data into a bounded read-only index."""
import gzip
import re
import sqlite3
import sys
from collections import defaultdict
from pathlib import Path

FROST = Path("Vendor/Frost")
HAN = re.compile("[一-鿿]{2,8}")
PINYIN = re.compile("[a-z]+(?: [a-z]+)+")
prefixes = defaultdict(dict)


def add_prefixes(word, freq):
    if freq < 100:
        return
    for cut in range(max(1, len(word) - 4), min(6, len(word))):
        choices = prefixes[word[:cut]]
        suffix = word[cut:]
        choices[suffix] = max(choices.get(suffix, 0), freq)


def entries(source):
    for line in source:
        fields = line.rstrip().split("\t")
        if len(fields) != 3 or not fields[2].isdigit():
            continue
        word, reading, freq = fields
        if HAN.fullmatch(word):
            yield word, reading, int(freq)


def best(scores, limit):
    return sorted(scores, key=lambda w: (scores[w], w), reverse=True)[:limit]


# Avoid indexing readings already supplied by the base dictionary twice.
ice = set()
with Path(sys.argv[1]).open(encoding="utf-8") as source:
    for word, reading, freq in entries(source):
        ice.add((word, reading))
        add_prefixes(word, freq)

# Prefixes beginning with @ and # are unreachable from normal context lookup.
# Keep distinct pronunciations, merge repeated records by maximum frequency.
spellings = defaultdict(dict)
for name in ("base", "ext"):
    with gzip.open(FROST / f"{name}.dict.yaml.gz", "rt", encoding="utf-8") as source:
        for word, reading, freq in entries(source):
            add_prefixes(word, freq)
            if freq < 10 or not PINYIN.fullmatch(reading):
                continue
            syllables = reading.split()
            if len(syllables) != len(word):
                continue
            if (word, reading) not in ice:
                full = spellings["@" + "".join(syllables)]
                full[word] = max(full.get(word, 0), freq)
            if len(word) >= 3:
                initials = spellings["#" + "".join(s[0] for s in syllables)]
                initials[word] = max(initials.get(word, 0), freq)
del ice

rows = {prefix: best(matches, 12) for prefix, matches in prefixes.items()
        if len(matches) > 1 or max(matches.values()) >= 1000}
del prefixes

# A high raw score can stand for an unfinished syllable, e.g. 会议 -> 纪.
# Use complete multi-character replies, except for common standalone particles.
associations = defaultdict(dict)
for name in ("conversational-bigrams", "conversational-assoc-v2"):
    with gzip.open(FROST / f"{name}.tsv.gz", "rt", encoding="utf-8") as source:
        for line in source:
            cue, word, weight = line.rstrip().split("\t")
            if not re.fullmatch("[一-鿿]{1,5}", cue) or cue == word:
                continue
            if not re.fullmatch("[一-鿿]{2,4}", word) and word not in "了吧呢吗啊呀好去来在有要说看做":
                continue
            score = int(weight)
            if score < 120:
                continue
            choices = associations[cue]
            choices[word] = max(choices.get(word, 0), score)

for cue, scores in associations.items():
    # Preserve dictionary completions on the first page alongside dialogue.
    ranked = best(scores, 12)
    strong = [w for w in ranked if scores[w] >= 750 and len(w) >= 2][:3]
    existing = rows.get(cue, [])
    rows[cue] = list(dict.fromkeys(strong + existing[:2] + ranked + existing[2:]))[:16]

# Explicit transitions cover longer contexts and take priority over statistics.
for line in Path("Resources/Continuations.txt").read_text(encoding="utf-8").splitlines():
    if not line or line.startswith("#"):
        continue
    key, *words = line.split()
    key = key.replace("_", " ")
    rows[key] = list(dict.fromkeys(words + rows.get(key, [])))[:16]

# Match one exact syllable. Keep source order and distinct readings of the
# same character, including code points outside the BMP.
def characters(name):
    with Path(sys.argv[1]).with_name(name + ".dict.yaml").open(encoding="utf-8") as source:
        for line in source:
            fields = line.rstrip().split("\t")
            if len(fields) >= 2 and len(fields[0]) == 1 and not line.startswith("#") and re.fullmatch("[a-z]+", fields[1]):
                yield fields[0], fields[1]


common = set(characters("8105"))
rare = defaultdict(dict)
for word, code in characters("41448"):
    if (word, code) not in common:
        rare["~" + code][word] = None
if not rare:
    raise ValueError("Empty Rime Ice extended character index")
print(f"Indexed {sum(map(len, rare.values()))} supplemental character readings")

with sqlite3.connect(sys.argv[2]) as db:
    db.execute("CREATE TABLE continuation (prefix TEXT PRIMARY KEY, words TEXT NOT NULL) WITHOUT ROWID")
    db.executemany("INSERT INTO continuation VALUES (?,?)",
                   ((key, " ".join(words)) for key, words in sorted(rows.items())))
    db.executemany("INSERT INTO continuation VALUES (?,?)",
                   ((key, " ".join(words)) for key, words in rare.items()))
    db.executemany("INSERT INTO continuation VALUES (?,?)",
                   ((key, " ".join(best(scores, 6))) for key, scores in sorted(spellings.items())))
print(f"Indexed {len(rows)} continuation contexts, {sum(map(len, associations.values()))} conversational pairs, "
      f"{len(spellings)} supplemental spelling keys")
