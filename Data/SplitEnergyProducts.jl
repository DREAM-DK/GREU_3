# ==============================================================================
# Input-output data with split energy products
# ==============================================================================
# Replaces B, C19 and D by their energy products. Reads the input-output data,
# the energy money and the energy margins and taxes, so run those sections first.
# The model reads the split data when split_energy_products is true in Model/Settings.jl.
include(joinpath(@__DIR__, "..", "Model", "Modules", "InputOutputData.jl"))

InputOutputData.refresh_energy_split_data!()

# ==============================================================================
# Link between energy and the input-output table
# ==============================================================================
# Reads the energy money, the energy account and the split products, so run the
# energy, energy money and split sections first. Set split_energy_products to true
# first, so the link names the split products.
include(joinpath(@__DIR__, "..", "Model", "Modules", "EnergyIOLinkData.jl"))

EnergyIOLinkData.refresh_energy_io_link_data!()

