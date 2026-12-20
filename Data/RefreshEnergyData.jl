# ==============================================================================
# Physical energy account
# ==============================================================================
# Reads industry_resolution.csv through InputOutputSettings, so run the industry
# resolution section first.
include(joinpath(@__DIR__, "..", "Model", "Modules", "EnergyBalanceData.jl"))

EnergyBalanceData.refresh_energy_balance_data!()

# ==============================================================================
# Air emissions account
# ==============================================================================
# Reads industry_resolution.csv through InputOutputSettings, so run the industry
# resolution section first. It fetches its own burned fuel from PEFA, so it does
# not need the energy section.
include(joinpath(@__DIR__, "..", "Model", "Modules", "EmissionsData.jl"))

EmissionsData.refresh_emissions_data!()

# ==============================================================================
# Energy prices
# ==============================================================================
# Reads industry_resolution.csv through InputOutputSettings, so run the industry
# resolution section first.
include(joinpath(@__DIR__, "..", "Model", "EnergyPrices", "EnergyPricesData.jl"))

EnergyPricesData.refresh_energy_prices_data!()

# ==============================================================================
# Energy key
# ==============================================================================
# Reads DST-filerne (energy_and_emissions.xlsx in data/energy_prices), which hold 2020 only.
include(joinpath(@__DIR__, "..", "Model", "EnergyPrices", "EnergyKeyData.jl"))

EnergyKeyData.refresh_energy_key_data!()

# ==============================================================================
# Energy money and basic prices
# ==============================================================================
# Reads the energy key, the supply and use tables, the split of B and the energy
# account, so run the input-output, energy, energy price and energy key sections first.
include(joinpath(@__DIR__, "..", "Model", "EnergyPrices", "EnergyMoneyData.jl"))

EnergyMoneyData.refresh_energy_money_data!()

# ==============================================================================
# Energy margins, taxes and purchaser prices
# ==============================================================================
# Reads the energy key, the energy money, the margin and net tax tables and the
# energy prices, so run the input-output, energy price, energy key and energy money
# sections first.
include(joinpath(@__DIR__, "..", "Model", "EnergyPrices", "EnergyMarginsTaxesData.jl"))

EnergyMarginsTaxesData.refresh_energy_margins_taxes_data!()

