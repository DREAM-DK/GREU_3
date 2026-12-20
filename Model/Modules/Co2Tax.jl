# Split gross product taxes into a CO2 tax and all other product taxes.
# The CO2 tax is a rate per kt of fossil CO2 times the energy a buyer gets in a product
# times the CO2 per PJ of that energy. It makes the product tax rate in Taxes endogenous.
# Split rates, not values: purchaser use is near zero in some cells, so a rate set from a
# value would give a weak pivot. CO2 tax with no fossil CO2 at the buyer stays in other taxes.
module Co2Tax

using SquareModels
import ..DataUtils: index_tuple, read_cells
import ..EmissionsSettings: fossil_co2
import ..Emissions: fuel_g_e_d, uEmmE_g_e_d
import ..EnergyIOLink: buyer_account, buyer_e_p_u, qEpj2qPurchaserUse_e_p_u
import ..GrowthInflationAdjustment: GrowthAdjusted, InflationAdjusted
import ..InputOutput: origin, product, product_tax_p_u_t, qPurchaserUse_p_u_o, use
import ..InputOutputSettings: energy_split_data_dir
import ..Settings: calibration_year, first_data_year, split_energy_products
import ..Taxes: tProduct_p_u_o, vtProduct_p_u_o
import ..model
import ..Time: t, t1, T
import ..Tags: ForecastConstant, ForecastZero

# ============================================================================
# Read data
# ============================================================================
@assert split_energy_products "The CO2 tax needs split_energy_products = true in Settings.jl"
const vtCO2_p_u_data = read_cells(joinpath(energy_split_data_dir, "input_output_co2_tax.csv"), "vtCO2_p_u")

# ============================================================================
# Indices
# ============================================================================
const co2 = Symbol(fossil_co2)

# Energy in a product with fossil CO2 at the buyer and a product tax cell in the calibration year.
# A cell can have a CO2 tax of zero in the data; a shock can still tax it.
const co2_tax_e_p_u = Set(
  (e,p,u) for (e,p,u) in buyer_e_p_u
  if (co2,e,buyer_account(u)) in fuel_g_e_d && (p,u,calibration_year) in product_tax_p_u_t
)
const co2_tax_energy = Dict((p,u) => [e for (e,q,v) in co2_tax_e_p_u if (q,v) == (p,u)] for (_,p,u) in co2_tax_e_p_u)
const co2_tax_p_u = keys(co2_tax_energy)

@assert all(
  (p,u) in co2_tax_p_u for (p,u,t) in keys(vtCO2_p_u_data)
  if t == calibration_year && any((co2,e,buyer_account(u)) in fuel_g_e_d for (e,q,v) in buyer_e_p_u if (q,v) == (p,u))
) "each CO2 tax on energy with fossil CO2 needs a product tax cell"

# ============================================================================
# Variables
# ============================================================================
const Co2TaxTag = Tag(:Co2Tax)

@variables model :: Co2TaxTag begin
  tCO2_p_u[p=product, u=use, t=t; (p,u) in co2_tax_p_u] :: ForecastConstant, "CO2 tax per kt of fossil CO2 by product and use (mio. EUR per kt)."
  tCO2_p_u_o[(p,u,o,t)=tProduct_p_u_o] :: ForecastZero, "CO2 tax per unit by product, use, and origin."
  tProduct_xCO2_p_u_o[(p,u,o,t)=tProduct_p_u_o] :: ForecastConstant, "Gross product tax per unit other than the CO2 tax by origin."
end

@variables model :: (Co2TaxTag, GrowthAdjusted, InflationAdjusted) begin
  vtCO2_p_u[(p,u,t)=tCO2_p_u], "CO2 tax by product and use."
  vtCO2_p_u_o[(p,u,o,t)=tProduct_p_u_o], "CO2 tax by product, use, and origin."
  vtProduct_xCO2_p_u_o[(p,u,o,t)=tProduct_p_u_o], "Gross product taxes other than the CO2 tax by product, use, and origin."
end

# ============================================================================
# Assign data
# ============================================================================
function assign_data!(db)
  # The source leaves out a CO2 tax of zero.
  reported(p, u, t) = first_data_year <= t <= calibration_year ? get(vtCO2_p_u_data, (p,u,t), 0.0) : nothing
  db[vtCO2_p_u] .= [reported(index_tuple(key)...) for key in keys(vtCO2_p_u)]
  return nothing
end

# ============================================================================
# Equations
# ============================================================================
function define_equations()
  return @block model begin
    tProduct_p_u_o[p=product, u=use, o=origin, t=t1:T],
    tProduct_p_u_o[p,u,o,t] == tCO2_p_u_o[p,u,o,t] + tProduct_xCO2_p_u_o[p,u,o,t]

    # One rate per unit for both origins, as PJ follow the buyer's demand for both origins.
    tCO2_p_u_o[p=product, u=use, o=origin, t=t1:T; (p,u) in co2_tax_p_u],
    tCO2_p_u_o[p,u,o,t] == tCO2_p_u[p,u,t] *
      ∑(uEmmE_g_e_d[co2,e,buyer_account(u),t] * qEpj2qPurchaserUse_e_p_u[e,p,u,t] for e in co2_tax_energy[(p,u)])

    vtCO2_p_u_o[p=product, u=use, o=origin, t=t1:T],
    vtCO2_p_u_o[p,u,o,t] == tCO2_p_u_o[p,u,o,t] * qPurchaserUse_p_u_o[p,u,o,t]
    vtProduct_xCO2_p_u_o[p=product, u=use, o=origin, t=t1:T],
    vtProduct_xCO2_p_u_o[p,u,o,t] == tProduct_xCO2_p_u_o[p,u,o,t] * qPurchaserUse_p_u_o[p,u,o,t]

    vtCO2_p_u[p=product, u=use, t=t1:T], vtCO2_p_u[p,u,t] == ∑(vtCO2_p_u_o[p,u,o,t] for o in origin)

    @test_constraint("Product taxes sum over the CO2 tax and other taxes"; atol=1e-6, rtol=1e-8)
    vtProduct_p_u_o[p=product, u=use, o=origin, t=t1:T],
    vtProduct_p_u_o[p,u,o,t] == vtCO2_p_u_o[p,u,o,t] + vtProduct_xCO2_p_u_o[p,u,o,t]
  end
end

# ============================================================================
# Calibration
# ============================================================================
# The CO2 tax in the data sets the CO2 rate. Taxes makes tProduct_p_u_o endogenous in t1,
# so this module's t1 rows set the other rate.
function define_calibration(base=define_equations())
  block = copy(base)
  @endo_exo_swap! block begin
    tCO2_p_u[:,:,t1], vtCO2_p_u[:,:,t1]
    tProduct_xCO2_p_u_o[:,:,:,t1], tProduct_p_u_o[:,:,:,t1]
  end
  return block
end

end # module
