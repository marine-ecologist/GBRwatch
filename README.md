# GBR bleaching watch

`docs/index.html` is the dashboard. `watch/update.R` adds each new day of NOAA CoralTemp, SST anomaly and DHW to `docs/data`,
run daily by `.github/workflows/gbrwatch.yml`. It catches up on missed days by itself.

- `sst.csv`, `ssta.csv`, `dhw.csv`, `hs.csv` (HotSpot), `baa.csv` (alert level 0 to 7): one row per reef, one column per day since 1 September. They restart each 1 September, when the finished season moves to `history/`.
- `weights.csv`, `reefs.json`, `land.json`: made once by `watch/build_reefs.R` from `gbr_reefs.rds`.
- `annual_sst.csv`, `annual_ssta.csv`, `annual_hs.csv`: each reef's mean temperature, anomaly and HotSpot in each year since 1985.
- `annual_dhw.csv`, `annual_baa.csv` (alert level 0 to 7): each reef's highest value in each year since 1985.
- `annual_days.csv`: how many days each year's mean covers. The daily update adds each new day to the current year.
- `gbr_sst.csv`: daily temperature (`sst`) and anomaly (`ssta`) averaged over all reefs, 1985 to now. The daily update adds to it.
- `mmm.csv`: each reef's maximum monthly mean (copied from `reefs.json`), for reference. Nothing reads it.
- `enso.csv`, `enso_week.csv`: NOAA Climate Prediction Center's relative Niño-3.4 index, 3-month values since 1950 and the latest week.
- `history/`: one compressed file per past season (1 September to 31 August) with daily temperature, anomaly and DHW for every reef, from 25 March 1985, and a `-heat` file with HotSpot and alert level. `index.json` lists them. The daily update adds each season when it ends. The format is described in `watch/update.R`.
- `parquet/` (outside `docs/data`): the past seasons again for analysis, one Parquet table per season with a row per reef and day: `ID`, `date`, `sst`, `ssta`, `hotspot`, `dhw` and `alert`. In R, `arrow::open_dataset("parquet/")` opens them all as one table. A season is added by `watch/parquet.py` when it ends, because saving the current one again every day would make the repository grow by hundreds of MB a year. Until then it is in the CSV files.
- `sectors.json`: the 2026 event tab's 10 regions, north to south, with the reefs in each and a simplified outline. They follow the AIMS Long-Term Monitoring Program's sectors, with Cape Upstart shared between Townsville and Whitsunday. Made once by `watch/build_sectors.R`.

## Where the data comes from

Two GitHub Actions workflows make every changing file in `docs/data` from NOAA's own files:

- **GBR bleaching watch** (`watch/update.R`) runs every day and adds new days.
- **Rebuild data from NOAA** (`watch/rebuild.py`) is run by hand from the Actions tab. It reads every daily file since 1985 and makes the whole record again. It reports how the rebuild compares with the live data, and replaces the live data only if you tick "Replace the live data with the rebuild".

Every reef value is the area-weighted mean of the 5 km cells the reef overlaps (`weights.csv`), leaving out cells without data. HotSpot is NOAA's grid, with cells below 0 counted as 0 before averaging. Alert level is NOAA's daily grid (`baa5`): each reef gets the level that covers the largest share of its area, the higher one in a tie. NOAA's DHW and alert level start on 25 March 1985.

`weights.csv`, `mmm.csv`, `reefs.json`, `land.json` and `sectors.json` describe the reefs and don't change from day to day, so neither workflow makes them.
