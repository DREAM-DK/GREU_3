# GREU 3.0

# To work with detailed energy products and the green transition modules:
# - set split_energy_products = true in settings.jl. This also adds the green transition modules.
# - run the code below to split the energy products
include(joinpath(@__DIR__, "Data", "SplitEnergyProducts.jl"))


# Calibrate the model.
include("Model/Calibrate.jl")
import GREU

# Run a shock.
# include("Shocks/Shock.jl")
# include("Shocks/HomogeneityShock.jl")

# CO2 tax +100 EUR per tonne on industries' energy use other than transport.
shock_name = "co2_tax_withAbatement"  # Prefix for the output files.
include("Shocks/Co2TaxShock.jl")


# Additional reports.
# include("Model/Reports/PrintOutput.jl")
# include("Model/Reports/ReportGDPDecomposition.jl")
# include("Model/Reports/ReportCompareSolutions.jl")
# include("Model/Reports/ReportEmissions.jl")


# Explore the model variables.
include("Model/Reports/VariableExplorer.jl")
# Go into the terminal and press ctrl+c to exit the variable explorer.