# Solve one shock scenario against the calibrated baseline and write its report.
# To create another experiment, copy this file and change the marked settings
# and shock definition below.
using SquareModels
import GREU: Settings, Time, loaded_module_by_name, base_model, Exports, Labor, InputOutput, Taxes, DataUtils
import GREU.Labor: labor_l_i, nL_l_i
import GREU.Time: T
import GREU.Log: @log_time

model_modules = [loaded_module_by_name[name] for name in Settings.model_modules]

# ==============================================================================
# Shock settings
# ==============================================================================
# Choose the first shocked year
t1 = Time.t1 = 2026

# Create residual variables before loading their calibrated values.
block = base_model(model_modules)
baseline = load(joinpath(@__DIR__, "..", "Output", "baseline.parquet"), block.model)

# ==============================================================================
# Shock definition
# ==============================================================================
scenario = copy(baseline)
coal_tax = [Taxes.tProduct_p_u_o[k...] for k in DataUtils.index_tuple.(keys(Taxes.tProduct_p_u_o)) if k[1] == :B_P09 && k[4] >= t1 && !isnothing(baseline[Taxes.tProduct_p_u_o[k...]])]
scenario[coal_tax] .+= 0.3
@log_time solve!(block, scenario; start_values=baseline, run_test_constraints=false, replace_nothing=1.0)

# Report settings
report_file = "B_P09_tax_report.html"
tables_file = "B_P09_tax_tables.html"
shock_title = "Coal tax +0.3 per unit"
extra_figures = [options -> "Labour productivity" => @plot(Labor.qL2nL; options...)]


# ==============================================================================
# Export scenario
# ==============================================================================
mkpath(output_dir)
unload(joinpath(output_dir, "scenario.parquet"), scenario)

# ==============================================================================
# Write one HTML report for the solved scenario.
# ==============================================================================
include("Reports/ShockReport.jl")
shock_report = ShockReport.write_report(
  joinpath(@__DIR__, "..", "Output", report_file), baseline, scenario;
  extra_figures,
  shock_title,
  periods=(t1-1):T,
)

# One styled HTML report with three tables: percentage deviation from baseline in 2050.
include("Reports/ShockTables.jl")
ShockTables.write_tables(
    joinpath(@__DIR__, "..", "Output", "ShockTables", tables_file),
    baseline, scenario;
    shock_title,
    year=2050
)

