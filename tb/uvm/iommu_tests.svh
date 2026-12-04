// tb/uvm/iommu_tests.svh : tests (select with +UVM_TESTNAME=<name>)

class iommu_base_test extends uvm_test;
  `uvm_component_utils(iommu_base_test)

  iommu_env env;

  function new(string name = "iommu_base_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    env = iommu_env::type_id::create("env", this);
  endfunction

  function void hook_up(iommu_base_vseq s);
    s.reg_sqr = env.reg_agent.seqr;
    s.up_sqr  = env.up_agent.seqr;
    s.store   = env.store;
  endfunction

  virtual task run_body();
  endtask

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    run_body();
    #500ns;                                   // let the scoreboard drain
    phase.drop_objection(this);
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server svr;
    super.report_phase(phase);
    svr = uvm_report_server::get_server();
    if (svr.get_severity_count(UVM_ERROR) + svr.get_severity_count(UVM_FATAL) == 0)
      `uvm_info("RESULT", "UVM_TEST PASSED", UVM_NONE)
    else
      `uvm_info("RESULT", "UVM_TEST FAILED", UVM_NONE)
  endfunction
endclass

class iommu_smoke_test extends iommu_base_test;
  `uvm_component_utils(iommu_smoke_test)
  function new(string name = "iommu_smoke_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  task run_body();
    iommu_smoke_vseq s = iommu_smoke_vseq::type_id::create("s");
    hook_up(s);
    s.start(null);
  endtask
endclass

class iommu_stale_tlb_test extends iommu_base_test;
  `uvm_component_utils(iommu_stale_tlb_test)
  function new(string name = "iommu_stale_tlb_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  task run_body();
    iommu_stale_tlb_vseq s = iommu_stale_tlb_vseq::type_id::create("s");
    hook_up(s);
    s.start(null);
  endtask
endclass

// +rounds=<n> +accesses=<n> override the length
class iommu_random_test extends iommu_base_test;
  `uvm_component_utils(iommu_random_test)
  function new(string name = "iommu_random_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  task run_body();
    iommu_random_vseq s = iommu_random_vseq::type_id::create("s");
    int v;
    hook_up(s);
    if ($value$plusargs("rounds=%d", v))   s.rounds   = v;
    if ($value$plusargs("accesses=%d", v)) s.accesses = v;
    s.start(null);
  endtask
endclass

// everything, back to back
class iommu_full_test extends iommu_base_test;
  `uvm_component_utils(iommu_full_test)
  function new(string name = "iommu_full_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  task run_body();
    iommu_smoke_vseq     a = iommu_smoke_vseq::type_id::create("a");
    iommu_stale_tlb_vseq b = iommu_stale_tlb_vseq::type_id::create("b");
    iommu_random_vseq    c = iommu_random_vseq::type_id::create("c");
    hook_up(a); hook_up(b); hook_up(c);
    a.start(null);
    b.start(null);
    c.start(null);
  endtask
endclass
