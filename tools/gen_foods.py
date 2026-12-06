"""Generates app/assets/foods.json.gz - the bundled food list for the Meal Plan.

Source: USDA FoodData Central, FNDDS 2021-2023 ("Survey (FNDDS)" foods, FDC release 2024-10-31).
Licence: public domain / CC0 1.0 (https://fdc.nal.usda.gov/). The downloaded zip is NOT committed;
it goes to a throwaway folder ($FM_TMP/fndds, else the system temp folder) and only the compact asset
lands in the repo.

Asset format (gzip-compressed UTF-8 JSON, short keys to stay small):
  {"v": 1, "source": ..., "licence": ..., "release": "2024-10-31", "downloaded": "YYYY-MM-DD",
   "count": N, "fields": [...], "kcalFlagged": [id...],
   "foods": [[id, name, [alt...], kcal100, p100, c100, f100, [[label, grams], ...], rank, alcohol100?], ...]}
- id: the FNDDS food code as a string (stable across FNDDS releases), source in the app: "fndds".
- alt: up to 4 short search names (our simplified common names + FNDDS "additional descriptions").
- rank: 0 for most foods; higher = everyday staple that should win search ties (hand-picked below).
- portions: FNDDS household measures with grams, at most 8; zero-gram rows and the "Guideline amount"
  coding aids dropped; "Quantity not specified" becomes "typical portion" and comes first.

Run: python -I tools/gen_foods.py [--zip PATH] [--offline]
"""
import csv, datetime, gzip, io, json, os, pathlib, re, sys, tempfile, urllib.request, zipfile

RELEASE = '2024-10-31'
URL = f'https://fdc.nal.usda.gov/fdc-datasets/FoodData_Central_survey_food_csv_{RELEASE}.zip'
DL_DIR = pathlib.Path(os.environ.get('FM_TMP') or tempfile.gettempdir()) / 'fndds'
OUT = pathlib.Path(__file__).resolve().parent.parent / 'app' / 'assets' / 'foods.json.gz'

# FNDDS nutrient numbers
N_KCAL, N_PROT, N_CARB, N_FAT, N_ALC = '208', '203', '205', '204', '221'

# Everyday staples: exact FNDDS description -> (rank, extra search names). Rank orders search ties
# (bigger first) so "rice" finds plain cooked white rice before "rice pudding".
STAPLES = {
    'Chicken breast, baked, broiled, or roasted, skin not eaten, from raw': (100, ['chicken breast', 'grilled chicken', 'chicken']),
    'Chicken breast, NS as to cooking method, skin not eaten': (60, ['chicken breast']),
    'Chicken thigh, baked, broiled, or roasted, skin not eaten, from raw': (50, ['chicken thigh']),
    'Rice, white, cooked, no added fat': (100, ['white rice', 'rice', 'cooked rice']),
    'Rice, brown, cooked, no added fat': (80, ['brown rice', 'rice']),
    'Rice, cooked, NFS': (60, ['rice']),
    'Banana, raw': (100, ['banana', 'bananas']),
    'Oats, raw': (100, ['oats', 'rolled oats', 'porridge oats', 'oat flakes']),
    'Oatmeal, regular or quick, made with water, no added fat': (90, ['oatmeal', 'porridge', 'oats cooked']),
    'Oatmeal, regular or quick, made with milk, no added fat': (70, ['oatmeal with milk', 'porridge with milk']),
    'Egg, whole, boiled or poached': (100, ['egg', 'eggs', 'boiled egg', 'poached egg']),
    'Egg, whole, fried, NS as to fat': (80, ['fried egg', 'eggs']),
    'Egg, whole, raw': (60, ['egg', 'eggs', 'raw egg']),
    'Egg omelet or scrambled egg, NS as to fat': (80, ['scrambled eggs', 'omelette', 'eggs']),
    'Egg white omelet, scrambled, or fried, no added fat': (60, ['egg white', 'egg whites']),
    'Pizza, cheese, from restaurant or fast food, medium crust': (100, ['pizza', 'cheese pizza', 'margherita pizza']),
    'Pizza with pepperoni, from restaurant or fast food, medium crust': (80, ['pepperoni pizza', 'pizza']),
    'Nutritional drink or shake, high protein, ready-to-drink, NFS': (100, ['protein shake', 'protein drink']),
    'Nutritional powder mix, whey based, NFS': (95, ['protein powder', 'whey', 'whey protein', 'protein shake powder']),
    'Nutritional powder mix, high protein, NFS': (70, ['protein powder']),
    'Milk, whole': (90, ['whole milk', 'milk', 'full fat milk']),
    'Milk, reduced fat (2%)': (100, ['milk', '2% milk', 'semi skimmed milk']),
    'Milk, low fat (1%)': (70, ['1% milk', 'milk']),
    'Milk, fat free (skim)': (70, ['skim milk', 'skimmed milk', 'milk']),
    'Bread, white': (100, ['white bread', 'bread', 'toast']),
    'Bread, whole wheat': (90, ['whole wheat bread', 'wholemeal bread', 'brown bread', 'bread']),
    'Apple, raw': (100, ['apple', 'apples']),
    'Orange, raw': (100, ['orange', 'oranges']),
    'Fish, salmon, baked or broiled': (100, ['salmon']),
    'Fish, salmon, raw': (60, ['salmon raw']),
    'Fish, tuna, canned': (100, ['tuna', 'canned tuna', 'tinned tuna']),
    'Fish, tuna, cooked': (60, ['tuna steak']),
    'Yogurt, Greek, nonfat milk, plain': (100, ['greek yogurt', 'greek yoghurt', 'skyr', 'yogurt']),
    'Yogurt, Greek, whole milk, plain': (70, ['greek yogurt full fat', 'greek yoghurt']),
    'Cheese, cottage, low fat': (100, ['cottage cheese', 'low fat cottage cheese']),
    'Cheese, cottage, NFS': (80, ['cottage cheese']),
    'Pasta, cooked': (100, ['pasta', 'spaghetti', 'noodles', 'macaroni', 'penne']),
    'Pasta, whole grain, cooked': (70, ['whole wheat pasta', 'pasta']),
    'Potato, baked, peel eaten': (100, ['potato', 'baked potato', 'jacket potato', 'potatoes']),
    'Potato, boiled, from fresh, peel not eaten, no added fat': (80, ['boiled potato', 'potatoes']),
    'Potato, french fries, NFS': (80, ['fries', 'french fries', 'chips']),
    'Sweet potato, baked, no added fat': (80, ['sweet potato']),
    'Broccoli, fresh, cooked, no added fat': (100, ['broccoli']),
    'Broccoli, raw': (70, ['broccoli raw']),
    'Beef, steak, sirloin, lean only eaten': (100, ['steak', 'sirloin steak', 'beef steak']),
    'Beef, steak, NFS': (70, ['steak']),
    'Beef, ground': (90, ['ground beef', 'minced beef', 'beef mince', 'mince']),
    'Peanut butter': (100, ['peanut butter', 'pb']),
    'Coffee, brewed': (100, ['coffee', 'black coffee']),
    'Avocado, raw': (100, ['avocado']),
    'Cheese, Cheddar': (100, ['cheddar', 'cheese']),
    'Beer': (100, ['beer', 'lager']),
    'Water, tap': (60, ['water']),
    'Almonds, unsalted': (90, ['almonds', 'nuts']),
    'Bagel': (80, ['bagel']),
    'Tortilla, flour': (80, ['tortilla', 'wrap']),
    'Turkey, light meat, roasted, skin not eaten': (80, ['turkey breast', 'turkey']),
    'Hamburger, NFS': (80, ['burger', 'hamburger']),
    'Strawberries, raw': (80, ['strawberries', 'strawberry']),
    'Blueberries, raw': (80, ['blueberries', 'blueberry']),
    'Grapes, raw': (70, ['grapes']),
    'Carrots, raw': (70, ['carrot', 'carrots']),
    'Spinach, raw': (70, ['spinach']),
    'Lettuce, raw': (60, ['lettuce', 'salad leaves']),
    'Tomatoes, raw': (70, ['tomato', 'tomatoes']),
    'Cucumber, raw': (60, ['cucumber']),
    'Olive oil': (80, ['olive oil', 'oil']),
    'Butter, NFS': (80, ['butter']),
    'Honey': (60, ['honey']),
    'Sugar, white, granulated or lump': (60, ['sugar']),
    'Orange juice, 100%, NFS': (80, ['orange juice', 'oj', 'juice']),
    'Apple juice, 100%': (60, ['apple juice', 'juice']),
    'Soft drink, cola': (70, ['cola', 'coke', 'soda']),
    'Wine, red': (60, ['red wine', 'wine']),
    'Wine, white': (60, ['white wine', 'wine']),
    'Soybean curd': (70, ['tofu']),
    'Black beans, from canned, no added fat': (60, ['black beans', 'beans']),
    'Lentils, from dried, no added fat': (60, ['lentils']),
    'Hummus, plain': (60, ['hummus', 'houmous']),
    'Cereal or Granola bar, NFS': (60, ['granola bar', 'cereal bar']),
    'Pork, chop, lean only eaten': (60, ['pork chop', 'pork']),
    'Shrimp, steamed or boiled': (60, ['shrimp', 'prawns']),
    'Ice cream, vanilla': (60, ['ice cream']),
    'Chocolate milk, reduced fat (2%)': (60, ['chocolate milk']),
    'Nutrition bar or meal replacement bar, NFS': (80, ['protein bar']),
}

# Families where FNDDS writes "Group, kind": "Fish, salmon" -> "salmon"
FAMILY_DROP = {'fish', 'beef', 'pork', 'lamb', 'veal'}
SKIP_ALT = re.compile(r'^(ns |nfs|made with|all types|from |with |no |yes|\d)', re.I)


def download(zpath: pathlib.Path):
    zpath.parent.mkdir(parents=True, exist_ok=True)
    print('downloading', URL)
    req = urllib.request.Request(URL, headers={'User-Agent': 'fightmilk-gen-foods'})
    with urllib.request.urlopen(req, timeout=120) as r:
        data = r.read()
    zpath.write_bytes(data)


def rnd(x, d=1):
    v = round(float(x), d)
    return int(v) if v == int(v) else v


def simple_names(desc: str):
    """Our rule-made common names: 'Cheese, cottage, low fat' -> 'cottage cheese'."""
    out = []
    base = re.sub(r'\s*\([^)]*\)', '', desc)
    segs = [s.strip() for s in base.split(',') if s.strip()]
    if len(segs) >= 2 and ' ' not in segs[0] and len(segs[1].split()) <= 2 and not SKIP_ALT.match(segs[1]):
        first, second = segs[0].lower(), segs[1].lower()
        if first in FAMILY_DROP:
            out.append(second if first == 'fish' else f'{second} {first}' if len(second.split()) > 1 else second)
        else:
            out.append(f'{second} {first}')
    return out


def build(zpath: pathlib.Path, downloaded: str):
    z = zipfile.ZipFile(zpath)
    pre = f'FoodData_Central_survey_food_csv_{RELEASE}/'

    def rows(name):
        return csv.DictReader(io.StringIO(z.read(pre + name).decode('utf-8')))

    foods = {r['fdc_id']: ' '.join(r['description'].split()) for r in rows('food.csv')}
    code = {r['fdc_id']: r['food_code'] for r in rows('survey_fndds_food.csv')}
    nut = {}
    for r in rows('food_nutrient.csv'):
        if r['nutrient_id'] in (N_KCAL, N_PROT, N_CARB, N_FAT, N_ALC):
            nut.setdefault(r['fdc_id'], {})[r['nutrient_id']] = float(r['amount'] or 0)
    extra = {}
    for r in rows('food_attribute.csv'):
        if r['food_attribute_type_id'] == '1001' and r['value'].strip():
            extra.setdefault(r['fdc_id'], []).append(r['value'].strip())
    portions = {}
    for r in sorted(rows('food_portion.csv'), key=lambda r: (r['fdc_id'], int(r['seq_num'] or 0))):
        g = rnd(float(r['gram_weight'] or 0), 1 if float(r['gram_weight'] or 0) >= 1 else 2)
        if g <= 0:
            continue
        label = ' '.join(r['portion_description'].split())
        if label.lower().startswith('guideline amount'):  # FNDDS coding aids, not real portions
            continue
        if label.lower() == 'quantity not specified':
            label = 'typical portion'
        lst = portions.setdefault(r['fdc_id'], [])
        if all(l != label for l, _ in lst):
            if label == 'typical portion':
                lst.insert(0, (label, g))
            else:
                lst.append((label, g))

    missing = set(STAPLES) - set(foods.values())
    if missing:
        print('WARNING staples not in FNDDS:', sorted(missing))

    out, flagged = [], []
    for fid, desc in foods.items():
        n = nut.get(fid)
        if not n:  # 'Milk, human' has no nutrient rows in this release: leave it out
            continue
        kcal, p, c, f, a = (n.get(k, 0.0) for k in (N_KCAL, N_PROT, N_CARB, N_FAT, N_ALC))
        if min(kcal, p, c, f, a) < 0:
            raise SystemExit(f'negative nutrient in {desc}')
        kcal, p, c, f, a = rnd(kcal, 0), rnd(p), rnd(c), rnd(f), rnd(a)  # check what the app will see
        calc = 4 * p + 4 * c + 9 * f + 7 * a
        if abs(calc - kcal) > max(15.0, 0.15 * kcal):
            flagged.append((desc, kcal, round(calc), code[fid]))
        rank, alts = STAPLES.get(desc, (0, []))
        names, seen = [], {desc.lower()}
        words = set(re.findall(r'[a-z]+', desc.lower()))
        # FNDDS extra descriptions only when they share a word with the name ("basmati or jasmine rice"),
        # so cooking notes like "cooking spray" or cut names like "bottom" do not pull the food into searches
        ext = [e for e in extra.get(fid, []) if len(e) >= 4 and not SKIP_ALT.match(e) and words & set(re.findall(r'[a-z]+', e.lower()))]
        for s in alts + simple_names(desc) + ext:
            k = s.lower()
            if k not in seen and len(names) < 4:
                seen.add(k)
                names.append(k)
        por = portions.get(fid, [])[:8]
        row = [code[fid], desc, names, rnd(kcal, 0), rnd(p), rnd(c), rnd(f), [list(x) for x in por], rank]
        if a > 0:
            row.append(rnd(a))
        out.append(row)
    out.sort(key=lambda r: int(r[0]))
    doc = {
        'v': 1,
        'source': 'USDA FoodData Central, FNDDS 2021-2023 (Survey foods, FDC release ' + RELEASE + ')',
        'licence': 'public domain (CC0 1.0)',
        'url': URL,
        'release': RELEASE,
        'downloaded': downloaded,
        'count': len(out),
        'fields': ['id', 'name', 'alt', 'kcal100', 'p100', 'c100', 'f100', 'portions', 'rank', 'alcohol100 (only when > 0)'],
        # foods whose label kcal is off 4P+4C+9F+7A by more than 15% (FNDDS uses food-specific Atwater
        # factors, e.g. bran, cocoa, vinegar); the numbers are USDA's and kept as they are
        'kcalFlagged': sorted(x[3] for x in flagged),
        'foods': out,
    }
    raw = json.dumps(doc, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
    gz = gzip.compress(raw, compresslevel=9, mtime=0)
    OUT.write_bytes(gz)
    print(f'{len(out)} foods, {sum(len(r[7]) for r in out)} portions, raw {len(raw)} B, gz {len(gz)} B -> {OUT}')
    print(f'{len(flagged)} foods where kcal differs from 4P+4C+9F+7A by >15% (FNDDS uses food-specific factors):')
    for d, k, cc, _ in flagged[:15]:
        print(f'   {k:5.0f} vs {cc:5d}  {d}')


def main():
    args = sys.argv[1:]
    zpath = DL_DIR / f'FoodData_Central_survey_food_csv_{RELEASE}.zip'
    if '--zip' in args:
        zpath = pathlib.Path(args[args.index('--zip') + 1])
    stamp = zpath.with_suffix('.downloaded')
    if not zpath.exists():
        if '--offline' in args:
            raise SystemExit(f'no {zpath}; run without --offline to download')
        download(zpath)
        stamp.write_text(datetime.date.today().isoformat())
    downloaded = stamp.read_text().strip() if stamp.exists() else datetime.date.fromtimestamp(zpath.stat().st_mtime).isoformat()
    build(zpath, downloaded)


if __name__ == '__main__':
    main()
