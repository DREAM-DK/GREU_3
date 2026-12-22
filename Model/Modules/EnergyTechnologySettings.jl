# Settings for the energy technology model: its source data, the rules that build its
# technologies, and the mappings that link it to the CGE model.
# To use more of the source data, add service users to included_service_users.
module EnergyTechnologySettings

# ============================================================================
# Source data
# ============================================================================
const energy_technology_data_dir = joinpath(@__DIR__, "..", "..", "Data", "energy_technology")

# Service users to include, as source user codes. Each gets all purposes; missing or tiny ones are dropped.
const included_users = haskey(ENV, "GREU_USERS") ? String.(split(ENV["GREU_USERS"], ",")) : [
  "10120", "10010", "10020", "10030", "10040",                     # food
  "20000", "21000", "23001", "23002", #"16000",                    # manufacturing
  #"13150", "25000",                                               # manufacturing, several CGE industries
  "01011", "01012", "01020", "01031", "01032", "01051", "01052",   # agriculture
  "01061", "01062", "01070", "01080", "02000", "03000",            # agriculture, forestry, fishing
  "36000", "37000", "38391", "38392", "38393", "38394", "38395",   # water, sewage and waste
  "41430", "45000", "46000", "47000",                              # construction, trade
  "68203", # "71000", "64000"                                      # finance, real estate, services
]
const service_purposes = ["process_normal", "in_ETS", "heating", "transport", "process_special"]
const included_service_users = [(d, es) for d in included_users for es in service_purposes]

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
const minimum_potential = 1e-4                          # Technologies whose potential stays below this share are left out.
const minimum_service_demand = 0.01                     # Service users whose demand stays below this (PJ) are left out.

# Electricity in the source, and the price it takes where a service user has none.
const source_electricity = "Electricity"
const electricity_price_fallback = ("heating", "71000")
# Energy without prices in the source takes the price of another energy. The source gives heat pumps'
# heat delivered, not the electricity they use, so the electricity price overstates their energy cost.
const energy_price_proxy = Dict(
  "Heat pumps" => "Electricity",
  "Wood waste" => "Firewood and woodchips",
  "Waste oil" => "Other oil products",
)

# The source is in billion DKK and the model in million EUR.
const dkk_per_eur = 7.46
const money_unit = 1000 / dkk_per_eur

# ============================================================================
# Link to the CGE model
# ============================================================================
# The CGE industry of each user follows from its NACE division (EnergyTechnologyLink.jl).

# CGE product of each energy. Each energy in the source is here or in source_price_energy.
const linked_product = Dict(
  :electricity => [:D_P26],
  :natural_gas_incl_biongas => [:D_P13, :D_P10],
  :biogas => [:D_P25],
  :district_heat => [:D_P27],
  :coal_and_coke => [:B_P09, :C19_P11],
  :crude_oil => [:B_P12],
  :natural_gas_extraction => [:B_P13],
  :gasoline_for_transport => [:C19_P14],
  :jet_petroleum => [:C19_P15],
  :diesel_for_transport => [:C19_P17],
  :other_oil_products => [:C19_P19, :C19_P18],
  :refinery_gas => [:C19_P20],
  :semi_refin_oil => [:C19_P21],
  :liquid_biofuels => [:C19_P24],
)

# Energy without a CGE fuel product. It keeps its source price.
const source_price_energy = Set([
  :heat_pumps,
  :renewable_energy,
  :firewood_and_woodchips,
  :wood_pellets,
  :wood_waste,
  :straw_for_energy_purposes,
  :waste,
  :waste_oil,
  :captured_co2,
  :bunkering_of_danish_operated_planes_on_foreign_territory,
  :bunkering_of_danish_operated_trucks_on_foreign_territory,
  :bunkering_of_danish_operated_vessels_on_foreign_territory,
])

# CGE capital type of the machinery in the energy technologies.
const linked_capital = :equipment

end # module