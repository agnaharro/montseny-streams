# Montseny torrents: raw inputs for the stream-temperature pipeline

Pipeline these inputs feed (monthly, per site):

    T_e  = equilibrium water temperature from the surface heat budget
           (shortwave x shade, longwave from air T + humidity + cloud,
            evaporation and convection from vapour pressure, wind, pressure)
    T_gw = groundwater temperature
    T_w ~ f * T_gw + (1 - f) * T_e

No water temperatures are calculated here. These files are only the inputs.

## Files

| File | What it holds |
|---|---|
| `data/sites.csv` | One row per torrent: coordinates, logger period, elevations, terrain sky view factor, groundwater-temperature proxies |
| `data/monthly_weather.csv` | Weather forcing per torrent and calendar month, restricted to each logger period |
| `data/horizon_angles.csv` | Terrain horizon elevation angle every 10 degrees of azimuth, per torrent |
| `get_stream_inputs.R` | Rebuilds all of the above from the public API, and also writes `daily_weather.csv` for validation against the loggers |

## Sites and logger periods

| Torrent | Lat | Lon | Start | End |
|---|---|---|---|---|
| Arcos (Arços) | 41.761768 | 2.447992 | 2017-12-06 | 2022-12-08 |
| Fontallada | 41.757168 | 2.450125 | 2017-12-06 | 2022-09-23 |
| Sot_de_l_Infern | 41.763836 | 2.436881 | 2017-12-13 | 2022-12-08 |
| Bascona | 41.754199 | 2.360856 | 2017-12-19 | 2022-12-19 |
| Cingles_del_Raco | 41.750925 | 2.361283 | 2017-12-15 | 2022-10-27 |
| Sot_Major | 41.756206 | 2.350402 | 2017-12-13 | 2022-12-10 |
| Viscaires | 41.754283 | 2.368729 | 2017-12-15 | 2022-10-27 |

Viscaires' start date was given as "15/23/2017"; it is assumed to be 15/12/2017.

## Column dictionary: `monthly_weather.csv`

All values are averages over the days of that month that fall inside the logger
period (`n_days` says how many). Days are UTC days. First and last months are partial.

| Column | Unit | Source | Notes |
|---|---|---|---|
| `n_days` | days | | days of the month inside the logger period |
| `tair_mean_C` | °C | ERA5-Land | 2 m air temperature, mean of hourly values |
| `tair_max_mean_C` | °C | ERA5-Land | mean of daily maxima |
| `tair_min_mean_C` | °C | ERA5-Land | mean of daily minima |
| `dewpoint_mean_C` | °C | ERA5-Land | 2 m dewpoint |
| `rh_mean_pct` | % | ERA5-Land | 2 m relative humidity |
| `vapour_pressure_hPa` | hPa | from ERA5-Land dewpoint | actual vapour pressure, e = 6.1078·exp(17.27·Td/(Td+237.3)), computed hourly then averaged |
| `wind10m_ms` | m/s | ERA5 | 10 m wind speed over open terrain; wind at the water surface under canopy is much lower |
| `sw_down_Wm2` | W/m² | ERA5 | downward shortwave at the surface, 24 h mean, above canopy and without terrain shading |
| `pressure_hPa` | hPa | ERA5 | surface pressure, corrected to the site elevation |
| `cloud_cover_pct` | % | ERA5 | total cloud cover, needed for the longwave term |
| `precip_mm` | mm | ERA5 | total over the days counted |
| `soil_T_28_100cm_C` | °C | ERA5-Land | soil temperature 28–100 cm |
| `soil_T_100_255cm_C` | °C | ERA5-Land | soil temperature 100–255 cm, a proxy for shallow groundwater temperature |

## Data sources and resolution

- **ERA5-Land** (ECMWF, 0.1°, ~9 km) and **ERA5** (0.25°, ~28 km), both served by the
  Open-Meteo historical API (https://open-meteo.com, no key needed).
- Open-Meteo adjusts ERA5-Land temperatures (and ERA5 pressure) to the elevation of each
  point using the Copernicus GLO-90 DEM. That is why sites in the same grid cell differ.
  The elevation used is `met_elevation_m` in `sites.csv`.
- Every torrent uses ERA5-Land cell 41.8 N 2.4 E except Fontallada (41.8 N 2.5 E).
  For ERA5, the three eastern torrents (Arcos, Fontallada, Sot_de_l_Infern) share cell
  41.75 N 2.5 E and the four western ones share 41.75 N 2.25 E, so radiation, wind, cloud
  and precipitation are identical within each group. Differences between torrents in
  the same group come from elevation and, later, from shade and horizon.
- Bascona and Viscaires sit at almost the same 90 m DEM elevation (680 and 677 m), so most
  of their monthly values are identical. Use your own DEM elevations and a lapse rate
  (about −0.6 °C per 100 m) if the logger sites differ.
- Horizons come from the Copernicus GLO-90 DEM (90 m) along 36 azimuths out to 3 km.
  A 90 m DEM misses the near walls of narrow gullies, so these horizons are a lower bound
  on topographic shading. Runs of identical angles across neighbouring azimuths (e.g.
  29.2° repeated at Fontallada) come from a single adjacent 90 m cell and are artefacts.
  Recomputing horizons from the 50 cm–2 m DEM is better.
- **Horizons for Sot_Major and Viscaires are not included yet** (the elevation service hit
  its hourly limit). `get_stream_inputs.R` computes them for all seven sites, and their
  `sky_view_factor_topo` is NA in `sites.csv` until then.
- `met_elevation_m` is the GLO-90 elevation at each coordinate. If it differs from your
  own DEM or GPS elevation by more than a few tens of metres, the coordinate may sit
  on the valley side rather than in the channel.

## Inputs still missing (need your DEM or fieldwork)

1. **Riparian shade / canopy cover** at each logger. Field estimate (densiometer or
   hemispherical photo) is best; otherwise Copernicus HRL Tree Cover Density (10 m).
2. **Upstream contributing area and channel orientation**, from the high-resolution DEM
   with `stream_mapping.R` (flow accumulation and D8 direction at each logger).
3. **Groundwater fraction f**: calibrate against the loggers, or stratify by geology.
4. **Flow permanence**: which months each torrent is dry; the loggers will show this as
   air-like temperatures.
