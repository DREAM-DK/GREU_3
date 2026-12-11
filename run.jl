# GREU 3.0

# Refresh data (only needed when updating the data).
# run(`$(Base.julia_cmd()) --project=$(@__DIR__) $(joinpath(@__DIR__, "Data", "RefreshData.jl"))`)

# Calibrate the model.
include("Model/Calibrate.jl")

# Run a shock.
include("Shocks/Shock.jl")
# include("Shocks/HomogeneityShock.jl")

# Additional reports.
include("Model/Reports/PrintOutput.jl")
# include("Model/Reports/ReportGDPDecomposition.jl")
# include("Model/Reports/ReportCompareSolutions.jl")
