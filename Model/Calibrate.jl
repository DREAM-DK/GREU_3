# Calibrate selected modules, test them with zero shock, and export the baseline.
# The static result supplies start values for the dynamic solve.
using Revise
using SquareModels
include("Functions/Helper.jl")
include("Reports/BaselineReport.jl")
import GREU:
  Settings,
  Time,
  model,
  loaded_modules,
  loaded_module_by_name,
  assign_data!,
  base_model
import GREU.Log: @log_time
import GREU.GrowthInflationAdjustment: adjust_growth_inflation!
import GREU.Calibration:
  residual_tolerances

const output_dir = joinpath(@__DIR__, "..", "Output")

# ==============================================================================
# Data
# ==============================================================================
data = assign_data!(ModelDictionary(model))
@log_time adjust_growth_inflation!(data)

# ============================================================================
# Model modules
# ============================================================================
model_modules = [loaded_module_by_name[name] for name in Settings.model_modules]

# The full-horizon model tells calibration which variables are parameters.
Time.T = Time.max_terminal_year
base_blocks = [m.define_equations() for m in model_modules]
base_block = sum(base_blocks)

# ============================================================================
# Static calibration
# ============================================================================
static_solution, static_calibrated_parameters = static_calibration(
                      data,
                      base_block
                    )

assert_residuals_small(static_solution; rtol=1e-4, residual_tolerances(static_solution, model_modules)...,
  msg="Large residuals after static calibration")

# ==============================================================================
# Dynamic calibration
# ==============================================================================
previous_solution_path = joinpath(output_dir, "previous_baseline.parquet")
previous_solution = (isfile(previous_solution_path) ? load(previous_solution_path, model) : nothing)

# Default: one solve, starting from the static solution.
baseline = @log_time "dynamic calibration" dynamic_calibration(
  data, static_solution, static_calibrated_parameters; base_blocks)

# Step by step, in stages of `step` years:
# baseline = @log_time "dynamic calibration" dynamic_calibration(
#   data, static_solution, static_calibrated_parameters; base_blocks, step=5)

# Starting from the previous baseline:
# baseline = @log_time "dynamic calibration" dynamic_calibration(
#   data, static_solution, static_calibrated_parameters; base_blocks, previous_solution)

assert_residuals_small(baseline; rtol=1e-4, residual_tolerances(baseline, model_modules)...,
  msg="Large residuals after dynamic calibration")

# ==============================================================================
# Tests
# ==============================================================================
# Zero shock test: After calibration, solving the base model with no changes should give identical results
Time.t1 = 2026
zero_shock = solve(base_model(model_modules), baseline; run_test_constraints=false)
assert_no_diff(baseline, zero_shock; atol=1e-5, msg="Zero shock test failed")

# ==============================================================================
# Export baseline
# ==============================================================================
mkpath(output_dir)
unload(joinpath(output_dir, "baseline.parquet"), baseline)

# ==============================================================================
# Write baseline report
# ==============================================================================
isnothing(previous_solution) ?
  BaselineReport.write_report("Baseline" => baseline) :
  BaselineReport.write_report("Baseline" => baseline, "Previous baseline" => previous_solution)


using SquareModels, Statistics
let
  files = [joinpath(r, f) for (r, _, fs) in walkdir("Data") for f in fs]
  file(name) = only(filter(endswith(name), files))
  read(f, v) = (d = read_sparse_array(file(f); variable=v); Dict(k => d[k...] for k in eachindex(d)))
  uTC = read("energy_technology_technologies.csv", "uTC_l_es_d")
  uTI = read("energy_technology_technologies.csv", "uTI_l_es_d")
  r   = read("energy_technology_technologies.csv", "rTDiscount_l_es_d")
  n   = read("energy_technology_technologies.csv", "nTLife_l_es_d")
  t1  = minimum(last(k) for k in keys(read("energy_technology_services.csv", "qES_es_d")))
  annuity(r, n) = (1 - (1/(1+r))^n) / (1 - 1/(1+r))
  rows = []
  for (key, life) in n
    path = Dict(last(k) => v for (k, v) in uTC if k[1:end-1] == key)
    isempty(path) && continue
    years = sort(collect(keys(path)))
    c(y) = path[min(max(y, first(years)), last(years))]
    rate, life = r[key], Int(life)
    A = annuity(rate, life)
    inv = get(uTI, (key..., t1), 0.0)
    start = inv / A + c(t1)
    model = (inv + sum(c(t1 + k) / (1 + rate)^k for k in 0:life-1)) / A
    push!(rows, (key, length(years), extrema(values(path)), (start - model) / model))
  end
  diffs = abs.(last.(rows))
  println("t1 = $t1, technologies = $(length(rows)), uTC years per technology = $(extrema(getindex.(rows, 2)))")
  println("Gap |start - model| / model: median $(round(median(diffs), sigdigits=2)), max $(round(maximum(diffs), sigdigits=2)), above 1%: $(count(>(0.01), diffs))")
  foreach(println, first(sort(rows, by = x -> -abs(last(x))), 10))
end 