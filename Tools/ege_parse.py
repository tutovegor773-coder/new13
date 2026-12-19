# Разбор материалов ЕГЭ по русскому (из архива пользователя) в списки для упражнений.
# Исходные тексты не копируются в приложение: берутся только нормы (слова, формы, пары) для создания вопросов.
import re, os, random

SRC = os.environ.get("EGE_TXT", "/home/claude/ege/txt")
VOW = "аеёиоуыэюяАЕЁИОУЫЭЮЯ"


def read(name):
    return open(os.path.join(SRC, name), encoding="utf8", errors="replace").read()


def stress_words():
    """Слова из списка «задание 4»: ударная гласная — заглавная."""
    s = read("задание 4 .txt")
    words = []
    for tok in re.split(r"[\s,;]+", s):
        tok = tok.strip(".()«»")
        if not re.fullmatch(r"[А-Яа-яЁё]+", tok):
            continue
        ups = [c for c in tok if c in "АЕЁИОУЫЭЮЯ"]
        if len(ups) != 1:
            continue
        low = tok.lower()
        if sum(1 for c in low if c in "аеёиоуыэюя") < 2:
            continue
        words.append(tok if tok[0].islower() or tok[0] in "АЕЁИОУЫЭЮЯ" else tok)
    seen, out = set(), []
    for w in words:
        if w.lower() not in seen:
            seen.add(w.lower()); out.append(w)
    return out


def shift_stress(word, rnd):
    """Неверный вариант: ударение переносится на другой гласный того же слова."""
    if "ё" in word.lower():
        return None
    low = word.lower()
    pos = [i for i, c in enumerate(low) if c in "аеёиоуыэюя"]
    cur = [i for i, c in enumerate(word) if c in "АЕЁИОУЫЭЮЯ"][0]
    others = [i for i in pos if i != cur]
    # «ё» всегда ударная — не используем как неверный вариант
    others = [i for i in others if i != 0]
    if not others:
        return None
    j = rnd.choice(others)
    return low[:j] + low[j].upper() + low[j + 1:]


if __name__ == "__main__":
    w = stress_words()
    print(len(w)); print(w[:60])


# ---------- паронимы ----------
def paronym_groups():
    s = read("задание 5 Словарик паронимов.txt")
    groups, cur = [], []
    for line in s.split("\n"):
        line = line.strip()
        if not line:
            if cur: groups.append(cur); cur = []
            continue
        m = re.match(r"^(?:\d+\s*\.\s*)?([А-Яа-яЁё][А-Яа-яЁё\-]+)\s*[-–—]+\s*(?:[-–—]\s*)?(.+)$", line)
        if m:
            word, dfn = m.group(1).lower(), m.group(2).strip()
            if re.search(r"[A-Za-z^~]", dfn) or len(word) < 4:
                continue
            dfn = re.sub(r"^\d\.\s*", "", dfn)
            dfn = re.split(r"(?<=[а-яё\)])\.\s+[А-ЯЁ]", dfn)[0]   # до первого примера
            dfn = re.split(r"\s\d\.\s", dfn)[0]
            dfn = dfn.split(":")[0].strip().rstrip(".;,")
            dfn = dfn[:1].lower() + dfn[1:]
            stem = word[:max(4, len(word) - 3)]
            if not (22 <= len(dfn) <= 130) or stem in dfn.lower():
                continue
            if dfn.lower().startswith(("(", "см", "устар", "разг", "книжн", "спец")):
                continue
            cur.append((word, dfn))
    if cur: groups.append(cur)
    return [g for g in groups if len(g) >= 2]


# ---------- плеоназмы и лексические нормы ----------
def lexical_tables():
    s = read("задание 6 Лексические нормы.txt")
    good, bad, pleo = [], [], []
    mode = "norm"
    for line in s.split("\n"):
        if "Примеры плеоназма" in line:
            mode = "pleo"; continue
        parts = [p.strip() for p in line.split("|")]
        if len(parts) >= 3 and parts[0].isdigit():
            if mode == "norm":
                good.append(parts[1].replace("\u0301", "")); bad.append(parts[2].replace("\u0301", ""))
            else:
                if parts[1]: pleo.append(parts[1])
    return good, bad, pleo


def pleonasm_list():
    s = read("задание 6 ЕГЭ словарь плеоназмов.txt")
    out = []
    for line in s.split("\n"):
        for chunk in re.split(r"\s{3,}", line.strip()):
            chunk = chunk.strip()
            if len(chunk) < 2 or chunk.isupper() and len(chunk) <= 2:
                continue
            if re.fullmatch(r"[А-ЯЁ]", chunk):
                continue
            if " " in chunk and re.fullmatch(r"[А-Яа-яЁё\s\-…]+", chunk) and len(chunk) < 45:
                out.append(chunk.lower().replace("…", "").strip())
    return sorted(set(out))


# ---------- словарные слова ----------
def dict_words():
    s = read("словарные слова задание 9.txt")
    out = []
    for line in s.split("\n"):
        if "|" in line:
            for w in line.split("|", 1)[1].split(","):
                w = w.strip().lower()
                if re.fullmatch(r"[а-яё]{6,}", w):
                    out.append(w)
    return out
