"""Rebuild every data file of the dashboard from NOAA's daily files, 1985 to now.

  python rebuild.py fetch <data dir> <first year> <last year> <out .npz>
  python rebuild.py build <data dir> <folder of .npz files> <report .md>

fetch reads each day of CoralTemp v3.1 SST, SST anomaly, DHW, HotSpot and alert level straight from NOAA
Coral Reef Watch and averages it over each reef with weights.csv (alert: the level covering most of the reef). It reads only the part of each file that covers the reef.
build compares the result with the files in <data dir>, writes the report, then writes the new files there.
A season file whose values have not changed is left alone, so the repository does not grow for nothing.
Run by .github/workflows/rebuild.yml. New days are added by update.R. Needs numpy, h5py and requests.
"""
import csv, datetime as dt, glob, gzip, io, json, os, sys, time
from multiprocessing import Pool
import numpy as np

BASE = "https://www.star.nesdis.noaa.gov/pub/sod/mecb/crw/data/5km/v3.1_op/nc/v1.0/daily"
PRODUCTS = {  # folder and file name, variable, first day, plausible range (as in update.R)
    "sst": ("sst", "coraltemp_v3.1_", "analysed_sst", dt.date(1985, 1, 1), (-2, 45)),
    "ssta": ("ssta", "ct5km_ssta_v3.1_", "sea_surface_temperature_anomaly", dt.date(1985, 1, 1), (-15, 15)),
    "dhw": ("dhw", "ct5km_dhw_v3.1_", "degree_heating_week", dt.date(1985, 3, 25), (0, 100)),
    "hs": ("hs", "ct5km_hs_v3.1_", "hotspot", dt.date(1985, 1, 1), (-15, 15)),
    "baa": ("baa5", "ct5km_baa5_v3.1_", "bleaching_alert_area", dt.date(1985, 3, 25), (0, 7)),
}
FILES = {"": ("sst", "ssta", "dhw"), "-heat": ("hs", "baa")}  # the two files of a past season
START = dt.date(1985, 1, 1)
SEASONS_FROM = dt.date(1985, 3, 25)
GONE = -32768  # no data, in hundredths
DAY = dt.timedelta(days=1)


def table(path):
    with open(path, newline="") as f:
        return list(csv.reader(f))


class Weights:
    def __init__(self, folder):
        rows = table(os.path.join(folder, "weights.csv"))[1:]
        self.ids = list(dict.fromkeys(r[0] for r in rows))
        at = {k: i for i, k in enumerate(self.ids)}
        self.reef = np.array([at[r[0]] for r in rows])
        self.lon = np.array([float(r[1]) for r in rows])
        self.lat = np.array([float(r[2]) for r in rows])
        self.m2 = np.array([float(r[3]) for r in rows])

    def mean(self, v):  # area-weighted mean per reef, in whole hundredths
        ok = np.isfinite(v)
        n = len(self.ids)
        s = np.bincount(self.reef[ok], v[ok] * self.m2[ok], n)
        m = np.bincount(self.reef[ok], self.m2[ok], n)
        out = np.full(n, GONE, np.int16)
        out[m > 0] = np.rint(100 * s[m > 0] / m[m > 0])
        return out

    def level(self, v):  # the alert level covering the largest area of each reef, the higher one in a tie
        ok = np.isfinite(v)
        n = len(self.ids)
        area = np.bincount(self.reef[ok] * 8 + v[ok].astype(int), self.m2[ok], n * 8).reshape(n, 8).round()
        return np.where(area.any(1), 100 * (7 - area[:, ::-1].argmax(1)), GONE).astype(np.int16)


class Remote(io.RawIOBase):
    """A file on a web server, read in pieces."""
    BLOCK = 1 << 16
    session = None

    def __init__(self, url):
        import requests
        Remote.session = Remote.session or requests.Session()
        self.url, self.at, self.size, self.blocks = url, 0, None, {}
        self.block(0)

    def get(self, a, b):
        import requests
        for wait in (1, 2, 4, 8, 16, 32):
            try:
                r = Remote.session.get(self.url, headers={"Range": f"bytes={a}-{b}"}, timeout=60)
                if r.status_code == 404:
                    raise FileNotFoundError(self.url)
                if r.status_code == 206:
                    self.size = int(r.headers["Content-Range"].split("/")[1])
                    return r.content
            except requests.RequestException:
                pass
            time.sleep(wait)
        raise OSError("Download failed: " + self.url)

    def block(self, i):
        if i not in self.blocks:
            self.blocks[i] = self.get(i * self.BLOCK, (i + 1) * self.BLOCK - 1)
        return self.blocks[i]

    def readable(self): return True
    def seekable(self): return True
    def tell(self): return self.at

    def seek(self, to, whence=0):
        self.at = to + (0, self.at, self.size)[whence]
        return self.at

    def readinto(self, buffer):
        n = min(len(buffer), self.size - self.at)
        if n <= 0:
            return 0
        if n > self.BLOCK:
            data = self.get(self.at, self.at + n - 1)
        else:
            i, off = divmod(self.at, self.BLOCK)
            data = self.block(i)
            while len(data) < off + n:
                i += 1
                data += self.block(i)
            data = data[off:off + n]
        buffer[:len(data)] = data
        self.at += len(data)
        return len(data)


def one_file(job):  # None when NOAA has no such file
    import h5py
    key, day = job
    source, prefix, var, _, (low, high) = PRODUCTS[key]
    url = f"{BASE}/{source}/{day:%Y}/{prefix}{day:%Y%m%d}.nc"
    try:
        with h5py.File(Remote(url), "r") as f:
            d, lat, lon = f[var], f["lat"][:], f["lon"][:]
            stamp = dt.datetime(1981, 1, 1) + dt.timedelta(seconds=float(f["time"][0]))
            if stamp.date() != day:
                raise ValueError(f"{url} holds {stamp}")
            j = np.rint((W.lat - lat[0]) / np.median(np.diff(lat))).astype(int)  # SST runs south to north, the others north to south
            i = np.rint((W.lon - lon[0]) / np.median(np.diff(lon))).astype(int)
            assert abs(lat[j] - W.lat).max() < 1e-3 and abs(lon[i] - W.lon).max() < 1e-3
            raw = d[0, j.min():j.max() + 1, i.min():i.max() + 1][j - j.min(), i - i.min()]
            attr = lambda name, default: float(np.ravel(d.attrs.get(name, default))[0])
            v = np.where(raw == attr("_FillValue", GONE), np.nan, raw * attr("scale_factor", 1) + attr("add_offset", 0))
    except FileNotFoundError:
        return key, day, None
    if not np.isfinite(v).any() or np.nanmin(v) < low or np.nanmax(v) > high:
        raise ValueError(f"Values out of range in {url}")
    if key == "hs":
        v = np.maximum(v, 0)  # NOAA's grid goes below 0 where the water is cooler than the summer peak; that is no HotSpot
    return key, day, W.level(v) if key == "baa" else W.mean(v)


def fetch(folder, first, last, out):
    global W
    W = Weights(folder)
    today = dt.datetime.now(dt.timezone.utc).date()
    a, b = max(START, dt.date(first, 1, 1)), min(today, dt.date(last, 12, 31))
    days = [a + k * DAY for k in range((b - a).days + 1)]
    data = {k: np.full((len(days), len(W.ids)), GONE, np.int16) for k in PRODUCTS}
    have = {k: np.zeros(len(days), bool) for k in PRODUCTS}
    jobs = [(k, d) for d in days for k in PRODUCTS if d >= PRODUCTS[k][3]]
    began = time.time()
    with Pool(8) as pool:
        for n, (key, day, v) in enumerate(pool.imap_unordered(one_file, jobs, chunksize=4), 1):
            if v is not None:
                data[key][(day - a).days] = v
                have[key][(day - a).days] = True
            elif day < today - 5 * DAY:
                raise SystemExit(f"NOAA has no {key} file for {day}")
            if n % 500 == 0:
                print(n, "of", len(jobs), "files,", round(time.time() - began), "s", flush=True)
    np.savez_compressed(out, first=str(a), **data, **{"have_" + k: v for k, v in have.items()})
    print("Read", sum(int(v.sum()) for v in have.values()), "files in", round(time.time() - began), "s")


# ---- build ----
def text(v, digits):  # numbers as R's write.csv prints them: no trailing zeros
    if not np.isfinite(v):
        return ""
    s = f"{v:.{digits}f}".rstrip("0").rstrip(".")
    return "0" if s == "-0" else s


def write(path, head, rows):
    with open(path + ".tmp", "w", newline="") as f:
        f.write(",".join(head) + "\n")
        f.writelines(",".join(r) + "\n" for r in rows)
    os.replace(path + ".tmp", path)


def pack(a):  # the season format described in update.R
    d = np.diff(a.astype(np.int64), axis=1, prepend=0) % 65536
    return np.ascontiguousarray(d.astype("<u2")).view(np.uint8).reshape(-1, 2).T.tobytes()


def unpack(b, n, days):
    size = n * days
    for k in range(len(b) // (2 * size)):
        x = np.frombuffer(b, np.uint8, 2 * size, 2 * size * k).reshape(2, -1).astype(np.int64)
        yield (np.cumsum((x[0] + 256 * x[1]).reshape(n, days), 1) % 65536).astype(np.uint16).view(np.int16)


def numbers(rows):
    return np.array([[float(v) if v not in ("", "NA") else np.nan for v in r] for r in rows])


def build(folder, parts, report):
    W = Weights(folder)
    n = len(W.ids)
    shards = sorted((dict(np.load(f)) for f in glob.glob(os.path.join(parts, "**", "*.npz"), recursive=True)), key=lambda s: str(s["first"]))
    at = START
    for s in shards:  # no gap and no overlap between the parts
        assert str(s["first"]) == str(at), (str(s["first"]), str(at))
        at += len(s["sst"]) * DAY
    data = {k: np.concatenate([s[k] for s in shards]) for k in PRODUCTS}
    have = np.all([np.concatenate([s["have_" + k] for s in shards]) for k in PRODUCTS], axis=0)
    end = int(np.flatnonzero(have)[-1]) + 1  # keep the products on the same days
    skip = (SEASONS_FROM - START).days
    assert have[skip:end].all(), "a day is missing"
    data = {k: v[:end] for k, v in data.items()}
    dates = [START + k * DAY for k in range(end)]
    last = dates[-1]
    lines = [f"# Rebuild of the GBRwatch data from NOAA, {START} to {last}", "",
             f"{n} reefs, {end} days, {sum(end - (PRODUCTS[k][3] - START).days for k in PRODUCTS)} NOAA files.", "",
             "| File | Values compared | Different | Largest difference |", "|---|---|---|---|"]

    def compare(name, old, new, note=""):
        old, new = np.asarray(old, float), np.asarray(new, float)
        both = np.isfinite(old) & np.isfinite(new)
        gap = np.abs(old - new)[both]
        differ = int((gap > 1e-9).sum()) + int((np.isfinite(old) != np.isfinite(new)).sum())
        lines.append(f"| {name}{note} | {old.size} | {differ} | {gap.max() if gap.size else 0:.4f} |")
        return differ

    # Finished seasons
    this = last.year - (last.month < 9)
    os.makedirs(os.path.join(folder, "history"), exist_ok=True)
    index, kept = [], 0
    for y in range(1984, this):
        a, b = max(SEASONS_FROM, dt.date(y, 9, 1)), dt.date(y + 1, 9, 1)
        index.append({"start": str(a), "days": (b - a).days})
        for suffix, keys in FILES.items():
            part = [data[k][(a - START).days:(b - START).days].T for k in keys]
            packed = b"".join(pack(p) for p in part)
            name = f"history/{y}{suffix}.bin.gz"
            path = os.path.join(folder, name)
            old = gzip.open(path).read() if os.path.exists(path) else b""
            if len(old) == len(packed):
                before = np.concatenate([p.ravel() for p in unpack(old, n, (b - a).days)]) / 100
                after = np.concatenate([p.ravel() for p in part]) / 100
                compare(name, before, after)
            else:
                lines.append(f"| {name} | 0 | new | |")
            if old == packed:
                kept += 1
                continue
            with open(path, "wb") as f:
                f.write(gzip.compress(packed, 9, mtime=0))
    with open(os.path.join(folder, "history", "index.json"), "w") as f:
        f.write("[\n" + ",\n".join(json.dumps(e) for e in index) + "\n]\n")

    # This season, one column a day
    a = (dt.date(this, 9, 1) - START).days
    for key in PRODUCTS:
        path = os.path.join(folder, key + ".csv")
        season = np.where(data[key][a:] == GONE, np.nan, data[key][a:] / 100)
        new = {str(d): season[k] for k, d in enumerate(dates[a:])}
        if os.path.exists(path):
            old = table(path)
            shared = [k for k, d in enumerate(old[0]) if d in new]
            assert [r[0] for r in old[1:]] == W.ids
            compare(key + ".csv", numbers([[r[k] for k in shared] for r in old[1:]]), np.array([new[old[0][k]] for k in shared]).T)
        else:
            lines.append(f"| {key}.csv | 0 | new | |")
        write(path, ["ID"] + list(new), ([i] + [text(v, 2) for v in r] for i, r in zip(W.ids, season.T)))

    # Average of all reefs, every day
    real = {k: np.where(v == GONE, np.nan, v / 100) for k, v in data.items()}
    path = os.path.join(folder, "gbr_sst.csv")
    old = {r[0]: r[1:] for r in table(path)[1:]}
    rows = {str(d): (np.nanmean(real["sst"][k]), np.nanmean(real["ssta"][k])) for k, d in enumerate(dates)}
    shared = [d for d in rows if d in old]
    for c, name in enumerate(("temperature", "anomaly")):
        compare("gbr_sst.csv", [numbers([[old[d][c]]])[0, 0] for d in shared], [round(rows[d][c], 3) for d in shared], ", " + name)
    write(path, ["date", "sst", "ssta"], ([d, text(v[0], 3), text(v[1], 3)] for d, v in rows.items()))

    # Yearly values: means of temperature, anomaly and HotSpot, highs of DHW and alert level
    year = np.array([d.year for d in dates])
    years = list(range(START.year, last.year + 1))
    top = lambda v: np.where(np.isfinite(v).any(0), np.max(np.where(np.isfinite(v), v, -1), 0), np.nan)
    daily = {"sst": (real["sst"], None, 4), "ssta": (real["ssta"], None, 4), "hs": (real["hs"], None, 4),
             "dhw": (real["dhw"], top, 2), "baa": (real["baa"], top, 0)}
    for key, (v, high, digits) in daily.items():
        new = np.array([high(v[year == y]) if high else v[year == y].mean(0) for y in years]).T
        path = os.path.join(folder, f"annual_{key}.csv")
        old = table(path)
        assert [r[0] for r in old[1:]] == W.ids
        done = [y for y in years if y < last.year and str(y) in old[0]]
        compare(f"annual_{key}.csv", numbers([[r[old[0].index(str(y))] for y in done] for r in old[1:]]),
                np.round(new[:, [y - years[0] for y in done]], digits), ", finished years")
        write(path, ["ID"] + [str(y) for y in years], ([i] + ([text(q, digits) if digits else ("" if np.isnan(q) else str(int(q))) for q in r]) for i, r in zip(W.ids, new)))
    write(os.path.join(folder, "annual_days.csv"), ["year", "days"], ([str(y), str(int((year == y).sum()))] for y in years))
    lines += ["", f"{kept} of {len(index) * len(FILES)} season files are unchanged."]
    with open(report, "w") as f:
        f.write("\n".join(lines) + "\n")
    print("\n".join(lines))


if __name__ == "__main__":
    if sys.argv[1] == "fetch":
        fetch(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5])
    else:
        build(*sys.argv[2:5])
