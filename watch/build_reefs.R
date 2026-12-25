# One-off: turn the gbr_reefs polygons (one feature per LABEL_ID) into the outlines the page
# draws and the reef x 5 km cell weights that update.R averages with.
# Usage: Rscript build_reefs.R <gbr_reefs.rds> <GBRMPA features .shp, for the coast>
#          <land-10m.json from world-atlas, for Papua New Guinea> <SST .nc> <HotSpot .nc> <out dir>
# The SST and HotSpot files are any one day of CoralTemp v3.1: SST minus HotSpot is the summer max (MMM).
suppressPackageStartupMessages({library(sf); library(ncdf4); library(jsonlite)})
sf_use_s2(FALSE)
a <- commandArgs(TRUE)
metric <- 3577 # GDA94 Australian Albers, equal area
out <- a[6]

ll <- readRDS(a[1])
ll <- st_sf(as.data.frame(st_drop_geometry(ll)), geometry = st_geometry(ll))
ll <- st_make_valid(ll)
ll <- ll[order(ll$LABEL_ID), ]
ids <- ll$LABEL_ID
stopifnot(!anyDuplicated(ids), !anyNA(ids))
reefs <- st_transform(ll, metric)

# Weights: area of each reef inside each 5 km cell
lon <- seq(140.525, 154.475, .05)
lat <- seq(-25.975, -8.025, .05)
grab <- function(file, var) {
  nc <- nc_open(file); on.exit(nc_close(nc))
  at <- function(axis, x) { k <- vapply(x, function(v) which.min(abs(axis - v)), 1L); stopifnot(all(abs(axis[k] - x) < 1e-3)); k }
  i <- at(ncvar_get(nc, "lon"), lon); j <- at(ncvar_get(nc, "lat"), lat)
  z <- ncvar_get(nc, var, start = c(min(i), min(j), 1), count = c(length(i), length(j), 1))
  z[i - min(i) + 1, j - min(j) + 1]
}
mmm <- grab(a[4], "analysed_sst") - grab(a[5], "hotspot")
bb <- do.call(rbind, lapply(st_geometry(ll), function(g) as.numeric(st_bbox(g))))
near <- function(axis, lo, hi) which(axis > lo - .025 & axis < hi + .025)
cells <- unique(do.call(rbind, lapply(seq_len(nrow(bb)), function(k)
  expand.grid(i = near(lon, bb[k, 1], bb[k, 3]), j = near(lat, bb[k, 2], bb[k, 4])))))
square <- function(cx, cy) st_polygon(list(cbind(cx + c(-1, 1, 1, -1, -1) * .025, cy + c(-1, -1, 1, 1, -1) * .025)))
grid <- st_sf(cells, geometry = st_sfc(Map(square, lon[cells$i], lat[cells$j]), crs = 4283))
hit <- suppressWarnings(st_intersection(reefs["LABEL_ID"], st_transform(grid, metric)))
w <- data.frame(ID = hit$LABEL_ID, lon = lon[hit$i], lat = lat[hit$j], m2 = round(as.numeric(st_area(hit))),
                mmm = round(mmm[cbind(hit$i, hit$j)], 2))
w <- w[w$m2 > 0, ]
w <- w[order(w$ID, w$lat, w$lon), ]
write.csv(w, file.path(out, "weights.csv"), row.names = FALSE, quote = FALSE)

# Page geometry, simplified to about 100 m
rings <- function(g, tol, min_m2) { # list of lon,lat vectors in 1e-4 degrees, outer rings only
  p <- st_cast(st_sfc(g, crs = metric), "MULTIPOLYGON")
  p <- st_cast(p, "POLYGON")
  area <- as.numeric(st_area(p))
  p <- p[area >= min(min_m2, max(area))]
  s <- st_simplify(p, dTolerance = tol, preserveTopology = TRUE)
  lapply(st_geometry(st_transform(s, 4326)), function(q) as.integer(round(t(q[[1]][, 1:2]) * 1e4)))
}
shape <- st_geometry(reefs)
name <- ll$GBR_NAME
ctr <- st_coordinates(st_transform(suppressWarnings(st_point_on_surface(shape)), 4326))
km2 <- round(as.numeric(st_area(shape)) / 1e6, 2)
clim <- vapply(split(w, factor(w$ID, ids)), function(d) {
  ok <- !is.na(d$mmm); if (!any(ok)) NA_real_ else sum(d$mmm[ok] * d$m2[ok]) / sum(d$m2[ok])
}, 0)
rec <- vapply(seq_along(ids), function(k) toJSON(list(
  id = ids[k], name = name[k], lat = round(ctr[k, 2], 3), lon = round(ctr[k, 1], 3), km2 = km2[k],
  mmm = if (is.na(clim[k])) NULL else round(clim[k], 2), g = rings(shape[[k]], 100, 2e4)), auto_unbox = TRUE), "")
writeLines(c("[", paste0(rec, c(rep(",", length(rec) - 1), "")), "]"), file.path(out, "reefs.json"))

# Land: Queensland and its islands from GBRMPA, Papua New Guinea from Natural Earth
x <- st_read(a[2], quiet = TRUE)
x <- st_transform(x[x$FEAT_NAME %in% c("Mainland", "Island", "Cay"), ], metric)
box <- function(...) st_as_sfc(st_bbox(c(...), crs = st_crs(4326)))
coast <- suppressWarnings(st_intersection(st_make_valid(st_geometry(x)[x$FEAT_NAME == "Mainland"]),
                                          st_transform(box(xmin = 138, ymin = -27, xmax = 155, ymax = -9.5), metric)))
png <- st_read(a[3], layer = "land", quiet = TRUE)
st_crs(png) <- 4326
png <- suppressWarnings(st_intersection(st_make_valid(st_geometry(png)), 
  st_union(box(xmin = 138, ymin = -9.35, xmax = 144, ymax = -7), box(xmin = 144, ymin = -12, xmax = 156, ymax = -7))))
png <- st_transform(st_union(st_collection_extract(png, "POLYGON")), metric)
land <- c(rings(st_union(coast)[[1]], 400, 1e6), rings(png[[1]], 400, 1e6),
          unlist(lapply(st_geometry(x)[x$FEAT_NAME != "Mainland"], function(g) rings(g, 100, 1e5)), recursive = FALSE))
writeLines(c("[", paste0(vapply(land, toJSON, ""), c(rep(",", length(land) - 1), "")), "]"), file.path(out, "land.json"))
cat(length(ids), "reefs,", nrow(w), "reef-cell weights,", sum(is.na(clim)), "reefs with no ocean cell\n")
