# Raise the CO2 tax by 100 EUR per tonne on industries' energy use other than transport.
# Transport is motor gasoline, jet kerosene and transport diesel, and all fuel in transport industries.
# Fuel with no price, such as refinery gas that a refinery makes itself, has no product tax to raise.
using SquareModels
import GREU: Settings, Time, loaded_module_by_name, base_model
import GREU.Co2Tax: co2_tax_energy, co2_tax_p_u, tCO2_p_u, vtCO2_p_u
import GREU.Emissions: qEmmTotCO2e_b
import GREU.GrowthInflationAdjustment: fq
import GREU.InputOutput: industry
import GREU.Time: T, tBase
import GREU.Log: @log_time

model_modules = [loaded_module_by_name[name] for name in Settings.model_modules]
t1 = Time.t1 = 2026
block = base_model(model_modules)
baseline = load(joinpath(@__DIR__, "..", "Output", "baseline.parquet"), block.model)

# ==============================================================================
# Shock definition
# ==============================================================================
const transport_fuel = [:P14, :P15, :P17]
const transport_industry = [:iH49, :iH50, :iH51]
taxed_p_u = [(p,u) for (p,u) in co2_tax_p_u
  if u in industry && u ∉ transport_industry && isdisjoint(co2_tax_energy[(p,u)], transport_fuel)]

# tCO2_p_u is mio. EUR per kt, in base-year prices: 0.1 is 100 EUR per tonne.
scenario = copy(baseline)
scenario[[tCO2_p_u[p,u,t] for (p,u) in taxed_p_u for t in t1:T]] .+= 0.1
@log_time solve!(block, scenario; start_values=baseline, run_test_constraints=false)

unload(joinpath(@__DIR__, "..", "Output", "co2_tax_scenario.parquet"), scenario)

# ==============================================================================
# Summary and report
# ==============================================================================
# Model values are growth adjusted. Report raw kilotonnes and mio. EUR in base-year prices.
raw(db, var, t) = db[var] * fq^(t-tBase)
for t in (t1, 2030, 2050)
  emissions(db) = raw(db, qEmmTotCO2e_b[:UNFCCC,t], t)
  revenue(db) = sum(raw(db, vtCO2_p_u[p,u,t], t) for (p,u) in co2_tax_p_u)
  println("$t: UNFCCC emissions ", round(emissions(scenario) - emissions(baseline); digits=0), " kt CO2e (",
    round(100 * (emissions(scenario) / emissions(baseline) - 1); digits=2), " %), CO2 tax revenue ",
    round(revenue(scenario) - revenue(baseline); digits=0), " mio. EUR")
end

include("Reports/ShockReport.jl")
ShockReport.write_report(
  joinpath(@__DIR__, "..", "Output", "co2_tax_report.html"), baseline, scenario;
  extra_figures=[options -> "Greenhouse gas emissions (UNFCCC)" => @plot(qEmmTotCO2e_b[:UNFCCC,:]; options...)],
  shock_title="CO2 tax +100 EUR per tonne, industry excl. transport",
  periods=(t1-1):T,
)
