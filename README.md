# GBR bleaching watch

`docs/index.html` is the dashboard. `watch/update.R` adds each new day of NOAA CoralTemp, SST anomaly and DHW to `docs/data`,
run daily by `.github/workflows/gbrwatch.yml`. It catches up on missed days by itself.

- `sst.csv`, `ssta.csv`, `dhw.csv`: one row per reef, one column per day since 1 September. They restart each 1 September.
- `weights.csv`, `reefs.json`, `land.json`: made once by `watch/build_reefs.R` from `gbr_reefs.rds`.
- `annual.csv`: yearly DHW maxima per reef, 1985 to early 2025.
- `gbr_sst.csv`: daily temperature averaged over all reefs, 1985 to now. The daily update adds to it.
