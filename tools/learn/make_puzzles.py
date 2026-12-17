"""Picks a small, high-quality set of Lichess puzzles (CC0, database.lichess.org) for the Learn tab.

Input: puzzles.csv (lichess_db_puzzle.csv, decompressed). Output: ../../ios/ChessLens/Learn/puzzles.tsv
Columns out: id, fen, moves (UCI), rating, themes, openingTags.
Only popular, well-rated puzzles (popularity >= 85, >= 300 plays, rating deviation <= 90),
spread over ratings 500-2900 so every level has enough. Your openings keep many more."""
import csv, collections, random, sys, os

random.seed(7)
SRC = sys.argv[1] if len(sys.argv) > 1 else "puzzles.csv"
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../ios/ChessLens/Learn/puzzles.tsv")

THEMES = [  # (category id, lichess theme, per 100-point band)
    ("mate", "mateIn1", 6), ("mate", "mateIn2", 8), ("mate", "mateIn3", 6), ("mate", "backRankMate", 4), ("mate", "smotheredMate", 2),
    ("tactic", "fork", 8), ("tactic", "pin", 8), ("tactic", "skewer", 6), ("tactic", "discoveredAttack", 6),
    ("tactic", "doubleCheck", 3), ("tactic", "deflection", 5), ("tactic", "attraction", 5), ("tactic", "sacrifice", 5),
    ("tactic", "hangingPiece", 5), ("tactic", "trappedPiece", 4), ("tactic", "intermezzo", 3), ("tactic", "xRayAttack", 3),
    ("tactic", "clearance", 3), ("tactic", "interference", 3), ("tactic", "capturingDefender", 4), ("tactic", "quietMove", 4),
    ("tactic", "defensiveMove", 4), ("tactic", "zugzwang", 3), ("tactic", "promotion", 3), ("tactic", "kingsideAttack", 4),
    ("phase", "opening", 8), ("phase", "middlegame", 10), ("phase", "endgame", 10),
    ("ending", "pawnEndgame", 8), ("ending", "rookEndgame", 8), ("ending", "bishopEndgame", 4), ("ending", "knightEndgame", 4),
    ("ending", "queenEndgame", 4), ("ending", "queenRookEndgame", 3),
]
OPENINGS = {"English_Opening": 2500, "Queens_Gambit_Declined": 2500, "Sicilian_Defense": 3000}

PER = 3  # x quota per band
band = lambda r: max(5, min(28, r // 100))
picked, quota, seen = {}, collections.Counter(), set()
op_pool = collections.defaultdict(list)
rows = 0
with open(SRC, newline="") as f:
    for row in csv.DictReader(f):
        rows += 1
        try:
            rating, rd, pop, plays = int(row["Rating"]), int(row["RatingDeviation"]), int(row["Popularity"]), int(row["NbPlays"])
        except ValueError:
            continue
        if pop < 85 or plays < 300 or rd > 90:
            continue
        themes = row["Themes"].split()
        tags = row["OpeningTags"].split()
        for fam in OPENINGS:
            if fam in tags:
                op_pool[fam].append(row)
        b = band(rating)
        for cat, theme, per in THEMES:
            if theme in themes and quota[(theme, b)] < per * PER * 4:   # reservoir: keep 4x, sample later
                quota[(theme, b)] += 1
                picked.setdefault(row["PuzzleId"], row)
                break

# thin each (theme, band) down from 4x to its quota at random
by_key = collections.defaultdict(list)
for pid, row in picked.items():
    themes = row["Themes"].split()
    for cat, theme, per in THEMES:
        if theme in themes:
            by_key[(theme, band(int(row["Rating"])), per)].append(row); break
final = {}
for (theme, b, per), rows_ in by_key.items():
    for row in random.sample(rows_, min(per * PER, len(rows_))):
        final[row["PuzzleId"]] = row
for fam, pool in op_pool.items():
    for row in random.sample(pool, min(OPENINGS[fam], len(pool))):
        final[row["PuzzleId"]] = row

os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w") as out:
    out.write("# Lichess puzzle database (CC0, https://database.lichess.org), a selection. id fen moves rating themes openings\n")
    for row in sorted(final.values(), key=lambda r: int(r["Rating"])):
        out.write("\t".join([row["PuzzleId"], row["FEN"], row["Moves"], row["Rating"], row["Themes"], row["OpeningTags"]]) + "\n")
print(rows, "read;", len(final), "kept;", {k: min(OPENINGS[k], len(v)) for k, v in op_pool.items()}, os.path.getsize(OUT) // 1024, "KB")
