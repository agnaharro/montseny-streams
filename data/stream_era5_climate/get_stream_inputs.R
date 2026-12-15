# =============================================================================
# Montseny torrents: download the raw inputs for the stream-temperature pipeline
#
#   T_w ~ f * T_gw + (1 - f) * T_e        (monthly equilibrium + groundwater mix)
#
# This script rebuilds, from public sources and with no API key:
#   1. monthly_weather.csv   weather forcing per site and month (ERA5-Land / ERA5)
#   2. daily_weather.csv     the same at daily resolution, for validation against loggers
#   3. horizon_angles.csv    terrain horizon elevation every 10 degrees of azimuth
#   4. sites.csv             coordinates, logger periods, elevations, sky view factor,
#                            groundwater-temperature proxies
#
# Source: Open-Meteo historical API (https://open-meteo.com), which serves
#   - ERA5-Land (0.1 deg, ~9 km): air temp, dewpoint, RH, soil temperatures.
#     Open-Meteo corrects temperature to the elevation of each point using a
#     90 m DEM (Copernicus GLO-90), so values are for the point, not the grid cell.
#   - ERA5 (0.25 deg, ~28 km): shortwave radiation, wind, pressure, cloud, precip.
#   - Copernicus GLO-90 elevations (elevation API), used for horizons.
# The free API has a per-minute limit; the script pauses and retries automatically.
# =============================================================================

library(httr2)
library(jsonlite)
library(dplyr)
library(tidyr)
library(readr)
library(purrr)
library(lubridate)

out_dir <- "data"
dir.create(out_dir, showWarnings = FALSE)

# ---- Sites and logger periods ----------------------------------------------
sites <- tribble(
  ~site,               ~lat,      ~lon,     ~start,       ~end,
  "Arcos",             41.761768, 2.447992, "2017-12-06", "2022-12-08",
  "Fontallada",        41.757168, 2.450125, "2017-12-06", "2022-09-23",
  "Sot_de_l_Infern",   41.763836, 2.436881, "2017-12-13", "2022-12-08",
  "Bascona",           41.754199, 2.360856, "2017-12-19", "2022-12-19",
  "Cingles_del_Raco",  41.750925, 2.361283, "2017-12-15", "2022-10-27",
  "Sot_Major",         41.756206, 2.350402, "2017-12-13", "2022-12-10",
  "Viscaires",         41.754283, 2.368729, "2017-12-15", "2022-10-27"  # start date in source was "15/23/2017"; assumed 15/12/2017
)

# ---- Helper: GET with retry on the per-minute rate limit -------------------
get_json <- function(url, tries = 8) {
  for (k in seq_len(tries)) {
    resp <- request(url) |> req_error(is_error = \(r) FALSE) |> req_perform()
    j <- resp_body_json(resp, simplifyVector = TRUE)
    if (is.null(j$error)) return(j)
    message("  API says: ", j$reason, " -> waiting 65 s")
    Sys.sleep(65)
  }
  stop("Gave up on ", url)
}

base <- "https://archive-api.open-meteo.com/v1/archive?timezone=GMT&wind_speed_unit=ms"

fetch_site <- function(site, lat, lon, start, end) {
  message("Downloading ", site)
  q <- sprintf("&latitude=%f&longitude=%f&start_date=%s&end_date=%s", lat, lon, start, end)
  land <- get_json(paste0(base, q, "&models=era5_land&hourly=",
    "temperature_2m,dew_point_2m,relative_humidity_2m,",
    "soil_temperature_28_to_100cm,soil_temperature_100_to_255cm"))
  era5 <- get_json(paste0(base, q, "&models=era5&hourly=",
    "shortwave_radiation,wind_speed_10m,surface_pressure,cloud_cover,precipitation"))
  bind_cols(as_tibble(land$hourly), as_tibble(era5$hourly)[, -1]) |>
    mutate(site = site, time = ymd_hm(time, tz = "UTC"),
           met_elevation_m = land$elevation)
}

hourly <- pmap_dfr(sites |> select(site, lat, lon, start, end), fetch_site)

# Actual vapour pressure (hPa) from dewpoint, computed hourly before averaging
hourly <- hourly |>
  mutate(vapour_pressure_hPa = 6.1078 * exp(17.27 * dew_point_2m / (dew_point_2m + 237.3)))

# ---- Daily and monthly aggregation (UTC days) -------------------------------
daily <- hourly |>
  mutate(date = as_date(time)) |>
  group_by(site, date) |>
  summarise(
    tair_mean_C        = mean(temperature_2m, na.rm = TRUE),
    tair_max_C         = max(temperature_2m, na.rm = TRUE),
    tair_min_C         = min(temperature_2m, na.rm = TRUE),
    dewpoint_mean_C    = mean(dew_point_2m, na.rm = TRUE),
    rh_mean_pct        = mean(relative_humidity_2m, na.rm = TRUE),
    vapour_pressure_hPa= mean(vapour_pressure_hPa, na.rm = TRUE),
    wind10m_ms         = mean(wind_speed_10m, na.rm = TRUE),
    sw_down_Wm2        = mean(shortwave_radiation, na.rm = TRUE),
    pressure_hPa       = mean(surface_pressure, na.rm = TRUE),
    cloud_cover_pct    = mean(cloud_cover, na.rm = TRUE),
    precip_mm          = sum(precipitation, na.rm = TRUE),
    soil_T_28_100cm_C  = mean(soil_temperature_28_to_100cm, na.rm = TRUE),
    soil_T_100_255cm_C = mean(soil_temperature_100_to_255cm, na.rm = TRUE),
    .groups = "drop")

monthly <- daily |>
  mutate(year_month = format(date, "%Y-%m")) |>
  group_by(site, year_month) |>
  summarise(n_days = n(),
            across(c(tair_mean_C, dewpoint_mean_C, rh_mean_pct, vapour_pressure_hPa,
                     wind10m_ms, sw_down_Wm2, pressure_hPa, cloud_cover_pct,
                     soil_T_28_100cm_C, soil_T_100_255cm_C), mean),
            tair_max_mean_C = mean(tair_max_C),
            tair_min_mean_C = mean(tair_min_C),
            precip_mm = sum(precip_mm),
            .groups = "drop")

write_csv(daily,   file.path(out_dir, "daily_weather.csv"))
write_csv(monthly, file.path(out_dir, "monthly_weather.csv"))

# ---- Terrain horizon from the Copernicus 90 m DEM ---------------------------
# For each site: sample elevation along 36 azimuths at distances out to 3 km,
# horizon angle = max over distances of atan((z - z0) / d).
dists <- c(seq(50, 500, 50), seq(600, 1500, 100), seq(1750, 3000, 250))
azs   <- seq(0, 350, 10)

dest_point <- function(lat, lon, az, d) {
  R <- 6371000; p1 <- lat * pi / 180; l1 <- lon * pi / 180; b <- az * pi / 180
  p2 <- asin(sin(p1) * cos(d / R) + cos(p1) * sin(d / R) * cos(b))
  l2 <- l1 + atan2(sin(b) * sin(d / R) * cos(p1), cos(d / R) - sin(p1) * sin(p2))
  c(p2, l2) * 180 / pi
}

elev_api <- function(lat, lon) {      # max 100 points per call
  idx <- split(seq_along(lat), ceiling(seq_along(lat) / 100))
  unlist(map(idx, function(i) {
    u <- sprintf("https://api.open-meteo.com/v1/elevation?latitude=%s&longitude=%s",
                 paste(round(lat[i], 6), collapse = ","), paste(round(lon[i], 6), collapse = ","))
    get_json(u)$elevation
  }))
}

horizon <- pmap_dfr(sites |> select(site, lat, lon), function(site, lat, lon) {
  grid <- expand_grid(azimuth_deg = azs, dist_m = dists)
  pts  <- t(mapply(dest_point, lat, lon, grid$azimuth_deg, grid$dist_m))
  z0   <- elev_api(lat, lon)
  grid$z <- elev_api(pts[, 1], pts[, 2])
  grid |>
    group_by(azimuth_deg) |>
    summarise(horizon_deg = max(0, atan((z - z0) / dist_m) * 180 / pi), .groups = "drop") |>
    mutate(site = site, dem_elev_m = z0, .before = 1)
})
write_csv(horizon, file.path(out_dir, "horizon_angles.csv"))

# Sky view factor for a level surface with horizon angles h_i:
#   SVF = mean_i( cos^2(h_i) )
svf <- horizon |> group_by(site) |>
  summarise(dem_elev_m = first(dem_elev_m),
            sky_view_factor_topo = mean(cos(horizon_deg * pi / 180)^2))

# ---- Site table --------------------------------------------------------------
gw <- daily |> group_by(site) |>
  summarise(tair_period_mean_C             = mean(tair_mean_C),
            soil_T_100_255cm_period_mean_C = mean(soil_T_100_255cm_C))

sites_out <- sites |>
  rename(logger_start = start, logger_end = end) |>
  left_join(hourly |> distinct(site, met_elevation_m), by = "site") |>
  left_join(svf |> select(site, sky_view_factor_topo), by = "site") |>
  left_join(gw,  by = "site")
write_csv(sites_out, file.path(out_dir, "sites.csv"))

message("Done. Files in ", normalizePath(out_dir))
