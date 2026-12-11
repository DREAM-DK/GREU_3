# GREU 3.0

# Refresh data (only needed when updating the data).
# run(`$(Base.julia_cmd()) --project=$(@__DIR__) $(joinpath(@__DIR__, "Data", "RefreshData.jl"))`)

# Calibrate the model.
include("Model/Calibrate.jl")
import GREU
# Run a shock.
include("Shocks/Shock.jl")
# include("Shocks/HomogeneityShock.jl")

# Additional reports.
include("Model/Reports/PrintOutput.jl")
# include("Model/Reports/ReportGDPDecomposition.jl")
# include("Model/Reports/ReportCompareSolutions.jl")

let y = 2030, E = GREU.EnergyMarkets, IO = InputOutput
  change(p, u) = round(100 * (scenario[IO.qPurchaserUse_p_u[p,u,y]] / baseline[IO.qPurchaserUse_p_u[p,u,y]] - 1); digits = 2)
  for i in sort([i for (p,i) in E.energy_input_p_i if p == :B_P09]), p in sort([p for (p,j) in E.energy_input_p_i if j == i])
    println(rpad("$i $p", 22), change(p, i), "%")
  end
  println(rpad("iD B_P09 (fixed share)", 22), change(:B_P09, :iD), "%")
end