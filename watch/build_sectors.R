# One-off: put every reef in a region for the page's 2026 event tab.
# Regions: the sectors of the AIMS Long-Term Monitoring Program, except that reefs in its Cape Upstart sector go to
# Townsville or Whitsunday, whichever has the nearest reef. Reefs that AIMS's list leaves out take the region of the
# nearest listed reef. Only reefs in or beside the Great Barrier Reef Marine Park are used, so Torres Strait has none.
# Usage: Rscript build_sectors.R <management areas, any format sf reads> <aims_sector.csv> <docs/data folder>
#   management areas: https://geohub-gbrmpa.hub.arcgis.com/datasets/a21bbf8fa08346fabf825a849dfaf3b3_59/explore
#   aims_sector.csv: reef ID and sector 1 to 11, from data/region in github.com/gbrrestoration/canonical-reefs
suppressPackageStartupMessages({library(sf); library(jsonlite)})
sf_use_s2(FALSE)
a <- commandArgs(TRUE)
metric <- 3577 # GDA94 Australian Albers
regions <- c("Cape Grenville", "Princess Charlotte Bay", "Cooktown\u2013Lizard", "Cairns", "Innisfail", "Townsville",
             "Cape Upstart", "Whitsunday", "Pompey", "Swain", "Capricorn Bunker")
upstart <- 7
park <- st_make_valid(st_transform(st_read(a[1], quiet = TRUE), metric))
stopifnot(nrow(park) == 4)
r <- fromJSON(file.path(a[3], "reefs.json"), simplifyVector = FALSE)
id <- vapply(r, `[[`, "", "id")
p <- st_transform(st_as_sf(data.frame(lon = vapply(r, `[[`, 0, "lon"), lat = vapply(r, `[[`, 0, "lat")),
                           coords = c("lon", "lat"), crs = 4326), metric)
# Reefs just outside the Marine Park, in Queensland's inshore waters, still count.
# Torres Strait and the west of Cape York do not.
km <- as.numeric(st_distance(p, park[st_nearest_feature(p, park), ], by_element = TRUE)) / 1000
inside <- which(!(km > 20 | (km > 0 & substr(id, 1, 2) %in% c("09", "10", "11"))))
p <- st_geometry(p)[inside]
id <- id[inside]
aims <- read.csv(a[2], colClasses = c("character", "integer"), col.names = c("id", "sector"))
k <- aims$sector[match(id, aims$id)]
k[k %in% upstart] <- NA
near <- function(to) to[st_nearest_feature(p, p[to])]
listed <- !is.na(k)
was_upstart <- id %in% aims$id[aims$sector == upstart]
# Cape Upstart reefs first, so that unlisted reefs beside them follow
k[was_upstart] <- k[near(which(k %in% (upstart + c(-1, 1))))][was_upstart]
known <- which(!is.na(k))
k[-known] <- k[near(known)][-known]
# Outline: the part of the park closer to a region's reefs than to any other region's
cells <- st_collection_extract(st_voronoi(st_union(p), st_as_sfc(st_bbox(st_buffer(park, 1e5)))), "POLYGON")
cells <- st_set_crs(cells, metric)
hit <- st_intersects(cells, p)
owner <- vapply(seq_along(hit), function(i) k[hit[[i]][1]], 0L)
whole <- st_union(st_buffer(st_geometry(park), 50))
rings <- function(x) lapply(st_cast(st_sfc(x, crs = 4326), "POLYGON"), function(q) as.integer(round(t(q[[1]][, 1:2]) * 1e4)))
rows <- lapply(setdiff(seq_along(regions), upstart), function(i) {
  g <- st_collection_extract(st_intersection(st_union(cells[which(owner == i)]), whole), "POLYGON")
  g <- st_cast(st_union(g), "POLYGON")
  g <- st_union(g[as.numeric(st_area(g)) > 5e7]) # drop slivers
  g <- st_transform(st_simplify(g, dTolerance = 1500, preserveTopology = TRUE), 4326)
  list(name = unbox(regions[i]), reefs = id[k == i], edge = rings(g[[1]]))
})
writeLines(c("[", paste0(vapply(rows, toJSON, ""), c(rep(",", length(rows) - 1), "")), "]"), file.path(a[3], "sectors.json"), useBytes = TRUE)
cat(length(rows), "regions,", length(id), "reefs,", sum(listed), "listed by AIMS,", sum(was_upstart), "from Cape Upstart\n")
print(setNames(as.integer(table(k)), regions[-upstart]))
