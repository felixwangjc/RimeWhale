"""Index bundled CC-CEDICT glosses by written word, keeping homophones separate."""
import re
import sqlite3
import sys

preferred = {
    "算法": "algorithm", "输入": "input", "输出": "output", "感觉": "feeling",
    "工作": "work", "手机": "mobile phone", "邮箱": "mailbox", "自动": "automatic",
    "你好": "hello", "中文": "Chinese", "英文": "English", "英语": "English",
    "学习": "study", "翻译": "translation", "软件": "software", "网络": "network",
    "油箱": "fuel tank", "人工智能": "artificial intelligence", "输入法": "input method",
}
glosses = dict(preferred)
with sqlite3.connect(sys.argv[1]) as db:
    for (entries,) in db.execute("SELECT words FROM cedict_pinyin ORDER BY rowid"):
        head = None
        for line in entries.splitlines():
            line = line.strip()
            if re.fullmatch(r"[一-鿿]+", line):
                head = line
            elif head and re.fullmatch(r"[A-Za-z][A-Za-z '-]{0,47}[!?]?", line):
                if line.startswith(("surname ", "variant of ", "abbr", "classifier for ")):
                    continue
                glosses.setdefault(head, line)
    db.execute("DROP TABLE IF EXISTS chinese_gloss")
    db.execute("CREATE TABLE chinese_gloss (word TEXT PRIMARY KEY, english TEXT NOT NULL) WITHOUT ROWID")
    db.executemany("INSERT INTO chinese_gloss VALUES (?,?)", sorted(glosses.items()))
print(f"Indexed {len(glosses)} Chinese headwords")
