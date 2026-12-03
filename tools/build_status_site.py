"""Parse docs/FEATURE_STATUS.md into docs/status_site/data.js (open index.html locally)."""
import json, re, pathlib, sys
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from status_short import SHORT
ROOT = pathlib.Path(__file__).resolve().parent.parent
md = (ROOT / "docs/FEATURE_STATUS.md").read_text(encoding="utf-8")

def clean(s):
    s = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", s)
    return s.replace("**", "").replace("`", "").strip()

def kind(state):
    s = state.lower()
    if any(w in s for w in ("blocked", "planned", "cut", "deferred", "partial")): return "o"
    if s.startswith("verified") or s == "live 2-pc" or s.startswith("live 2-pc /") or s == "live 2-pc (prior)": return "w"
    if "live" in s: return "b"
    return "s"

LEFT = re.compile(r"need|not verified|open bug|untested|pending|offline.only|no engine|no sim|not synced|candidate|stretch|wrong|issues|bugs?:|BUG-\d+|IMP-\d+|\bmonitor\b|\bplanned\b", re.I)
SKIP = re.compile(r"^(working|stable|verified( in 2-pc)?|works)$", re.I)

def detail(state, note):
    done, left = [], []
    s = state.lower()
    if s.startswith("verified"): done.append("Verified against the release checklist.")
    if "2-pc" in s and "prior" not in s: done.append("Verified between two real Steam PCs.")
    if "prior" in s: done.append("Worked in an earlier 2-PC build (v0.4).")
    if "solo" in s: done.append("Verified in retail PlanetZoo2.exe via tools/test_live_game.py.")
    if "offline" in s or "new" in s: done.append("Passes offline unit / E2E tests.")
    if not s.startswith("verified") and ("2-pc" not in s or "prior" in s): left.append("Confirm between two real Steam PCs.")
    if kind(state) == "s": left.append("Verify in the live game (not verified in game yet).")
    if kind(state) == "o": left.append("Not shipping in v1.0 as-is: blocked, planned or cut.")
    for seg in re.split(r";\s*|\.\s+", note):
        seg = re.sub(r"^(stable|working),?\s*", "", seg.strip().rstrip("."), flags=re.I)
        if not seg or SKIP.match(seg): continue
        seg = (seg if re.match(r"\w*_", seg) else seg[0].upper() + seg[1:]) + "."
        (left if LEFT.search(seg) else done).append(seg)
    return list(dict.fromkeys(done)), list(dict.fromkeys(left))

sections, cur = [], None
for line in md.splitlines():
    m = re.match(r"## (\d+)\. (.+)", line)
    if m:
        cur = {"num": m.group(1).zfill(2), "title": clean(m.group(2)), "rows": []}; sections.append(cur); continue
    if line.startswith("## "): cur = None
    if cur and line.startswith("|") and not line.startswith("|---") and not line.startswith("| Feature"):
        c = [clean(x) for x in line.strip().strip("|").split(" | ")]
        if len(c) < 4: continue
        pct = int(re.search(r"\d+", c[2]).group())
        done, left = detail(c[1], c[3])
        cur["rows"].append({"feature": c[0], "state": c[1], "kind": kind(c[1]), "pct": pct, "note": c[3], "done": done, "left": left})

code = re.search(r"Code completeness[^:]*:\*\* ~?([\d–-]+)%", md).group(1)
ver = re.search(r"Release verification completeness:\*\* ~?([\d–-]+)%", md).group(1)
ms = []
tail = md.split("### Remaining Milestones")[1].split("**Bottom line:**")[0]
for blk in re.split(r"\n(?=\d\. )", tail.strip()):
    m = re.match(r"\d\. (.+)", blk, re.S)
    if m: ms.append(clean(re.sub(r"\n\s*-\s*", " ", m.group(1))))
bottom = clean(md.split("**Bottom line:**")[1])
date = re.search(r"\((\d{4}-\d{2}-\d{2})\)", md).group(1)
flat = [r for sec in sections for r in sec["rows"]]
assert len(flat) == len(SHORT), (len(flat), len(SHORT))
for r, (n, st, k, note) in zip(flat, SHORT):
    r["full"], r["fullstate"] = r["feature"], r["state"]
    r["feature"], r["state"], r["kind"], r["note"] = n, st, k, note
data = {"date": date, "code": code, "ver": ver, "milestones": ms, "bottom": bottom, "sections": sections}
(ROOT / "docs/status_site/data.js").write_text("window.STATUS=" + json.dumps(data, ensure_ascii=False, indent=1) + ";\n", encoding="utf-8")
print(sum(len(s["rows"]) for s in sections), "rows,", len(ms), "milestones")
