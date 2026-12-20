# Fetch and transform national supply-use tables.
# Write model input files and the fixed-investment data contract.
# Keep input-output equations in InputOutput.jl.
include(joinpath(@__DIR__, "..", "Settings.jl"))
include("InputOutputSettings.jl")
include("EurostatClient.jl")
include(joinpath(@__DIR__, "..", "Functions", "DataUtils.jl"))

module InputOutputData

using CSV
using DataFrames
using DataFramesMeta
import ..EurostatClient
using ..Settings: calibration_year, country_code, first_data_year
import ..InputOutputSettings:
  margin_services,
  cell_tolerance,
  source_mapping,
  eurostat_supply_dataset,
  eurostat_use_dataset,
  eurostat_margin_dataset,
  eurostat_net_product_tax_dataset,
  eurostat_unit,
  final_use_rename,
  eurostat_input_output_data_dir,
  energy_split_data_dir,
  energy_split_parent,
  energy_split_products,
  source_industry,
  final_uses
import ..DataUtils: long_format, read_cells, sum_by

const data_years = first_data_year:calibration_year
const year_params = ["time" => string(y) for y in data_years]

# Index of a purchaser-use cell, in the order the model reads it.
const cell_index = [:product, :use, :origin, :year]
const cell_columns = [cell_index; :value]
const supply_industry_map = source_mapping("supply_industry", :industry)
const supply_product_map = source_mapping("supply_product", :product)
const use_industry_map = source_mapping("use_industry", :industry)
const use_product_map = source_mapping("use_product", :product)
const margin_industry_map = source_mapping("margin_industry", :industry)
const margin_product_map = source_mapping("margin_product", :product)
const tax_industry_map = source_mapping("net_product_tax_industry", :industry)
const tax_product_map = source_mapping("net_product_tax_product", :product)
const use_map = merge(use_industry_map, final_use_rename)
const origin_map = Dict("DOM" => :domestic, "IMP" => :import)
sum_cells(parts...) = sum_by(vcat(parts...), cell_index)

# ============================================================================
# Supply and use tables
# ============================================================================

"""Domestic output by product and industry from the national supply table.

The detailed T15 cells do not add to the balanced T1610 product totals. Keep
their industry shares and scale each product row to domestic use.
"""
function fetch_supply_table(domestic_use)
  df = EurostatClient.fetch_table(
    eurostat_supply_dataset,
    "unit" => eurostat_unit,
    "stk_flow" => "TOTAL",
    "geo" => country_code,
    year_params...,
  )
  supply = @chain df begin
    @rsubset(haskey(supply_product_map, string(:prd_amo)) && haskey(supply_industry_map, string(:ind_impv)))
    @rtransform begin
      :product = supply_product_map[string(:prd_amo)]
      :industry = supply_industry_map[string(:ind_impv)]
      :year = parse(Int, :time)
    end
    @by([:product, :industry, :year], :value = sum(skipmissing(:value); init = 0.0))
  end

  reported = rename(
    sum_by(domestic_use[domestic_use.origin .== :domestic, :], [:product, :year]),
    :value => :reported,
  )
  cell_totals = rename(sum_by(supply, [:product, :year]), :value => :cell_total)
  scales = innerjoin(reported, cell_totals, on = [:product, :year])
  @assert nrow(scales) == nrow(reported) == nrow(cell_totals) "Each supply row needs T15 cells and T1610 use"
  @assert all(
    (abs.(scales.cell_total) .> cell_tolerance) .|
    (abs.(scales.reported) .<= cell_tolerance)
  ) "Each non-zero T1610 supply total needs non-zero T15 product-industry cells"
  scales.scale = [
    abs(cell_total) > cell_tolerance ? reported / cell_total : 0.0
    for (reported, cell_total) in zip(scales.reported, scales.cell_total)
  ]
  supply = leftjoin(supply, scales[:, [:product, :year, :scale]], on = [:product, :year])
  supply.value .*= supply.scale
  return supply[:, [:product, :industry, :year, :value]]
end

"""Raw national use table at basic prices."""
function fetch_use_table()
  df = EurostatClient.fetch_table(
    eurostat_use_dataset,
    "unit" => eurostat_unit,
    "geo" => country_code,
    year_params...,
  )
  df = @rtransform(df, :year = parse(Int, :time))
  @assert Set(df.year) == Set(data_years) "T1610 must report each input-output data year"
  return df
end

"""Fetch and map one national product-by-use table."""
function fetch_product_use_table(dataset, industry_map, product_map)
  df = EurostatClient.fetch_table(
    dataset,
    "unit" => eurostat_unit,
    "stk_flow" => "TOTAL",
    "geo" => country_code,
    year_params...,
  )
  return @chain df begin
    @rsubset(haskey(product_map, string(:cpa2_1)) && (haskey(industry_map, string(:ind_use)) || haskey(final_use_rename, string(:ind_use))))
    @rtransform begin
      :product = product_map[string(:cpa2_1)]
      :use = haskey(industry_map, string(:ind_use)) ? industry_map[string(:ind_use)] : final_use_rename[string(:ind_use)]
      :year = parse(Int, :time)
    end
    @by([:product, :use, :year], :value = sum(skipmissing(:value); init = 0.0))
  end
end

"""National trade and transport margins by product and use."""
fetch_margin_table() = fetch_product_use_table(eurostat_margin_dataset, margin_industry_map, margin_product_map)

"""Net product taxes by product and use.

T1630 includes D21 product taxes, such as VAT and tariffs, less D31 product
subsidies. A tax module can split this net total into gross flows and tax types.
"""
function fetch_net_product_tax_table()
  taxes = fetch_product_use_table(eurostat_net_product_tax_dataset, tax_industry_map, tax_product_map)
  @assert Set(taxes.year) == Set(data_years) "T1630 must report each input-output data year"
  return taxes
end

# ============================================================================
# Reported use
# ============================================================================

"""Basic-price use by product, use, and domestic or import origin."""
function reported_use(df)
  return @chain df begin
    @rsubset begin
      haskey(use_product_map, string(:prd_ava)) &&
      (haskey(use_industry_map, string(:ind_use)) || haskey(final_use_rename, string(:ind_use))) &&
      haskey(origin_map, :stk_flow)
    end
    @rtransform begin
      :product = use_product_map[string(:prd_ava)]
      :use = haskey(use_industry_map, string(:ind_use)) ? use_industry_map[string(:ind_use)] : final_use_rename[string(:ind_use)]
      :origin = origin_map[:stk_flow]
    end
    @by([:product, :use, :origin, :year], :value = sum(skipmissing(:value); init = 0.0))
  end
end

"""One national-use accounting row by model use."""
function accounting_table(df, row)
  return @chain df begin
    @rsubset(:stk_flow == "TOTAL" && :prd_ava == row && haskey(use_map, string(:ind_use)))
    @rtransform(:use = use_map[string(:ind_use)])
    @by([:use, :year], :value = sum(skipmissing(:value); init = 0.0))
  end
end

"""One source row and column by year."""
function accounting_series(df, row, column; stock_flow = "TOTAL")
  series = df[
    (df.stk_flow .== stock_flow) .&
    (df.prd_ava .== row) .&
    (df.ind_use .== column),
    [:year, :value],
  ]
  @assert Set(series.year) == Set(data_years) "$row/$column/$stock_flow must report each input-output data year"
  return series
end

"""Direct purchases recorded against household consumption: residents' spending
abroad (`OP_RES`) or non-residents' spending in the country (`OP_NRES`)."""
function direct_purchase_adjustment(df, code)
  df = df[
    (df.stk_flow .== "TOTAL") .&
    (df.prd_ava .== code) .&
    (df.ind_use .== "P3_S14") .&
    (abs.(df.value) .> cell_tolerance),
    [:year, :value],
  ]
  insertcols!(df, :use => :C)
  return df[:, [:use, :year, :value]]
end

# ============================================================================
# Purchaser use
# ============================================================================

"""Non-residents' purchases in the country. The product cells already include
these purchases, so only store the positive total for the tourism account."""
function reported_tourist_spend(nonresidents)
  tourists = copy(nonresidents[:, [:year, :value]])
  tourists.value .*= -1
  @assert all(tourists.value .>= 0) "OP_NRES must be non-positive in the source table"
  return tourists
end

"""Add residents' purchases abroad as travel imports. Eurostat gives no product
split, so use the combined private-consumption product mix."""
function resident_purchase_imports(reported, residents)
  @assert all(residents.value .>= 0) "OP_RES must be non-negative in the source table"
  basis = reported[
    (reported.use .== :C) .& (reported.value .> cell_tolerance),
    :,
  ]
  basis = sum_by(basis, [:product, :year])
  totals = rename(sum_by(basis, [:year]), :value => :total)
  shares = innerjoin(basis, totals, on = :year)
  @assert all(shares.total .> cell_tolerance) "Travel imports need a consumption product mix"
  shares.value ./= shares.total
  rename!(shares, :value => :share)
  imports = innerjoin(residents, shares[:, [:product, :year, :share]], on = :year)
  imports.value .*= imports.share
  insertcols!(imports, :origin => :import)
  return imports[:, cell_columns]
end

"""Split T1620 into carried-product margins and margin-service totals."""
function margin_source_parts(table)
  is_service = in.(table.product, Ref(Set(margin_services)))
  @assert all(table.value[is_service] .<= cell_tolerance) "Margin-service rows must not be positive"
  carried = table[.!is_service .& (abs.(table.value) .> cell_tolerance), :]
  services = rename(table[is_service .& (table.value .< -cell_tolerance), :], :product => :service)
  services.value .*= -1
  carried_totals = rename(sum_by(carried, [:use, :year]), :value => :carried)
  service_totals = rename(sum_by(services, [:use, :year]), :value => :services)
  balances = innerjoin(carried_totals, service_totals, on = [:use, :year])
  @assert nrow(balances) == nrow(carried_totals) == nrow(service_totals) "Each margin use needs both sides of T1620"
  @assert all(isapprox.(balances.carried, balances.services; atol = 0.15, rtol = 0)) "T1620 margin sides must balance after source rounding"
  return carried, services
end

"""Take reported margin services out of purchaser use. T1620 supplies each
service total. T1610 supplies its domestic and import shares."""
function margin_reclassification(purchaser_use_before_margins, service_totals)
  basis = innerjoin(
    rename(
      purchaser_use_before_margins[
        in.(purchaser_use_before_margins.product, Ref(Set(margin_services))),
        :,
      ],
      :product => :service,
    ),
    unique(service_totals[:, [:service, :use, :year]]),
    on = [:service, :use, :year],
  )
  totals = rename(sum_by(basis, [:service, :use, :year]), :value => :total)
  @assert nrow(totals) == nrow(service_totals) "Each margin service needs an origin basis"
  shares = innerjoin(basis, totals, on = [:service, :use, :year])
  @assert all(abs.(shares.total) .> cell_tolerance) "Each margin service needs a non-zero origin basis"
  shares.share = shares.value ./ shares.total
  services = innerjoin(
    service_totals,
    shares[:, [:service, :use, :origin, :year, :share]],
    on = [:service, :use, :year],
  )
  services.value .*= services.share
  @assert all(services.value .>= -cell_tolerance) "Margin-service origin cells must be non-negative"
  select!(services, [:service, :use, :origin, :year, :value])

  adjustments = rename(copy(services), :service => :product)
  adjustments.value .*= -1
  return adjustments, services
end

"""Build the model's purchaser-use cells from T1610 and its valuation tables."""
function purchaser_use_data(
  reported,
  residents,
  service_totals,
)
  resident_imports = resident_purchase_imports(reported, residents)
  before_margins = sum_cells(reported, resident_imports)
  reclassification, services = margin_reclassification(before_margins, service_totals)
  return sum_cells(before_margins, reclassification), services
end


"""Reconcile reported T1620 margins with the purchaser-use support.

At detailed product resolution Eurostat can report a small non-zero margin for a
product/use cell whose T1610 purchaser-use total is zero (typically because of
source rounding). Such a cell cannot calibrate ``rMarginRate = margin/use``.
Move only those orphan margins within the same use/year to products with
non-zero purchaser use, proportional to absolute purchaser use. This preserves
the reported T1620 margin total for every use/year and leaves all supported
margin cells unchanged.
"""
function reconcile_carried_margins(carried_margins, purchaser_use)
  use_totals = sum_by(purchaser_use, [:product, :use, :year])
  q = Dict((row.product, row.use, row.year) => row.value for row in eachrow(use_totals))

  margins = copy(carried_margins)
  orphan = [
    abs(row.value) > cell_tolerance &&
    abs(get(q, (row.product, row.use, row.year), 0.0)) <= cell_tolerance
    for row in eachrow(margins)
  ]
  any(orphan) || return margins

  orphan_rows = margins[orphan, :]
  @warn "Redistributing T1620 margins from zero purchaser-use cells" cells=nrow(orphan_rows) total=sum(orphan_rows.value)
  for row in eachrow(orphan_rows)
    @warn "Orphan margin cell" product=row.product use=row.use year=row.year margin=row.value purchaser_use=get(q, (row.product, row.use, row.year), 0.0)
  end

  # Remove the unsupported source cells first.
  margins = margins[.!orphan, :]

  orphan_totals = sum_by(orphan_rows, [:use, :year])
  for total_row in eachrow(orphan_totals)
    u, y, amount = total_row.use, total_row.year, total_row.value
    abs(amount) <= cell_tolerance && continue

    # Use only non-margin-service products with a genuine purchaser-use basis.
    candidates = use_totals[
      (use_totals.use .== u) .&
      (use_totals.year .== y) .&
      .!in.(use_totals.product, Ref(Set(margin_services))) .&
      (use_totals.value .> cell_tolerance),
      :
    ]
    @assert nrow(candidates) > 0 "Cannot redistribute orphan margins for use=$u, year=$y: no non-zero purchaser-use basis"

    weights = abs.(candidates.value)
    weight_total = sum(weights)
    @assert weight_total > cell_tolerance "Cannot redistribute orphan margins for use=$u, year=$y: zero redistribution basis"

    additions = DataFrame(
      product = candidates.product,
      use = fill(u, nrow(candidates)),
      year = fill(y, nrow(candidates)),
      value = amount .* weights ./ weight_total,
    )
    margins = sum_by(vcat(margins, additions), [:product, :use, :year])
  end

  # The reconciliation must preserve every T1620 use/year total exactly (up to floating point noise).
  before = rename(sum_by(carried_margins, [:use, :year]), :value => :before)
  after = rename(sum_by(margins, [:use, :year]), :value => :after)
  check = outerjoin(before, after, on = [:use, :year])
  @assert all(isapprox.(coalesce.(check.before, 0.0), coalesce.(check.after, 0.0); atol=1e-8, rtol=1e-10)) "Margin reconciliation must preserve each use/year total"

  return margins
end

"""Give fixed-investment quantity and purchaser value by product."""
function fixed_investment_data(purchaser_use, carried_margins, net_product_taxes)
  quantity = rename(
    sum_by(purchaser_use[purchaser_use.use .== :K, :], [:product, :year]),
    :value => :quantity,
  )
  margins = Dict(
    (row.product, row.year) => row.value
    for row in eachrow(carried_margins) if row.use == :K
  )
  taxes = Dict(
    (row.product, row.year) => row.value
    for row in eachrow(net_product_taxes) if row.use == :K
  )
  quantity_keys = Set((row.product, row.year) for row in eachrow(quantity))
  @assert keys(margins) ⊆ quantity_keys "Each investment margin needs product quantity"
  @assert keys(taxes) ⊆ quantity_keys "Each investment tax needs product quantity"
  quantity.purchaser_value = [
    row.quantity +
      get(margins, (row.product, row.year), 0.0) +
      get(taxes, (row.product, row.year), 0.0)
    for row in eachrow(quantity)
  ]
  sort!(quantity, [:year, :product])
  return quantity
end

# ============================================================================
# Refresh
# ============================================================================

function build_input_output_data()
  use_table = fetch_use_table()
  reported = reported_use(use_table)
  supply = fetch_supply_table(reported)
  carried_margins, margin_service_totals = margin_source_parts(fetch_margin_table())
  net_product_taxes = fetch_net_product_tax_table()
  net_product_tax_totals = accounting_table(use_table, "D21X31")
  residents = direct_purchase_adjustment(use_table, "OP_RES")
  tourist_spend = reported_tourist_spend(direct_purchase_adjustment(use_table, "OP_NRES"))
  purchaser_use, services = purchaser_use_data(
    reported,
    residents,
    margin_service_totals,
  )
  carried_margins = reconcile_carried_margins(carried_margins, purchaser_use)
  imports = sum_by(
    vcat(
      accounting_series(use_table, "CPA_TOTAL", "TU"; stock_flow = "IMP"),
      residents[:, [:year, :value]],
    ),
    [:year],
  )
  exports = sum_by(
    vcat(
      accounting_series(use_table, "P2_ADJ", "P6"),
      tourist_spend,
    ),
    [:year],
  )
  output = accounting_series(use_table, "P1", "TOTAL")
  fixed_investment = fixed_investment_data(
    purchaser_use,
    carried_margins,
    net_product_taxes,
  )

  return (;
    use_table,
    supply,
    purchaser_use,
    carried_margins,
    services,
    net_product_taxes,
    net_product_tax_totals,
    tourist_spend,
    imports,
    exports,
    output,
    fixed_investment,
  )
end

function write_input_output_data!(data, dir = eurostat_input_output_data_dir)
  mkpath(dir)
  purchaser_use_p_u = sum_by(data.purchaser_use, [:product, :use, :year])
  q_p_u = Dict((row.product, row.use, row.year) => row.value for row in eachrow(purchaser_use_p_u))
  @assert Set(
    (row.product, row.use, row.year)
    for row in eachrow(data.carried_margins)
    if row.year == calibration_year && abs(row.value) > cell_tolerance
  ) ⊆ keys(q_p_u) "Each reported margin needs purchaser use"
  @assert Set(
    (row.product, row.use, row.year)
    for row in eachrow(data.net_product_taxes)
    if row.year == calibration_year && abs(row.value) > cell_tolerance
  ) ⊆ keys(q_p_u) "Each net product tax needs purchaser use"
  @assert all(
    abs(q_p_u[row.product, row.use, row.year]) > cell_tolerance
    for row in eachrow(data.net_product_taxes)
    if row.year == calibration_year && abs(row.value) > cell_tolerance
  ) "Each net product tax needs non-zero purchaser use"
  @assert all(
    abs(q_p_u[row.product, row.use, row.year]) > cell_tolerance
    for row in eachrow(data.carried_margins)
    if row.year == calibration_year && abs(row.value) > cell_tolerance
  ) "Each margin rate needs non-zero purchaser use"
  tax = Dict((row.use, row.year) => row.value for row in eachrow(data.net_product_tax_totals))
  net_product_tax_u = DataFrame([
    (use = u, year = year, value = get(tax, (u, year), 0.0))
    for u in [source_industry; final_uses] for year in data_years
  ])

  CSV.write(
    joinpath(dir, "input_output_supply.csv"),
    long_format(:qY_p_i, data.supply, [:product, :industry, :year]),
  )
  CSV.write(
    joinpath(dir, "input_output_purchaser_use.csv"),
    vcat(
      long_format(:qPurchaserUse_p_u_o, data.purchaser_use, cell_index),
      long_format(:qPurchaserUse_p_u, purchaser_use_p_u, [:product, :use, :year]),
      long_format(:qM_p_i, rename(purchaser_use_p_u[in.(purchaser_use_p_u.use, Ref(Set(source_industry))), :], :use => :industry), [:product, :industry, :year]),
      long_format(:qC_p, select(purchaser_use_p_u[purchaser_use_p_u.use .== :C, :], :product, :year, :value), [:product, :year]),
      long_format(:qG_p, select(purchaser_use_p_u[purchaser_use_p_u.use .== :G, :], :product, :year, :value), [:product, :year]),
      long_format(:qI_p, select(purchaser_use_p_u[purchaser_use_p_u.use .== :K, :], :product, :year, :value), [:product, :year]),
      long_format(:qX_p, select(purchaser_use_p_u[purchaser_use_p_u.use .== :X, :], :product, :year, :value), [:product, :year]),
      long_format(:qI, sum_by(purchaser_use_p_u[purchaser_use_p_u.use .== :K, :], [:year]), [:year]),
    ),
  )
  CSV.write(
    joinpath(dir, "input_output_margins.csv"),
    vcat(
      long_format(:qMarginBundle_p_u, data.carried_margins, [:product, :use, :year]),
      long_format(:qMarginService_s_u_o, data.services, [:service, :use, :origin, :year]),
      long_format(:qMarginService_s_u, sum_by(data.services, [:service, :use, :year]), [:service, :use, :year]),
    ),
  )
  CSV.write(
    joinpath(dir, "input_output_net_product_tax.csv"),
    vcat(
      long_format(:vntProduct_p_u, data.net_product_taxes, [:product, :use, :year]),
      long_format(:vntProduct_u, net_product_tax_u, [:use, :year]),
    ),
  )
  CSV.write(
    joinpath(dir, "input_output_aggregate_totals.csv"),
    vcat(
      long_format(:vY, data.output, [:year]),
      long_format(:vCTourist, data.tourist_spend, [:year]),
      long_format(:vM, data.imports, [:year]),
      long_format(:vX, data.exports, [:year]),
    ),
  )
  CSV.write(
    joinpath(dir, "input_output_fixed_investment.csv"),
    vcat(
      long_format(
        :qI_p,
        select(data.fixed_investment, :product, :year, :quantity => :value),
        [:product, :year],
      ),
      long_format(
        :vI_p,
        select(data.fixed_investment, :product, :year, :purchaser_value => :value),
        [:product, :year],
      ),
    ),
  )
  return nothing
end

function refresh_input_output_data!(dir = eurostat_input_output_data_dir)
  data = build_input_output_data()
  write_input_output_data!(data, dir)
  return data
end

# ============================================================================
# Energy split
# ============================================================================
const energy_prices_data_dir = joinpath(@__DIR__, "..", "..", "Data", "energy_prices")
# Parent of each product in the energy price files.
const money_parent = Dict(:B05 => :B, :B06 => :B, :C19 => :C19, :D => :D)
# Energy products that the data report for too few years. Their values stay in the rest (_PX).
const energy_in_rest = Set([:C19_P16])
# The Eurostat split of B rounds each part to 0.01 mio EUR, so a residual can be this far below zero.
const rounding = 0.02
const residual_product = Set(Symbol(p, "_PX") for p in keys(energy_split_products))

"""Sum (key, value) pairs by a new key."""
function sum_by_key(cells, key)
  total = Dict{Tuple,Float64}()
  for (k, v) in cells
    total[key(k)] = get(total, key(k), 0.0) + v
  end
  return total
end

"""Rows of an energy price file for the parents in energy_split_products, with the split product in column q."""
function energy_rows(file)
  df = CSV.read(joinpath(energy_prices_data_dir, file), DataFrame)
  df = df[[haskey(energy_split_products, money_parent[Symbol(p)]) for p in df.product], :]
  df.q = [Symbol(money_parent[Symbol(p)], "_", e) for (p, e) in zip(df.product, df.energy)]
  df = df[.!in.(df.q, Ref(energy_in_rest)), :]
  @assert all(haskey.(Ref(energy_split_parent), df.q)) "energy_split_products lacks a product in $file"
  transform!(df, intersect(names(df), ["who", "origin"]) .=> ByRow(Symbol); renamecols = false)
  return df
end

"""Cells of energy rows, keyed by the given columns."""
energy_cells(df, cols) = sum_by_key(zip(Tuple.(eachrow(df[!, cols])), df.value), identity)

"""Replace each parent cell by its energy cells and a _PX cell with the rest. The product is the first index."""
function split_parents(cells, energy)
  parent_key(k) = (energy_split_parent[first(k)], Base.tail(k)...)
  energy_total = sum_by_key(energy, parent_key)
  parents = union(keys(energy_total), [k for k in keys(cells) if haskey(energy_split_products, first(k))])
  rest = Dict((Symbol(first(k), "_PX"), Base.tail(k)...) => get(cells, k, 0.0) - get(energy_total, k, 0.0) for k in parents)
  kept = filter(c -> !haskey(energy_split_products, first(first(c))), cells)
  return filter(c -> abs(last(c)) > cell_tolerance, merge(kept, energy, rest))
end

"""Move a _PX margin or tax whose _PX use is below rounding to the buyer's energy products of the same parent,
in proportion to their use. The split leaves such amounts where it books a buyer's whole parent use as energy."""
function move_orphans(cells, use)
  orphan(k) = first(k) in residual_product && abs(get(use, k, 0.0)) <= rounding
  moved = Dict{Tuple,Float64}(k => v for (k, v) in cells if !orphan(k))
  for (k, v) in cells
    orphan(k) || continue
    (px, u, year) = k
    targets = [(q, u, year) for q in energy_split_products[energy_split_parent[px]] if q != px && abs(get(use, (q, u, year), 0.0)) > rounding]
    @assert !isempty(targets) "No energy use of $u in $year to carry the $px amount $v"
    weight = sum(abs(use[t]) for t in targets)
    foreach(t -> moved[t] = get(moved, t, 0.0) + v * abs(use[t]) / weight, targets)
  end
  return moved
end

"""Write the input-output data with each parent in energy_split_products replaced by its energy products.
Read the Eurostat input-output data and the files of the energy price data steps."""
function refresh_energy_split_data!(dir = energy_split_data_dir)
  eurostat(file, variable) = read_cells(joinpath(eurostat_input_output_data_dir, "input_output_$file.csv"), variable)
  money = energy_rows("energy_money.csv")
  layers = energy_rows("energy_margins_taxes.csv")
  supply = split_parents(eurostat("supply", "qY_p_i"),
    energy_cells(money[(money.side .== "supply") .& (money.origin .== :domestic), :], [:q, :who, :year]))
  use = split_parents(eurostat("purchaser_use", "qPurchaserUse_p_u_o"),
    energy_cells(money[money.side .== "use", :], [:q, :who, :origin, :year]))
  @assert all(v >= -rounding for ((q, _, _), v) in supply if q in residual_product) "Energy supply exceeds its parent's supply"
  @assert all(v >= -rounding for ((q, u, _, _), v) in use if q in residual_product && u != :INV) "Energy use exceeds its parent's use"
  use_p_u = sum_by_key(use, k -> (k[1], k[2], k[4]))
  layer(name) = energy_cells(layers[layers.layer .== name, :], [:q, :who, :year])
  margins = move_orphans(split_parents(eurostat("margins", "qMarginBundle_p_u"), layer("margins")), use_p_u)
  taxes = move_orphans(split_parents(eurostat("net_product_tax", "vntProduct_p_u"), layer("taxes")), use_p_u)
  table(cells, cols) = sort!(DataFrame([NamedTuple{cols}((k..., v)) for (k, v) in cells]), collect(cols[1:end-1]))
  purchaser_use = table(use, (:product, :use, :origin, :year, :value))
  carried_margins = table(margins, (:product, :use, :year, :value))
  net_product_taxes = table(taxes, (:product, :use, :year, :value))
  totals(variable) = table(eurostat("aggregate_totals", variable), (:year, :value))
  write_input_output_data!((;
    supply = table(supply, (:product, :industry, :year, :value)),
    purchaser_use,
    carried_margins,
    services = table(eurostat("margins", "qMarginService_s_u_o"), (:service, :use, :origin, :year, :value)),
    net_product_taxes,
    net_product_tax_totals = table(eurostat("net_product_tax", "vntProduct_u"), (:use, :year, :value)),
    output = totals("vY"),
    tourist_spend = totals("vCTourist"),
    imports = totals("vM"),
    exports = totals("vX"),
    fixed_investment = fixed_investment_data(purchaser_use, carried_margins, net_product_taxes),
  ), dir)
  # The CO2 tax is a part of the net product taxes above.
  co2_tax = energy_cells(layers[(layers.layer .== "taxes") .& (layers.component .== "co2_tax"), :], [:q, :who, :year])
  CSV.write(joinpath(dir, "input_output_co2_tax.csv"),
    long_format(:vtCO2_p_u, table(co2_tax, (:product, :use, :year, :value)), [:product, :use, :year]))
  return nothing
end



end # module

if abspath(PROGRAM_FILE) == abspath(@__FILE__)
  InputOutputData.refresh_energy_split_data!()
end