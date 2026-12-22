# Decompose territorial greenhouse gas emissions (UNFCCC with LULUCF) by source and by sector.
# Read one saved solution and write raw kilotonnes CO2e to a CSV and an HTML file in Output/.
# Do not solve or change model values.
# Sources: CO2 from energy for transport and other use, and CO2 not from energy with other gases.
# Sectors: agriculture with LULUCF, other industries, households, and other inventory corrections.
# The model has no purpose split, so transport is set by fuel and industry.
using CSV
using DataFrames
using DREAMMakieTheme: report_section, report_table, write_html_report
using SquareModels: load

import GREU: model
import GREU.Emissions: qEmmE_g_e_d, qEmmxE_g_d, qEmmLULUCF_g, qEmmBorderTrade_g, qEmmOtherDifferences_g,
  qEmmTotCO2e_b, uEmmBunkering_g_d, uEmmInternationalAviation_g_d,
  fuel, fuel_g_e_d, not_fuel_g_d, bunkering_g_d, aviation_g_d, lulucf_g, border_trade_g, other_differences_g
import GREU.EnergyBalanceSettings: households
import GREU.GrowthInflationAdjustment: fq
import GREU.Settings: calibration_year
import GREU.Time: T, tBase

# ==============================================================================
# Files
# ==============================================================================
report_dir = joinpath(@__DIR__, "..", "..", "Output")
parquet_file = "baseline.parquet"
csv_file = "emissions_decomposition.csv"
html_file = "emissions_decomposition.html"
years = calibration_year:T
overview_years = [calibration_year; 2025:5:T]
table_years = [2019, 2030, 2050]

# ==============================================================================
# Classification
# ==============================================================================
# Motor gasoline, jet kerosene and transport diesel. All fuel in transport industries counts as transport.
const transport_fuel = [:P14, :P15, :P17]
const transport_industry = [:iH49, :iH50, :iH51]
const agriculture = [:iA01]
@assert transport_fuel ⊆ fuel "each transport fuel must be a fuel with CO2"

const not_energy = "CO2 not from energy and other gases"
const sources = ["CO2 energy, transport", "CO2 energy, other", not_energy]
const sectors = ["Agriculture and LULUCF", "Other industries", "Households", "Other corrections"]

sector(d) = d == households ? "Households" : d in agriculture ? "Agriculture and LULUCF" : "Other industries"
energy_source(e, d) = e in transport_fuel || d in transport_industry ? "CO2 energy, transport" : "CO2 energy, other"

# ==============================================================================
# Decomposition
# ==============================================================================
# Model values are growth adjusted. Report raw kilotonnes.
raw(db, ref, t) = db[ref] * fq^(t-tBase)

# Each account keeps the share of its emissions that is not fuel bought abroad.
abroad_share(db, u, cells, g, d, t) = (g,d) in cells ? db[u[g,d,t]] : 0.0
territorial_share(db, g, d, t) = 1 - abroad_share(db, uEmmBunkering_g_d, bunkering_g_d, g, d, t) -
  abroad_share(db, uEmmInternationalAviation_g_d, aviation_g_d, g, d, t)

"""One row per year, sector, source and model cell. The rows sum to the UNFCCC total with LULUCF."""
function decompose(db, t)
  rows = vcat(
    # Biogenic CO2 is outside the greenhouse gas total.
    [(year=t, sector=sector(d), source=energy_source(e, d), value=raw(db, qEmmE_g_e_d[g,e,d,t], t) * territorial_share(db, g, d, t))
      for (g, e, d) in fuel_g_e_d if g == :CO2],
    [(year=t, sector=sector(d), source=not_energy, value=raw(db, qEmmxE_g_d[g,d,t], t) * territorial_share(db, g, d, t))
      for (g, d) in not_fuel_g_d],
    [(year=t, sector="Agriculture and LULUCF", source=not_energy, value=raw(db, qEmmLULUCF_g[g,t], t))
      for g in lulucf_g],
    # Border trade is fuel that non-residents buy in the country. The model stores it with a minus.
    [(year=t, sector="Other corrections", source=g == :CO2 ? "CO2 energy, transport" : not_energy, value=-raw(db, qEmmBorderTrade_g[g,t], t))
      for g in border_trade_g],
    # Other differences have no source in the data.
    [(year=t, sector="Other corrections", source=not_energy, value=-raw(db, qEmmOtherDifferences_g[g,t], t))
      for g in other_differences_g],
  )
  total = raw(db, qEmmTotCO2e_b[:UNFCCC_LULUCF,t], t)
  @assert isapprox(sum(row.value for row in rows), total; rtol=1e-6) "The decomposition must sum to the UNFCCC total with LULUCF in $t"
  return rows
end

# ==============================================================================
# Tables
# ==============================================================================
"""Sectors by sources in year t. The last row and column hold the totals."""
function sector_source_table(df, t)
  cells = [sum(df.value[(df.year .== t) .& (df.sector .== s) .& (df.source .== src)]; init=0.0) for s in sectors, src in sources]
  with_total_column = [cells sum(cells; dims=2)]
  return [with_total_column; sum(with_total_column; dims=1)]
end

"""Emissions by sector or by source over the years. The last row holds the total."""
function over_time_table(df, column, labels, ts)
  cells = [sum(df.value[(df.year .== t) .& (df[!, column] .== label)]; init=0.0) for label in labels, t in ts]
  return [cells; sum(cells; dims=1)]
end

function format_kt(value::Real)
  rounded = round(Int, value)
  sign = rounded < 0 ? "-" : ""
  return sign * reverse(join(Iterators.partition(reverse(string(abs(rounded))), 3), "."))
end

kt_table(cells, row_labels, column_labels, stubhead_label) =
  report_table(cells; row_labels, column_labels, stubhead_label, format=format_kt)

# ==============================================================================
# Report
# ==============================================================================
parquet_path = joinpath(report_dir, parquet_file)
@assert isfile(parquet_path) "Missing $parquet_path."
solution = load(parquet_path, model)

decomposition = combine(groupby(DataFrame(reduce(vcat, decompose.(Ref(solution), years))), [:year, :sector, :source]),
  :value => sum => :value)

csv_path = joinpath(report_dir, csv_file)
CSV.write(csv_path, decomposition)
println("Wrote $csv_path")

html_path = joinpath(report_dir, html_file)
write_html_report(html_path, [
  report_section("Over time", [
      "By sector" => kt_table(over_time_table(decomposition, :sector, sectors, overview_years),
        [sectors; "Total"], string.(overview_years), "Sector"),
      "By source" => kt_table(over_time_table(decomposition, :source, sources, overview_years),
        [sources; "Total"], string.(overview_years), "Source"),
    ]; wide=true, description="Kilotonnes CO2e, rounded. The total is the UNFCCC inventory with LULUCF.");
  [report_section("Sector and source in $t", [
      "Kilotonnes CO2e" => kt_table(sector_source_table(decomposition, t), [sectors; "Total"], [sources; "Total"], "Sector"),
    ]; wide=true, description="Transport is CO2 from motor gasoline, jet kerosene and transport diesel, " *
      "and all CO2 from fuel in land, water and air transport. Each account leaves out fuel bought abroad.")
    for t in table_years]
]; title="Territorial greenhouse gas emissions", subtitle="$(parquet_file), $(first(years))–$(last(years))")
println("Wrote $html_path")
