"""Build a bounded, read-only next-word index from the Rime Ice base dictionary."""
import re
import sqlite3
import sys
from collections import defaultdict
from pathlib import Path

# Keep the best continuations for each prefix, not the entire input dictionary.
prefixes = defaultdict(list)
with Path(sys.argv[1]).open(encoding="utf-8") as source:
    for line in source:
        fields = line.rstrip().split("\t")
        if len(fields) != 3 or not fields[2].isdigit():
            continue
        word, _, freq = fields
        if int(freq) < 100 or not re.fullmatch("[一-鿿]{2,7}", word):
            continue
        for cut in range(1, min(6, len(word))):
            if len(word) - cut <= 4:
                prefixes[word[:cut]].append((int(freq), word[cut:]))

rows = {}
for prefix, matches in prefixes.items():
    best = sorted(matches, reverse=True)
    if len(best) > 1 or best[0][0] >= 1000:
        rows[prefix] = list(dict.fromkeys(word for _, word in best))[:12]

# Frequent conversational transitions also cover word boundaries and English.
for line in Path("Resources/Continuations.txt").read_text(encoding="utf-8").splitlines():
    if not line or line.startswith("#"):
        continue
    key, *words = line.split()
    key = key.replace("_", " ")
    rows[key] = list(dict.fromkeys(words + rows.get(key, [])))[:16]

with sqlite3.connect(sys.argv[2]) as db:
    db.execute("CREATE TABLE continuation (prefix TEXT PRIMARY KEY, words TEXT NOT NULL) WITHOUT ROWID")
    db.executemany("INSERT INTO continuation VALUES (?,?)",
                   ((key, " ".join(words)) for key, words in sorted(rows.items())))
print(f"Indexed {len(rows)} continuation contexts")
