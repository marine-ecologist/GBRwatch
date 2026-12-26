# Daily update of the dashboard: CoralTemp SST, SST anomaly, DHW, HotSpot and alert level per reef,
# all from NOAA Coral Reef Watch: area-weighted means, and for alert level the level covering most of the reef.
# Usage: Rscript update.R <data dir>   (needs ncdf4 and the curl command)
# Fetches every day missing since 1 September, so a missed run repairs itself.
library(ncdf4)
folder <- commandArgs(TRUE)[1]
base <- "https://www.star.nesdis.noaa.gov/pub/sod/mecb/crw/data/5km/v3.1_op/nc/v1.0/daily"
products <- list(
  sst = list(var = "analysed_sst", url = "%%Y/coraltemp_v3.1_%%Y%%m%%d.nc", range = c(-2, 45)),
  ssta = list(var = "sea_surface_temperature_anomaly", url = "%%Y/ct5km_ssta_v3.1_%%Y%%m%%d.nc", range = c(-15, 15)),
  dhw = list(var = "degree_heating_week", url = "%%Y/ct5km_dhw_v3.1_%%Y%%m%%d.nc", range = c(0, 100)),
  hs = list(var = "hotspot", url = "%%Y/ct5km_hs_v3.1_%%Y%%m%%d.nc", range = c(-15, 15)),
  baa = list(var = "bleaching_alert_area", url = "%%Y/ct5km_baa5_v3.1_%%Y%%m%%d.nc", range = c(0, 7), dir = "baa5"))
w <- read.csv(file.path(folder, "weights.csv"), colClasses = c(ID = "character"))
ids <- unique(w$ID)

read_grid <- function(file, p, day) {
  nc <- nc_open(file)
  on.exit(nc_close(nc))
  dims <- nc$var[[p$var]]$dim
  stopifnot(identical(vapply(dims, function(d) d$name, ""), c("lon", "lat", "time")), dims[[3]]$len == 1)
  stopifnot(as.Date(as.POSIXct("1981-01-01", tz = "UTC") + dims[[3]]$vals) == day,
            grepl("^seconds since 1981-01-01", dims[[3]]$units))
  locate <- function(x, axis) { # SST files run south to north, the others north to south
    k <- round((x - axis[1]) / median(diff(axis))) + 1
    stopifnot(all(k >= 1 & k <= length(axis)), all(abs(axis[k] - x) < 1e-3))
    k
  }
  i <- locate(w$lon, dims[[1]]$vals)
  j <- locate(w$lat, dims[[2]]$vals)
  z <- ncvar_get(nc, p$var, start = c(min(i), min(j), 1),
                 count = c(diff(range(i)) + 1, diff(range(j)) + 1, 1), collapse_degen = FALSE)
  v <- z[cbind(i - min(i) + 1, j - min(j) + 1, 1)]
  stopifnot(any(is.finite(v)), all(is.na(v) | (v >= p$range[1] & v <= p$range[2])))
  v
}
reef_mean <- function(v) {
  ok <- is.finite(v)
  s <- rowsum(cbind(v[ok] * w$m2[ok], w$m2[ok]), w$ID[ok])
  m <- match(ids, rownames(s))
  unname(s[m, 1] / s[m, 2])
}
reef_level <- function(v) { # the alert level covering the largest area of each reef, the higher one in a tie
  ok <- is.finite(v)
  area <- round(tapply(w$m2[ok], list(factor(w$ID[ok], ids), factor(v[ok], 0:7)), sum, default = 0))
  ifelse(rowSums(area) > 0, 8 - max.col(area[, 8:1], "first"), NA)
}
fetch <- function(key, day) { # NULL when NOAA has not published the day yet
  p <- products[[key]]
  url <- paste0(base, "/", if (is.null(p$dir)) key else p$dir, "/", format(day, gsub("%%", "%", p$url, fixed = TRUE)))
  file <- tempfile(fileext = ".nc")
  on.exit(unlink(file))
  code <- system2("curl", c("-sSL", "--retry", "3", "--max-time", "180", "-w", "%{http_code}", "-o", shQuote(file), url), stdout = TRUE)
  if (identical(code, "404") && day >= as.Date(Sys.time(), tz = "UTC") - 5) return(NULL)
  if (!identical(code, "200")) stop("Download failed: ", url, " ", code)
  v <- read_grid(file, p, day)
  if (key == "baa") return(unname(reef_level(v)))
  if (key == "hs") v <- pmax(v, 0) # NOAA's grid goes below 0 where the water is cooler than the summer peak; that is no HotSpot
  round(reef_mean(v), 2)
}

today <- as.Date(Sys.time(), tz = "UTC")
year <- as.integer(format(today, "%Y")) - (format(today, "%m") < "09")
first_day <- function(y) as.Date(paste0(y, "-09-01"))
archive <- function(y) { # keep a finished season for the dashboard's season menu
  # {year}.bin.gz has SST, anomaly and DHW in turn, {year}-heat.bin.gz HotSpot and alert level, each reef by reef as 16-bit day-to-day changes in hundredths,
  # low bytes then high bytes; -32768 is no data
  pack <- function(key) {
    x <- round(100 * unname(as.matrix(read.csv(file.path(folder, paste0(key, ".csv")), check.names = FALSE)[-1])))
    x[is.na(x)] <- -32768
    d <- as.vector(t(x - cbind(0, x[, -ncol(x), drop = FALSE]))) %% 65536
    as.raw(c(d %% 256, d %/% 256))
  }
  path <- file.path(folder, "history")
  files <- setNames(list(c("sst", "ssta", "dhw"), c("hs", "baa")), paste0(y, c("", "-heat"), ".bin.gz"))
  for (name in names(files)) {
    file <- gzfile(file.path(path, name), "wb", compression = 9)
    writeBin(unlist(lapply(files[[name]], pack)), file)
    close(file)
  }
  index <- file.path(path, "index.json")
  entry <- sprintf('{"start": "%s", "days": %d}', first_day(y), as.integer(first_day(y + 1) - first_day(y)))
  old <- grep("start", sub(",$", "", readLines(index)), value = TRUE)
  rows <- c(old[!grepl(first_day(y), old, fixed = TRUE)], entry)
  writeLines(c("[", paste0(rows, c(rep(",", length(rows) - 1), "")), "]"), index)
}
held <- lapply(names(products), function(key) as.Date(names(read.csv(file.path(folder, paste0(key, ".csv")), check.names = FALSE, nrows = 1))[-1]))
held_year <- as.integer(format(held[[1]][1], "%Y"))
if (held_year < year) {
  # Finish the old season first, then archive it and start the new one
  done <- all(vapply(held, function(d) max(d) == first_day(held_year + 1) - 1, TRUE))
  if (done) archive(held_year) else year <- held_year
}
season <- seq(first_day(year), min(today, first_day(year + 1) - 1), by = "day")
load <- function(key) {
  f <- file.path(folder, paste0(key, ".csv"))
  if (!file.exists(f)) return(data.frame(ID = ids))
  x <- read.csv(f, check.names = FALSE, colClasses = c(ID = "character"))
  stopifnot(identical(x$ID, ids))
  if (names(x)[2] != as.character(season[1])) x <- data.frame(ID = ids) # new season
  stopifnot(identical(names(x)[-1], as.character(season[seq_len(ncol(x) - 1)])))
  x
}
have <- lapply(setNames(names(products), names(products)), load)
# One job per product and missing day, so a product added later is filled in from 1 September
todo <- do.call(rbind, lapply(names(have), function(key) {
  d <- season[seq_along(season) >= ncol(have[[key]])]
  if (length(d)) data.frame(key = key, day = d)
}))
this_season <- function(key) load(key)[-1]
gbr_mean <- function() { # reef-average SST and anomaly for every day, 1985 on, for the "Historical" tab
  f <- file.path(folder, "gbr_sst.csv")
  h <- read.csv(f)
  x <- this_season("sst")
  a <- this_season("ssta")
  add <- setdiff(intersect(names(x), names(a)), h$date)
  if (!length(add)) return(invisible())
  h <- rbind(h, data.frame(date = add, sst = round(colMeans(x[add], na.rm = TRUE), 3),
                           ssta = round(colMeans(a[add], na.rm = TRUE), 3)))
  write.csv(h[order(h$date), ], f, row.names = FALSE, quote = FALSE, na = "")
}
yearly <- function() { # each calendar year since 1985: mean SST, anomaly and HotSpot, highest DHW and alert level
  days <- lapply(setNames(names(products), names(products)), function(key) as.matrix(this_season(key)))
  dates <- as.Date(colnames(days$sst))
  if (!length(dates)) return(invisible())
  stopifnot(all(vapply(days, function(x) identical(colnames(x), colnames(days$sst)), TRUE)))
  # annual_days.csv counts the days already in each mean, so each new day is added once
  count_file <- file.path(folder, "annual_days.csv")
  n <- read.csv(count_file)
  tables <- lapply(setNames(names(days), names(days)), function(key) {
    h <- read.csv(file.path(folder, paste0("annual_", key, ".csv")), check.names = FALSE, colClasses = c(ID = "character"))
    stopifnot(identical(h$ID, ids))
    h
  })
  for (y in unique(format(dates, "%Y"))) {
    this <- format(dates, "%Y") == y
    old_n <- c(n$days[n$year == y], 0)[1]
    add <- this & dates >= as.Date(paste0(y, "-01-01")) + old_n
    if (any(add)) stopifnot(min(dates[add]) == as.Date(paste0(y, "-01-01")) + old_n) # no gap in the year
    for (key in names(days)) {
      old <- if (y %in% names(tables[[key]])) as.numeric(tables[[key]][[y]]) else NA_real_
      if (key %in% c("dhw", "baa")) {
        new <- do.call(pmax, c(asplit(days[[key]][, this, drop = FALSE], 2), na.rm = TRUE))
        tables[[key]][[y]] <- round(pmax(old, as.numeric(new), na.rm = TRUE), 2)
      } else if (any(add)) {
        total <- rowSums(days[[key]][, add, drop = FALSE]) + if (old_n) old * old_n else 0
        tables[[key]][[y]] <- round(total / (old_n + sum(add)), 4)
      }
    }
    n <- rbind(n[n$year != y, ], data.frame(year = as.integer(y), days = old_n + sum(add)))
  }
  for (key in names(days)) write.csv(tables[[key]], file.path(folder, paste0("annual_", key, ".csv")), row.names = FALSE, quote = FALSE, na = "")
  write.csv(n[order(n$year), ], count_file, row.names = FALSE, quote = FALSE)
}
enso <- function() { # NOAA's relative Nino-3.4 index: 3-month values since 1950, and the latest week
  cpc <- function(name) {
    x <- system2("curl", c("-sSfL", "--retry", "3", "--max-time", "60", paste0("https://www.cpc.ncep.noaa.gov/data/indices/", name)), stdout = TRUE)
    if (!is.null(attr(x, "status"))) stop("Download failed: ", name)
    x
  }
  r <- read.table(text = cpc("RONI.ascii.txt"), header = TRUE)
  seasons <- c("DJF", "JFM", "FMA", "MAM", "AMJ", "MJJ", "JJA", "JAS", "ASO", "SON", "OND", "NDJ")
  w <- tail(read.table(text = cpc("rel_wksst9120.txt"), skip = 4, col.names = c("week", "n12", "n3", "n34", "n4")), 1)
  day <- as.Date(paste(substr(w$week, 6, 9), match(substr(w$week, 3, 5), toupper(month.abb)), substr(w$week, 1, 2)), "%Y %m %d")
  stopifnot(nrow(r) >= 900, all(r$SEAS %in% seasons), all(abs(r$ANOM) < 6), !is.na(day), abs(w$n34) < 6)
  # A season is filed under its middle month, so DJF 2016 is January 2016
  write.csv(data.frame(month = sprintf("%d-%02d", r$YR, match(r$SEAS, seasons)), roni = r$ANOM),
            file.path(folder, "enso.csv"), row.names = FALSE, quote = FALSE)
  write.csv(data.frame(week = day, nino34 = w$n34), file.path(folder, "enso_week.csv"), row.names = FALSE, quote = FALSE)
}
summaries <- function() {
  gbr_mean()
  yearly()
  # The reef data should still go out when the climate index is unavailable
  tryCatch(enso(), error = function(e) cat("El Nino index not updated:", conditionMessage(e), "\n"))
}
if (is.null(todo)) { summaries(); cat("Nothing new\n"); quit() }
new <- parallel::mclapply(seq_len(nrow(todo)), function(k) fetch(todo$key[k], todo$day[k]),
                          mc.cores = min(4, nrow(todo)), mc.preschedule = FALSE)
bad <- vapply(new, inherits, TRUE, "try-error")
if (any(bad)) stop(new[[which(bad)[1]]])
gap <- vapply(new, is.null, TRUE)
last <- if (any(gap)) min(todo$day[gap]) - 1 else max(todo$day) # keep the products on the same days
keep <- which(todo$day <= last)
if (!length(keep)) { summaries(); cat("Nothing new\n"); quit() }
for (key in unique(todo$key[keep])) {
  x <- have[[key]]
  for (k in keep[todo$key[keep] == key]) x[[as.character(todo$day[k])]] <- new[[k]]
  tmp <- file.path(folder, paste0(".", key, ".tmp"))
  write.csv(x, tmp, row.names = FALSE, quote = FALSE, na = "")
  file.rename(tmp, file.path(folder, paste0(key, ".csv")))
}
summaries()
cat("Added", length(keep), "product-days, through", as.character(last), "\n")
