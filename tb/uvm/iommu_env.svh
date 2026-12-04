// tb/uvm/iommu_env.svh : environment
class iommu_env extends uvm_env;
  `uvm_component_utils(iommu_env)

  sbus_master_agent reg_agent;     // IOMMU register port
  sbus_master_agent up_agent;      // virtual-address side (stands in for the DMA)
  sbus_slave_agent  dn_agent;      // physical side: memory responder
  iommu_scoreboard  sb;
  sbus_mem_store    store;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    reg_agent = sbus_master_agent::type_id::create("reg_agent", this);
    up_agent  = sbus_master_agent::type_id::create("up_agent", this);
    dn_agent  = sbus_slave_agent::type_id::create("dn_agent", this);
    sb        = iommu_scoreboard::type_id::create("sb", this);
    store     = sbus_mem_store::type_id::create("store");
  endfunction

  function void connect_phase(uvm_phase phase);
    reg_agent.ap.connect(sb.reg_imp);
    up_agent.ap.connect(sb.up_imp);
    dn_agent.ap.connect(sb.dn_imp);
    dn_agent.rsp.store = store;
    sb.store           = store;
  endfunction
endclass
