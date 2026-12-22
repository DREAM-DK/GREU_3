# Read the energy technology source tables and build the technologies of the partial model.
# Write the model input files.
# Keep energy technology equations in EnergyTechnology.jl.
include(joinpath(@__DIR__, "..", "Settings.jl"))
include("EnergyTechnologySettings.jl")
include(joinpath(@__DIR__, "..", "Functions", "DataUtils.jl"))

module EnergyTechnologyData

using CSV
using DataFrames
using DataFramesMeta
using ..Settings: calibration_year, terminal_year
import ..EnergyTechnologySettings:
  energy_technology_data_dir,
  included_service_users,
  technology_lifespan,
  technology_discount_rate,
  source_capital_cost,
  running_cost_rate,
  split_potential,
  split_cost_steps,
  electrification_cost_factors,
  electrification_potential,
  minimum_capital_cost,
  source_electricity,
  electricity_price_fallback,
  energy_price_proxy,
  money_unit,
  minimum_potential,
  minimum_service_demand
import ..DataUtils: long_format

const model_years = calibration_year:terminal_year

"""Lowercase a source name and join its words with _, such as "Natural gas incl. biongas" to natural_gas_incl_biongas."""
label(x) = strip(replace(lowercase(string(x)), r"[^a-z0-9]+" => "_"), '_')

"""Value today of 1 per year for n years, with the first year not discounted."""
annuity(r, n) = (1 - (1 / (1 + r))^n) / (1 - 1 / (1 + r))

# ============================================================================
# Source tables
# ============================================================================

"""One source table, with text indices, a year and a value.

A stored zero is written Eps. Drop zeros: the source stores zero prices in years
without data.
"""
function read_source_table(name)
  df = CSV.read(joinpath(energy_technology_data_dir, "$name.csv"), DataFrame; types = String)
  return @chain df begin
    @rtransform(:value = :Val == "Eps" ? 0.0 : parse(Float64, :Val), :year = parse(Int, :t))
    @rsubset(:value != 0)
    select(Not([:Val, :t]))
  end
end

# Included service users, without those whose demand stays negligible.
const included = let df = read_source_table("qES")
  large = Set((row.d, row.es) for row in eachrow(df) if row.value >= minimum_service_demand)
  Set(u for u in included_service_users if u in large)
end

"""Energy service demand by service and user, in PJ."""
function service_demand()
  df = @chain read_source_table("qES") begin
    @rsubset((:d, :es) in included)
    @rtransform(:service = label(:es), :user = "i" * :d)
  end
  @assert Set(zip(df.d, df.es)) == included "Each included service user needs service demand"
  return df[:, [:service, :user, :year, :value]]
end

"""Potential of each technology in the source data, as a share of the service."""
function technology_potentials()
  df = @chain read_source_table("sqTPotential_input") begin
    @rsubset((:d, :es) in included)
    @rtransform(:technology = label(:l_input), :service = label(:es), :user = "i" * :d)
  end
  shares = @by(df, [:service, :user, :year], :total = sum(:value))
  @assert all(isapprox.(shares.total, 1; atol = 1e-9)) "Source potentials must sum to one by service user and year"
  # Leave out technologies whose potential stays negligible, and scale the rest to sum to one.
  transform!(groupby(df, [:technology, :service, :user]), :value => maximum => :largest)
  df = df[df.largest .>= minimum_potential, :]
  transform!(groupby(df, [:service, :user, :year]), :value => (v -> v ./ sum(v)) => :value)
  return df[:, [:technology, :service, :user, :year, :value]]
end

"""Energy input of each technology in the source data, in PJ per PJ of service."""
function technology_inputs()
  return @chain read_source_table("uTE_input") begin
    @rsubset((:d, :es) in included)
    @rtransform(:technology = label(:l_input), :service = label(:es), :user = "i" * :d, :source_energy = :e, :energy = label(:e))
    select(:technology, :service, :user, :source_energy, :energy, :year, :value)
  end
end

"""Marginal energy price including taxes, in source money per PJ, for every service user."""
energy_prices() = read_source_table("pEpj_marg")

# ============================================================================
# Model years
# ============================================================================

"""Each series in every model year, held at its first or last data year outside the data years."""
function extend_years(df, key_columns)
  return combine(groupby(df, key_columns)) do series
    value = Dict(zip(series.year, series.value))
    first_year, last_year = extrema(series.year)
    DataFrame(year = collect(model_years), value = [value[clamp(y, first_year, last_year)] for y in model_years])
  end
end

# ============================================================================
# Prices
# ============================================================================

"""Price of each energy input of a service user, from the first of these that the source has: the price
for the service user; for electricity, the fallback user's price; the price of the energy's proxy; the
user's average price of the energy in its other services; the average price of the energy in the service
over all users."""
function service_prices(prices, inputs)
  needed = unique(vcat(
    inputs[:, [:service, :user, :source_energy]],
    unique(DataFrame(service = inputs.service, user = inputs.user, source_energy = source_electricity)),
  ))
  source = @rtransform(prices, :service = label(:es), :user = "i" * :d, :source_energy = :e)
  fallback_service, fallback_user = label(electricity_price_fallback[1]), "i" * electricity_price_fallback[2]
  @assert any((source.service .== fallback_service) .& (source.user .== fallback_user) .& (source.source_energy .== source_electricity)) "The electricity price fallback needs a price in the source"
  average(rows) = @by(rows, :year, :value = sum(:value) / length(:value))

  function series(service, user, energy)
    same = source[source.source_energy .== energy, :]
    own = same[(same.service .== service) .& (same.user .== user), :]
    nrow(own) > 0 && return own
    energy == source_electricity && return same[(same.service .== fallback_service) .& (same.user .== fallback_user), :]
    haskey(energy_price_proxy, energy) && return series(service, user, energy_price_proxy[energy])
    in_user = same[same.user .== user, :]
    nrow(in_user) > 0 && return average(in_user)
    in_service = same[same.service .== service, :]
    @assert nrow(in_service) > 0 "No price for $energy in $service, $user, in the user's other services or in other users of the service"
    return average(in_service)
  end

  rows = DataFrame()
  for need in eachrow(needed)
    s = series(need.service, need.user, need.source_energy)
    extended = extend_years(DataFrame(year = s.year, value = s.value, key = 1), [:key])
    append!(rows, DataFrame(
      service = need.service, user = need.user, source_energy = need.source_energy,
      energy = label(need.source_energy), year = extended.year, value = extended.value,
    ))
  end
  return rows
end

# ============================================================================
# Technologies
# ============================================================================

"""Split each technology with a potential above `split_potential` into four equal parts.
The three new parts cost more. `source` names the source technology of each part."""
function split_large_technologies(potentials)
  parts(potential) = potential > split_potential ? 4 : 1
  return DataFrame([
    (
      technology = k == 1 ? row.technology : "$(row.technology)_$k",
      source = row.technology,
      service = row.service,
      user = row.user,
      year = row.year,
      potential = row.value / parts(row.value),
      capital_cost = source_capital_cost + (k == 1 ? 0.0 : split_cost_steps[k - 1]),
    )
    for row in eachrow(potentials) for k in 1:parts(row.value)
  ])
end

"""Energy inputs of the technologies, which a split technology shares with its source."""
function split_technology_inputs(technologies, inputs)
  df = innerjoin(
    technologies[:, [:technology, :source, :service, :user, :year]],
    rename(inputs, :technology => :source),
    on = [:source, :service, :user, :year],
  )
  return df[:, [:technology, :service, :user, :source_energy, :energy, :year, :value]]
end

"""Electrification technologies: electricity only, with capital costs above the costliest
technology of the service user, net of the electricity price."""
function electrification_technologies(technologies, inputs, prices)
  energy_cost = @by(
    innerjoin(inputs, prices, on = [:service, :user, :source_energy, :energy, :year], renamecols = "" => "_price"),
    [:technology, :service, :user, :year],
    :energy_cost = sum(:value .* :value_price),
  )
  unit_cost = @rtransform(
    innerjoin(technologies, energy_cost, on = [:technology, :service, :user, :year]),
    :unit_cost = :energy_cost + :capital_cost,
  )
  costliest = @by(unit_cost, [:service, :user, :year], :costliest = maximum(:unit_cost))
  electricity_price = @select(@rsubset(prices, :source_energy == source_electricity), :service, :user, :year, :electricity_price = :value)
  basis = innerjoin(costliest, electricity_price, on = [:service, :user, :year])

  new_technologies = DataFrame([
    (
      technology = "t_electrification_$k",
      source = "t_electrification_$k",
      service = row.service,
      user = row.user,
      year = row.year,
      potential = electrification_potential,
      capital_cost = max(minimum_capital_cost, row.costliest * factor - row.electricity_price),
    )
    for row in eachrow(basis) for (k, factor) in enumerate(electrification_cost_factors)
  ])
  new_inputs = DataFrame(
    technology = new_technologies.technology,
    service = new_technologies.service,
    user = new_technologies.user,
    source_energy = source_electricity,
    energy = label(source_electricity),
    year = new_technologies.year,
    value = 1.0,
  )
  return new_technologies, new_inputs
end

"""Investment and running cost per PJ of service that give each technology its levelized capital cost."""
function capital_costs(technologies)
  a = annuity(technology_discount_rate, technology_lifespan)
  return @rtransform(
    technologies,
    :investment = money_unit * :capital_cost * a / (1 + running_cost_rate * a),
    :running = running_cost_rate * money_unit * :capital_cost * a / (1 + running_cost_rate * a),
  )
end

# ============================================================================
# Refresh
# ============================================================================

function build_energy_technology_data()
  demand = extend_years(service_demand(), [:service, :user])
  source_technologies = split_large_technologies(extend_years(technology_potentials(), [:technology, :service, :user]))
  source_inputs = split_technology_inputs(
    source_technologies,
    extend_years(technology_inputs(), [:technology, :service, :user, :source_energy, :energy]),
  )
  prices = service_prices(energy_prices(), source_inputs)
  electrification, electrification_inputs = electrification_technologies(source_technologies, source_inputs, prices)

  technologies = capital_costs(vcat(source_technologies, electrification))
  inputs = vcat(source_inputs, electrification_inputs)
  @assert Set(zip(inputs.service, inputs.user, inputs.energy, inputs.year)) ⊆
          Set(zip(prices.service, prices.user, prices.energy, prices.year)) "Each energy input needs a price"
  return (; demand, technologies, inputs, prices)
end

function write_energy_technology_data!(data, dir = energy_technology_data_dir)
  mkpath(dir)
  technologies = data.technologies
  lifetimes = unique(technologies[:, [:technology, :service, :user]])
  users = unique(data.demand[:, [:user, :year]])
  price_rows = unique(data.prices[:, [:service, :energy, :user, :year, :value]])

  CSV.write(
    joinpath(dir, "energy_technology_services.csv"),
    vcat(
      long_format(:qES_es_d, data.demand, [:service, :user, :year]),
      long_format(:pTK_d, insertcols(users, :value => 1.0), [:user, :year]),
    ),
  )
  CSV.write(
    joinpath(dir, "energy_technology_technologies.csv"),
    vcat(
      long_format(:rTPotential_l_es_d, @select(technologies, :technology, :service, :user, :year, :value = :potential), [:technology, :service, :user, :year]),
      long_format(:uTI_l_es_d, @select(technologies, :technology, :service, :user, :year, :value = :investment), [:technology, :service, :user, :year]),
      long_format(:uTC_l_es_d, @select(technologies, :technology, :service, :user, :year, :value = :running), [:technology, :service, :user, :year]),
      long_format(:uTE_l_es_e_d, data.inputs, [:technology, :service, :energy, :user, :year]),
      long_format(:nTLife_l_es_d, insertcols(lifetimes, :value => Float64(technology_lifespan)), [:technology, :service, :user]),
      long_format(:rTDiscount_l_es_d, insertcols(lifetimes, :value => technology_discount_rate), [:technology, :service, :user]),
    ),
  )
  CSV.write(
    joinpath(dir, "energy_technology_prices.csv"),
    vcat(
      long_format(:pEBase_es_e_d, @rtransform(price_rows, :value = money_unit * :value), [:service, :energy, :user, :year]),
      # The source prices include taxes, so the tax is zero here.
      long_format(:tqE_es_e_d, @rtransform(price_rows, :value = 0.0 * :value), [:service, :energy, :user, :year]),
    ),
  )
  return nothing
end

function refresh_energy_technology_data!(dir = energy_technology_data_dir)
  data = build_energy_technology_data()
  write_energy_technology_data!(data, dir)
  return data
end

end # module

if abspath(PROGRAM_FILE) == abspath(@__FILE__)
  EnergyTechnologyData.refresh_energy_technology_data!()
end