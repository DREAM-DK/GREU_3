# Build the intermediate product split by type: energy by purpose, and materials.
# DST's energy accounts give each industry's purchases of each fuel by purpose. Energy
# without purpose data goes to energy_other. With the link to the energy technology model,
# purposes also get a zero cell for each fuel product their energy technologies can use.
# Write product cells, the implied type totals, and the energy in PJ of the fuel product cells.
include(joinpath(@__DIR__, "..", "Settings.jl"))
include("InputOutputSettings.jl")
include("ProductionSettings.jl")
include("EnergyTechnologySettings.jl")
include(joinpath(@__DIR__, "..", "Functions", "DataUtils.jl"))

module IntermediatesData

using CSV
using DataFrames
import XLSX
import ..DataUtils: long_format, read_cells, sum_by
import ..InputOutputSettings: cell_tolerance, industry_of_code, input_output_data_dir, product, source_industry
import ..ProductionSettings: energy_type, intermediate_type, production_product_data_dir, product_to_intermediate_type
import ..EnergyTechnologySettings: energy_technology_data_dir, linked_product
import ..Settings: calibration_year, model_modules

const purchaser_use_file = joinpath(input_output_data_dir, "input_output_purchaser_use.csv")
const energy_prices_data_dir = joinpath(@__DIR__, "..", "..", "Data", "energy_prices")
const energy_technology_file = joinpath(energy_technology_data_dir, "energy_technology_technologies.csv")

"""DST's energy accounts (2020): each industry's use of each DST product by purpose, as value at
basic prices and energy in PJ."""
function dst_energy_use()
  dst = DataFrame(XLSX.readtable(joinpath(energy_prices_data_dir, "energy_and_emissions.xlsx"), "ems_energy"))
  dst = dst[(dst.bal .== "use") .& (dst.flow .== "cons_inter"), :]
  dst.industry = [industry_of_code(code) for code in dst.indu]
  dst.value = Float64.(coalesce.(dst.basic, 0.0))
  dst.pj = Float64.(coalesce.(dst.pj, 0.0))
  dst = dst[.!isnothing.(dst.industry) .& (dst.value .> 0), :]
  dst.m = [Symbol(lowercase(string(purpose))) for purpose in dst.purp]
  @assert Set(dst.m) ⊆ Set(energy_type) "Purposes outside energy_type: $(setdiff(Set(dst.m), energy_type))"
  return combine(groupby(dst, [:industry, :product, :m]), :value => sum => :value, :pj => sum => :pj)
end

"""The DST product of each fuel product, from the energy key."""
function fuel_key()
  key = unique(CSV.read(joinpath(energy_prices_data_dir, "energy_key.csv"), DataFrame)[:, [:product, :energy, :dst_product]])
  return DataFrame(
    fuel = [Symbol(p in ("B05", "B06") ? "B" : p, "_", e) for (p, e) in zip(key.product, key.energy)],
    product = key.dst_product,
  )
end

"""Purpose shares of each industry's purchases of each fuel product, by value at basic prices."""
function purpose_shares(use = dst_energy_use())
  shares = use[:, [:industry, :product, :m, :value]]
  transform!(groupby(shares, [:industry, :product]), :value => (v -> v ./ sum(v)) => :share)
  rows = innerjoin(fuel_key(), shares, on = :product)
  return Dict(
    (g.fuel[1], g.industry[1]) => collect(zip(g.m, g.share))
    for g in groupby(rows, [:fuel, :industry])
  )
end

"""Energy in PJ of each fuel product cell. The PJ of a DST product are split over its fuel products
by their purchases for the purpose."""
function energy_pj(split, use = dst_energy_use())
  key = rename(fuel_key(), :fuel => :product, :product => :dst_product)
  cells = innerjoin(split[split.value .> 0, [:product, :m, :industry, :value]], key, on = :product)
  transform!(groupby(cells, [:dst_product, :m, :industry]), :value => (v -> v ./ sum(v)) => :share)
  pj = rename(use[:, [:industry, :product, :m, :pj]], :product => :dst_product)
  cells = innerjoin(cells, pj, on = [:dst_product, :m, :industry])
  cells.value = cells.pj .* cells.share
  return cells[cells.value .> 0, [:product, :m, :industry, :value]]
end

"""The type cells of one product purchase: by purpose for energy with purpose data, else one type."""
function typed_cells(row, shares)
  product_to_intermediate_type[row.product] == :materials && return [(row.product, :materials, row.industry, row.value)]
  haskey(shares, (row.product, row.industry)) || return [(row.product, :energy_other, row.industry, row.value)]
  return [(row.product, m, row.industry, row.value * share) for (m, share) in shares[(row.product, row.industry)]]
end

"""Split each industry's product purchases into intermediate types."""
function synthetic_intermediate_product_split(
  purchaser_use = read_cells(purchaser_use_file, "qPurchaserUse_p_u_o"),
)
  split = sum_by(DataFrame([
    (product = p, industry = u, value = value)
    for ((p,u,_,year), value) in purchaser_use
    if u in source_industry && year == calibration_year
  ]), [:product, :industry])
  split = split[abs.(split.value) .> cell_tolerance, :]
  @assert all(>(cell_tolerance), split.value) "Intermediate product use must be positive"
  @assert Set(split.product) ⊆ Set(product) "Intermediate data contain an unknown product"
  shares = purpose_shares()
  split = DataFrame([
    (product = p, m = m, industry = i, value = v)
    for row in eachrow(split) for (p, m, i, v) in typed_cells(row, shares) if v > 0
  ])
  return sort!(energy_technology_cells(split), [:industry, :m, :product])
end

"""Add a zero cell for each energy the energy technologies can use for a purpose, where the industry
buys none of its CGE products for that purpose, so the technologies can start using it. The cell is
for the first CGE product of the energy. Only with the link to the energy technology model.
Refresh the energy technology data first."""
function energy_technology_cells(split)
  :EnergyTechnologyLink in model_modules || return split
  inputs = read_cells(energy_technology_file, "uTE_l_es_e_d")
  uses = Set(
    (e, es, industry_of_code(string(d)[2:end]))
    for (_, es, e, d, _) in keys(inputs) if haskey(linked_product, e)
  )
  existing = Set(zip(split.product, split.m, split.industry))
  cells = Set(
    (first(linked_product[e]), m, i)
    for (e, m, i) in uses if !any((p, m, i) in existing for p in linked_product[e])
  )
  bought = Set(zip(split.product, split.industry))
  @assert all((p, i) in bought for (p, _, i) in cells) "The energy technologies use products that their industry does not buy: $(filter(c -> !((c[1], c[3]) in bought), cells))"
  new_cells = [(product = p, m = m, industry = i, value = 0.0) for (p, m, i) in cells]
  isempty(new_cells) && return split
  return vcat(split, DataFrame(new_cells))
end

function refresh_intermediates_data!(dir = production_product_data_dir)
  mkpath(dir)
  split = synthetic_intermediate_product_split()
  split.year .= calibration_year
  qM_m_i = sum_by(split, [:m, :industry, :year])
  qEpj = energy_pj(split)
  qEpj.year .= calibration_year
  @assert Set(qM_m_i.m) ⊆ Set(intermediate_type) "Intermediate data contain an unknown type"
  @assert all(>(cell_tolerance), qM_m_i.value) "Each intermediate type needs positive use"
  CSV.write(
    joinpath(dir, "production_intermediate_product_split.csv"),
    vcat(
      long_format(:qM_p_m_i, split, [:product, :m, :industry, :year]),
      long_format(:qM_m_i, qM_m_i, [:m, :industry, :year]),
      long_format(:qEpj_p_m_i, qEpj, [:product, :m, :industry, :year]),
    ),
  )
  return nothing
end

end # module

if abspath(PROGRAM_FILE) == abspath(@__FILE__)
  IntermediatesData.refresh_intermediates_data!()
end