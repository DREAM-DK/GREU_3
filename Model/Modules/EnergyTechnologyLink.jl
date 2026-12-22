# Link the energy technology model to the CGE model, purpose by purpose.
# Service demand follows the industry's purpose leaf. Energy prices follow the CGE purchaser price, split
# into the price before tax and the tax wedge, and the machine price follows the CGE investment price.
# Fuel use in PJ becomes CGE quantities at the data's value per PJ of the industry's purchases for the purpose.
# The industry buys each fuel product for a purpose as the energy services use it, plus a gap from the
# base-year data that is phased out over five years. The purpose leaf includes the machine cost of its
# services, and the industry invests in the machines on top of its other investment.
# A user's CGE industry follows from its NACE division. The fuel mapping is in EnergyTechnologySettings.jl.
# An energy with several CGE products is split over them by the industry's base-year purchases for the purpose.
module EnergyTechnologyLink

using SquareModels
using CSV, DataFrames
import ..EnergyTechnologySettings: energy_technology_data_dir, included_service_users, linked_capital, linked_product, minimum_service_demand, source_price_energy
import ..EnergyTechnology: energy, energy_es_e_d, pEBase_es_e_d, pEMarg_es_e_d, pTK_d, qES_es_d, qESE_es_e_d, service, service_es_d, tqE_es_e_d, user, vESK_es_d
import ..InputOutputSettings: industry_of_code, origin, product
import ..InputOutput: industry, pMarginBundle_u, pPurchaserUse_p_u, pSupply_p_o, rMarginRate, rOriginShare
import ..Intermediates: pM_m_i, qM_m_i, qM_p_m_i, rIntermediateProductShare
import ..Production: intermediate_m_i, intermediate_product_m_i, intermediate_product_split_file, pProd, qM_p_m_i_data, qProd
import ..DataUtils: read_cells
import ..ProductionSettings: energy_type
import ..Capital: pI_k, qI_k_i, qK_k_i, rKDepr_k_i
import ..EnergyTechnology
import ..GrowthInflationAdjustment: GrowthAdjusted, fq
import ..model
import ..Time: t, t1, T, tBase
import ..Tags: ForecastConstant, Override
import ..@block

# ============================================================================
# Indices
# ============================================================================
# CGE industry of each user, from the user code (i10120 has code 10120).
function cge_industry(d)
  i = industry_of_code(string(d)[2:end])
  @assert !isnothing(i) "$d is not an industry. Households and other users need their own link."
  return i
end
const linked_industry = Dict(d => cge_industry(d) for d in user)

@assert energy ⊆ union(keys(linked_product), source_price_energy) "Add $(setdiff(energy, keys(linked_product), source_price_energy)) to linked_product or source_price_energy in EnergyTechnologySettings.jl"
@assert all(es in energy_type for (es,_) in service_es_d) "Energy services without a CGE purpose: $(setdiff(Set(first.(service_es_d)), energy_type))"

# Energy inputs with a CGE product. The others keep their data price.
const linked_es_e_d = Set((es,e,d) for (es,e,d) in energy_es_e_d if haskey(linked_product, e))

# Purposes of each CGE industry with energy services, and the fuel products the industry buys for them.
const linked_m_i = Set((es, linked_industry[d]) for (es,d) in service_es_d)
@assert linked_m_i ⊆ intermediate_m_i "The industry buys no energy for these purposes: $(setdiff(linked_m_i, intermediate_m_i))"
const linked_cge_industry = sort(unique(last.(linked_m_i)))
const linked_p_m_i = Set((p,m,i) for (p,m,i) in intermediate_product_m_i if (m,i) in linked_m_i)

# Share of each CGE product of an energy, by the industry's base-year purchases for the purpose. Where the
# industry buys none of the products for the purpose, the first product takes it all (a zero cell in the data).
const base_purchase = Dict((p,m,i) => value for ((p,m,i,_), value) in qM_p_m_i_data)
function base_share(p, e, m, i)
  products = [q for q in linked_product[e] if (q,m,i) in linked_p_m_i]
  p in products || return 0.0
  total = sum(get(base_purchase, (q,m,i), 0.0) for q in products)
  return total > 0 ? get(base_purchase, (p,m,i), 0.0) / total : Float64(p == first(products))
end
const linked_es_e_i = Set((es, e, linked_industry[d]) for (es,e,d) in linked_es_e_d)
const product_share = Dict(
  (p,e,m,i) => base_share(p, e, m, i)
  for (m,e,i) in linked_es_e_i for p in linked_product[e] if base_share(p, e, m, i) > 0
)
products_of(e, m, i) = [p for p in linked_product[e] if haskey(product_share, (p,e,m,i))]
@assert all(!isempty(products_of(e, m, i)) for (m,e,i) in linked_es_e_i) "The energy services use energy whose products their industry does not buy for the purpose: $([(m,e,i) for (m,e,i) in linked_es_e_i if isempty(products_of(e, m, i))])"
const service_product_p_m_i = Set((p, m, i) for (m,e,i) in linked_es_e_i for p in products_of(e, m, i))

# CGE quantity per PJ of an energy for a purpose: the industry's base-year purchases of its products over
# their PJ in DST's energy accounts. Where the purpose has none (a zero cell), the industry's purchases of the
# energy for all purposes are used, and where the industry has none either, the energy price per PJ.
const base_pj = Dict((p,m,i) => value for ((p,m,i,_), value) in read_cells(intermediate_product_split_file, "qEpj_p_m_i"))
function data_value_per_pj(e, purposes, i)
  cells = [(p,m,i) for m in purposes for p in linked_product[e] if (p,m,i) in linked_p_m_i]
  pj = sum((get(base_pj, c, 0.0) for c in cells); init = 0.0)
  value = sum((get(base_purchase, c, 0.0) for c in cells); init = 0.0)
  return pj > 0 && value > 0 ? value / pj : nothing
end
const value_per_pj = Dict{Tuple{Symbol,Symbol,Symbol},Float64}()
for (m,e,i) in linked_es_e_i
  v = something(data_value_per_pj(e, [m], i), data_value_per_pj(e, energy_type, i), Some(nothing))
  isnothing(v) || (value_per_pj[(e,m,i)] = v)
end

# Machine cost of an industry's energy services, for one purpose and in total.
machine_cost(m, i, t) = sum(vESK_es_d[es,d,t] for (es,d) in service_es_d if es == m && linked_industry[d] == i)
machine_cost(i, t) = sum(vESK_es_d[es,d,t] for (es,d) in service_es_d if linked_industry[d] == i)

# Purposes of a CGE industry where all users with service demand in the source data are included.
# Users whose demand stays below minimum_service_demand are left out of the data, so they do not count.
const source_service_users = let df = CSV.read(joinpath(energy_technology_data_dir, "qES.csv"), DataFrame; types = String)
  value = [v == "Eps" ? 0.0 : parse(Float64, v) for v in df.Val]
  Set(zip(df.d[value .>= minimum_service_demand], df.es[value .>= minimum_service_demand]))
end
const covered_m_i = Set((m, i) for (m, i) in linked_m_i if all(
  (d, es) in included_service_users for (d, es) in source_service_users
  if Symbol(lowercase(es)) == m && industry_of_code(d) == i))

# Cells where the data have no purchases. The gap there is a difference between the data sources, not
# users left out, so it is always phased out.
const zero_data_p_m_i = Set((p,m,i) for (p,m,i) in linked_p_m_i if get(base_purchase, (p,m,i), 0.0) == 0)

# Share of the base-year gap that is left in a later year. Where the energy technologies cover the whole
# purpose, or the data have no purchases, it is gone after five years. Elsewhere it stays, as the gap
# holds the users not included.
gap_phase(p, m, i, t) = ((m, i) in covered_m_i || (p,m,i) in zero_data_p_m_i) ? max(0.0, 1 - 0.2 * (t - t1)) : 1.0

# CGE purchaser price before product taxes and VAT: supply price plus trade margins, by origin.
function price_before_tax(p, u, t)
  margin = (p,u,t) in keys(rMarginRate) ? rMarginRate[p,u,t] * pMarginBundle_u[u,t] : 0.0
  return sum(rOriginShare[p,u,o,t] * (pSupply_p_o[p,o,t] + margin) for o in origin if (p,u,o,t) in keys(rOriginShare))
end

# CGE purchaser price of an energy for a purpose, before tax and in total, weighted over its products.
energy_price_before_tax(e, m, i, t) = sum(product_share[p,e,m,i] * price_before_tax(p, i, t) for p in products_of(e, m, i))
energy_purchaser_price(e, m, i, t) = sum(product_share[p,e,m,i] * pPurchaserUse_p_u[p,i,t] for p in products_of(e, m, i))

# ============================================================================
# Variables
# ============================================================================
const EnergyTechnologyLinkTag = Tag(:EnergyTechnologyLink)

@variables model :: EnergyTechnologyLinkTag begin
  qES2qProd_es_d[es=service, d=user, t=t; (es,d) in service_es_d] :: ForecastConstant,
    "Energy service demand per unit of the purpose leaf of the linked CGE industry."
  pE2pPurchaser_es_e_d[es=service, e=energy, d=user, t=t; (es,e,d) in linked_es_e_d] :: ForecastConstant,
    "Energy price per PJ per unit of the CGE purchaser price of the linked product."
  pTK2pI_d[d=user, t=t] :: ForecastConstant, "Machine price per unit of the CGE investment price of the linked capital type."
  uFuel_m_i[m=energy_type, i=linked_cge_industry, t=t; (m,i) in linked_m_i] :: ForecastConstant,
    "Fuel input per unit of the purpose leaf."
end

@variables model :: (EnergyTechnologyLinkTag, GrowthAdjusted) begin
  qIEnergyTech_k_i[k=[linked_capital], i=linked_cge_industry, t=t],
    "Investment in the machines of the energy technologies: their machine cost at the CGE investment price."
  qMEnergyTech_p_m_i[p=product, m=energy_type, i=linked_cge_industry, t=t; (p,m,i) in service_product_p_m_i],
    "Fuel use of the energy services by product and purpose, at base-year purchaser prices."
  jqM_p_m_i[p=product, m=energy_type, i=linked_cge_industry, t=t; (p,m,i) in linked_p_m_i],
    "Purchases beyond the fuel use of the energy services, by product and purpose. Phased out after the base year."
end

# Fuel use of the energy services in product p for purpose m (zero for products they do not use).
service_input(p, m, i, t) = (p,m,i) in service_product_p_m_i ? qMEnergyTech_p_m_i[p,m,i,t] : 0.0

# ============================================================================
# Assign data
# ============================================================================
function assign_data!(db)
  # Base-year solution of the energy technology model, solved on its own from the data. The links
  # use it as data in the base year, so the CGE calibration does not solve the model at the same time.
  base = copy(db)
  EnergyTechnology.set_starting_values!(base)
  for (es,d) in service_es_d
    db[vESK_es_d[es,d,tBase]] = base[vESK_es_d[es,d,tBase]]
  end
  for (es,e,d) in energy_es_e_d
    db[qESE_es_e_d[es,e,d,tBase]] = base[qESE_es_e_d[es,e,d,tBase]]
  end

  # The price data include taxes. For linked energy they set the marginal price in the base
  # year, and the link splits it into price before tax and tax as in the CGE model.
  for (es,e,d) in linked_es_e_d
    db[pEMarg_es_e_d[es,e,d,tBase]] = db[pEBase_es_e_d[es,e,d,tBase]] + db[tqE_es_e_d[es,e,d,tBase]]
    db[pEBase_es_e_d[es,e,d,tBase]] = nothing
    db[tqE_es_e_d[es,e,d,tBase]] = nothing
  end
  return nothing
end

# ============================================================================
# Residual tolerances
# ============================================================================
# The base-year solution uses this year's running costs only, while the model also discounts
# the running costs of later years. The gap in the base year is about 0.03% of machine cost;
# fuels on the steep part of the technology choice move up to about 0.5%.
function set_residual_tolerances!(tolerances, rtolerances)
  for (es,d) in service_es_d
    rtolerances[vESK_es_d[es,d,tBase]] = 2e-2
  end
  for (es,e,d) in energy_es_e_d
    rtolerances[qESE_es_e_d[es,e,d,tBase]] = 1e-2
    tolerances[qESE_es_e_d[es,e,d,tBase]] = 1e-2
  end
  return nothing
end

# ============================================================================
# Starting values
# ============================================================================
function set_starting_values!(start_values)
  set_missing!(var, value) = isnothing(start_values[var]) && (start_values[var] = value)
  for i in linked_cge_industry, year in t
    set_missing!(qIEnergyTech_k_i[linked_capital,i,year], 0.0)
  end
  for (p,m,i) in service_product_p_m_i, year in t
    set_missing!(qMEnergyTech_p_m_i[p,m,i,year], 0.0)
  end
  for (p,m,i) in linked_p_m_i, year in t
    set_missing!(jqM_p_m_i[p,m,i,year], something(start_values[qM_p_m_i[p,m,i,year]], 0.0))
  end
  return nothing
end

# ============================================================================
# Equations
# ============================================================================
function define_equations()
  return @block model begin
    qES_es_d[es=service, d=user, t=t1:T; (es,d) in service_es_d],
    qES_es_d[es,d,t] == qES2qProd_es_d[es,d,t] * qProd[es,linked_industry[d],t]

    # Energy price before tax and tax per PJ, split as the CGE purchaser price of the linked products.
    pEBase_es_e_d[es=service, e=energy, d=user, t=t1:T; (es,e,d) in linked_es_e_d],
    pEBase_es_e_d[es,e,d,t] ==
      pE2pPurchaser_es_e_d[es,e,d,t] * energy_price_before_tax(e, es, linked_industry[d], t)

    tqE_es_e_d[es=service, e=energy, d=user, t=t1:T; (es,e,d) in linked_es_e_d],
    tqE_es_e_d[es,e,d,t] == pE2pPurchaser_es_e_d[es,e,d,t] * (
      energy_purchaser_price(e, es, linked_industry[d], t) - energy_price_before_tax(e, es, linked_industry[d], t))

    pTK_d[d=user, t=t1:T],
    pTK_d[d,t] == pTK2pI_d[d,t] * pI_k[linked_capital,t]

    # Fuel use of the energy services as CGE products, by purpose, at the data's value per PJ.
    qMEnergyTech_p_m_i[p=product, m=energy_type, i=linked_cge_industry, t=t1:T; (p,m,i) in service_product_p_m_i],
    qMEnergyTech_p_m_i[p,m,i,t] == sum(
      qESE_es_e_d[es,e,d,t] * get(value_per_pj, (e,m,i), pE2pPurchaser_es_e_d[es,e,d,t]) * product_share[p,e,m,i]
      for (es,e,d) in linked_es_e_d if es == m && linked_industry[d] == i && haskey(product_share, (p,e,m,i)))

    # Fuel input of a purpose per unit of its leaf. Replaces the equation in Intermediates.
    qM_m_i[m=energy_type, i=industry, t=t1:T; (m,i) in linked_m_i] :: Override,
    qM_m_i[m,i,t] == uFuel_m_i[m,i,t] * qProd[m,i,t]

    # The industry buys each fuel product for a purpose as the energy services use it, plus the gap.
    # Replaces the CES shares in EnergyMarkets. Not in the base year, where the data set the shares.
    rIntermediateProductShare[p=product, m=energy_type, i=industry, t=t1:T; (p,m,i) in linked_p_m_i && t != tBase] :: Override,
    rIntermediateProductShare[p,m,i,t] * qM_m_i[m,i,t] == service_input(p, m, i, t) + jqM_p_m_i[p,m,i,t]

    # Purpose leaf in production: fuel purchases plus the machine cost of its energy services.
    # Replaces the equation in Intermediates.
    pProd[m=energy_type, i=industry, t=t1:T; (m,i) in linked_m_i] :: Override,
    pProd[m,i,t] * qProd[m,i,t] == pM_m_i[m,i,t] * qM_m_i[m,i,t] + machine_cost(m, i, t)

    # Investment in the machines of the energy services: their machine cost at the investment price.
    qIEnergyTech_k_i[k=[linked_capital], i=linked_cge_industry, t=t1:T],
    qIEnergyTech_k_i[k,i,t] * pI_k[k,t] == machine_cost(i, t)

    # The industry invests in the machines on top of the investment that builds its capital stock.
    # Replaces the capital accumulation in Capital for this industry.
    qI_k_i[k=[linked_capital], i=linked_cge_industry, t=t1:T] :: Override,
    qI_k_i[k,i,t] == qK_k_i[k,i,t] - (1 - rKDepr_k_i[k,i,t]) * qK_k_i[k,i,t-1]/fq + qIEnergyTech_k_i[k,i,t]

    @test_constraint("The industry's purchases of each fuel product for a purpose stay positive")
    qM_p_m_i[p=product, m=energy_type, i=industry, t=t1:T; (p,m,i) in linked_p_m_i], qM_p_m_i[p,m,i,t] >= -1e-9
  end
end

# ============================================================================
# Calibration
# ============================================================================
# The data set the base-year levels. The ratios then stay constant, so the linked variables grow with
# their CGE counterparts, and the gap between data and energy services is phased out.
function define_calibration(base=define_equations())
  block = copy(base)
  @endo_exo_swap! block begin
    qES2qProd_es_d[es=service, d=user, t=t1; (es,d) in service_es_d],
      qES_es_d[es=service, d=user, t=t1; (es,d) in service_es_d]
    pTK2pI_d[d=user, t=t1], pTK_d[d=user, t=t1]
  end
  # Same swaps as in Intermediates and Capital, so the overrides replace their equations in t1 too.
  for (m, i) in linked_m_i
    @endo_exo_swap! block begin
      qProd[m,i,t1], qM_m_i[m,i,t1]
    end
  end
  # In the base year the data set investment, so the depreciation rate makes room for the machines.
  @endo_exo_swap! block begin
    rKDepr_k_i[k=[linked_capital], i=linked_cge_industry, t=t1], qI_k_i[k=[linked_capital], i=linked_cge_industry, t=t1]
  end
  return block + @block model begin
    # The price data set the energy price per unit of the CGE purchaser price in the base year.
    pE2pPurchaser_es_e_d[es=service, e=energy, d=user, t=t1; (es,e,d) in linked_es_e_d],
    pEMarg_es_e_d[es,e,d,t] == pE2pPurchaser_es_e_d[es,e,d,t] * energy_purchaser_price(e, es, linked_industry[d], t)

    # The leaf price is 1 in the base year, as for all leaves, so the leaf equals fuel purchases plus
    # machine cost. That sets the fuel input per unit of the leaf.
    uFuel_m_i[m=energy_type, i=linked_cge_industry, t=t1; (m,i) in linked_m_i],
    uFuel_m_i[m,i,t] * (pM_m_i[m,i,t] * qM_m_i[m,i,t] + machine_cost(m, i, t)) == qM_m_i[m,i,t]

    # The data set the purchases in the base year, so the gap is what the energy services do not use.
    jqM_p_m_i[p=product, m=energy_type, i=linked_cge_industry, t=t1; (p,m,i) in linked_p_m_i],
    rIntermediateProductShare[p,m,i,t] * qM_m_i[m,i,t] == service_input(p, m, i, t) + jqM_p_m_i[p,m,i,t]

    # The gap is phased out over five years where the energy technologies cover the whole purpose.
    jqM_p_m_i[p=product, m=energy_type, i=linked_cge_industry, t=(t1+1):T; (p,m,i) in linked_p_m_i],
    jqM_p_m_i[p,m,i,t] == gap_phase(p, m, i, t) * jqM_p_m_i[p,m,i,t1]
  end
end

end # module