# GBR bleaching watch

`docs/index.html` is the dashboard. `watch/update.R` adds each new day of NOAA CoralTemp, SST anomaly and DHW to `docs/data`,
run daily by `.github/workflows/gbrwatch.yml`. It catches up on missed days by itself.

- `sst.csv`, `ssta.csv`, `dhw.csv`: one row per reef, one column per day since 1 September. They restart each 1 September.
- `weights.csv`, `reefs.json`, `land.json`: made once by `watch/build_reefs.R` from `gbr_reefs.rds`.
- `annual_sst.csv`, `annual_ssta.csv`, `annual_hs.csv`: each reef's mean temperature, anomaly and HotSpot in each year since 1985.
- `annual_dhw.csv`, `annual_baa.csv` (alert level 0 to 7): each reef's highest value in each year since 1985.
- `annual_days.csv`: how many days each year's mean covers. The daily update adds each new day to the current year.
- `gbr_sst.csv`: daily temperature averaged over all reefs, 1985 to now. The daily update adds to it.
- `mmm.csv`: each reef's maximum monthly mean (copied from `reefs.json`), the baseline for HotSpot and alert levels.
- `enso.csv`, `enso_week.csv`: NOAA Climate Prediction Center's relative Niño-3.4 index, 3-month values since 1950 and the latest week.
