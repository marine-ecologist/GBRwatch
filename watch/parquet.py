"""Save each finished season as a Parquet table for analysis, one row per reef and day.

  python parquet.py <data dir> <output folder> [all]

Reads the season files in <data dir>/history and writes {season}.parquet, for example 2023-24.parquet, with
ID, date, sst, ssta, hotspot, dhw and alert (0 to 7). Seasons already saved are skipped unless "all" is given.
Needs numpy and pyarrow.
"""
import datetime as dt, json, os, sys
import numpy as np
import pyarrow as pa
import pyarrow.parquet as pq
from rebuild import FILES, GONE, Weights, unpack
import gzip

COLUMNS = {"sst": "sst", "ssta": "ssta", "hs": "hotspot", "dhw": "dhw", "baa": "alert"}


def season_table(folder, year, start, days, ids):
    values = {}
    for suffix, keys in FILES.items():
        with gzip.open(os.path.join(folder, "history", f"{year}{suffix}.bin.gz")) as f:
            values.update(zip(keys, unpack(f.read(), len(ids), days)))
    dates = np.arange(np.datetime64(start), np.datetime64(start) + np.timedelta64(days, "D"))
    columns = {
        "ID": pa.DictionaryArray.from_arrays(np.repeat(np.arange(len(ids), dtype=np.int32), days), ids).cast(pa.string()),
        "date": pa.array(np.tile(dates, len(ids)), pa.date32()),
    }
    for key, name in COLUMNS.items():
        v = values[key].ravel()
        whole = key == "baa"
        columns[name] = pa.array(v // 100 if whole else v / 100, pa.int8() if whole else pa.float64(), mask=v == GONE)
    return pa.table(columns)


def main(folder, out, everything=False):
    ids = Weights(folder).ids
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(folder, "history", "index.json")) as f:
        seasons = json.load(f)
    for s in seasons:
        start = dt.date.fromisoformat(s["start"])
        year = start.year - (start.month < 9)
        path = os.path.join(out, f"{year}-{(year + 1) % 100:02d}.parquet")
        if os.path.exists(path) and not everything:
            continue
        pq.write_table(season_table(folder, year, start, s["days"], ids), path, compression="zstd", compression_level=19)
        print("Saved", path)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], "all" in sys.argv[3:])
