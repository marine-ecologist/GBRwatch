# One-off: put every reef in a sector for the page's Present tab.
# Sectors: GBRMPA Compliance Reporting Sectors of the Great Barrier Reef Marine Park, as GeoJSON from
# https://services-ap1.arcgis.com/8gXWSCxaJlFIfiTr/ArcGIS/rest/services/Compliance_Reporting_Sectors_of_the_Great_Barrier_Reef_Marine_Park/FeatureServer/0
# Usage: Rscript build_sectors.R <sectors .geojson> <docs/data folder>
suppressPackageStartupMessages({library(sf); library(jsonlite)})
sf_use_s2(FALSE)
a <- commandArgs(TRUE)
metric <- 3577 # GDA94 Australian Albers
s <- st_make_valid(st_transform(st_read(a[1], quiet = TRUE), metric))
s$SECTOR_NAM <- trimws(s$SECTOR_NAM)
s <- aggregate(s["SECTOR_NO"], list(name = s$SECTOR_NAM), min) # one sector is stored in two parts
r <- fromJSON(file.path(a[2], "reefs.json"), simplifyVector = FALSE)
id <- vapply(r, `[[`, "", "id")
lat <- vapply(r, `[[`, 0, "lat")
p <- st_transform(st_as_sf(data.frame(lon = vapply(r, `[[`, 0, "lon"), lat), coords = c("lon", "lat"), crs = 4326), metric)
# Reefs just outside the Marine Park, in Queensland's inshore waters, take the nearest sector.
# Torres Strait and the west of Cape York have none.
near <- st_nearest_feature(p, s)
km <- as.numeric(st_distance(p, s[near, ], by_element = TRUE)) / 1000
near[km > 15 | (km > 0 & substr(id, 1, 2) %in% c("09", "10", "11"))] <- NA
g <- st_transform(st_simplify(st_geometry(s), dTolerance = 700, preserveTopology = TRUE), 4326)
rings <- function(x) lapply(st_cast(st_sfc(x, crs = 4326), "POLYGON"), function(q) as.integer(round(t(q[[1]][, 1:2]) * 1e4)))
rows <- lapply(seq_len(nrow(s)), function(k) list(name = unbox(s$name[k]), reefs = id[which(near == k)], edge = rings(g[[k]])))
north <- vapply(seq_len(nrow(s)), function(k) if (any(near == k, na.rm = TRUE)) mean(lat[which(near == k)]) else -99, 0)
rows <- rows[order(-north)] # north to south, sectors without reefs last
writeLines(c("[", paste0(vapply(rows, toJSON, ""), c(rep(",", length(rows) - 1), "")), "]"), file.path(a[2], "sectors.json"))
cat(length(rows), "sectors,", sum(north > -99), "with reefs,", sum(!is.na(near)), "reefs in a sector,", sum(is.na(near)), "in none\n")
print(id[is.na(near) & !substr(id, 1, 2) %in% c("09", "10", "11")])
