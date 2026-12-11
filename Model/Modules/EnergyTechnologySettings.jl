# Settings for the energy technology model: its source data, the rules that build its
# technologies, and the mappings that link it to the CGE model.
module EnergyTechnologySettings

# ============================================================================
# Source data
# ============================================================================
const energy_technology_data_dir = joinpath(@__DIR__, "..", "..", "Data", "energy_technology")

# Service users to include, as source industry code and purpose.
const included_service_users = [("10120", "process_normal")]

# Technology rules.
const technology_lifespan = 5
const technology_discount_rate = 0.05
const source_capital_cost = 0.01                        # Levelized capital cost per PJ of a technology in the source data.
const running_cost_rate = 0.1                           # Yearly running cost per unit of investment cost.
const split_potential = 0.5                             # A technology with a larger potential is split into four.
const split_cost_steps = [0.005, 0.01, 0.015]           # Extra capital cost of the three new parts of a split technology.
const electrification_cost_factors = [1.02, 1.04, 1.1, 1.2]
const electrification_potential = 0.1
const minimum_capital_cost = 0.001

# Electricity in the source, and the price it takes where a service user has none.
const source_electricity = "Electricity"
const electricity_price_fallback = ("heating", "71000")

# The source is in billion DKK and the model in million EUR.
const dkk_per_eur = 7.46
const money_unit = 1000 / dkk_per_eur

# ============================================================================
# Link to the CGE model
# ============================================================================
# CGE industry of each user in the energy technology model.
const linked_industry = Dict(:i10120 => :iC10_12)

# CGE product of each energy. Energy without a product keeps its source price.
const linked_product = Dict(
  :electricity => :D_P26,
  :natural_gas_incl_biongas => :D_P13,
  :biogas => :D_P25,
  :coal_and_coke => :B_P09,
  :diesel_for_transport => :C19_P17,
  :other_oil_products => :C19_P19,
)

# CGE capital type of the machinery in the energy technologies.
const linked_capital = :equipment

end # module