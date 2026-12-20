# GREU 3.0

# If you want to work with the GREU3-model including detailed energy and green transition you should do two things:
# 1: Add the green transition modules to the model
# - go to settings.jl and add the green transition modules in line 75 and 85
# 2: Add detailed energy products to the model
# - run the code below to split the energy products
#include(joinpath(@__DIR__, "Data", "SplitEnergyProducts.jl"))


# Calibrate the model.
include("Model/Calibrate.jl")
import GREU

# Run a shock.
include("Shocks/Shock.jl")
# include("Shocks/HomogeneityShock.jl")

# CO2 tax +100 EUR per tonne on industries' energy use other than transport.
include("Shocks/Co2TaxShock.jl")


# Additional reports.
include("Model/Reports/PrintOutput.jl")
# include("Model/Reports/ReportGDPDecomposition.jl")
# include("Model/Reports/ReportCompareSolutions.jl")
include("Model/Reports/ReportEmissions.jl")

let y = 2030, E = GREU.EnergyMarkets, IO = InputOutput
  change(p, u) = round(100 * (scenario[IO.qPurchaserUse_p_u[p,u,y]] / baseline[IO.qPurchaserUse_p_u[p,u,y]] - 1); digits = 2)
  for i in sort([i for (p,i) in E.energy_input_p_i if p == :B_P09]), p in sort([p for (p,j) in E.energy_input_p_i if j == i])
    println(rpad("$i $p", 22), change(p, i), "%")
  end
  println(rpad("iD B_P09 (fixed share)", 22), change(:B_P09, :iD), "%")
end



include("Model/Reports/VariableExplorer.jl")
