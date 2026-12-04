// tb/uvm/sbus_agent.svh : driver, slave responder, monitor and agents for the sbus protocol
//
// Protocol timing used throughout: a transfer completes at the clock edge where the
// sampled `ready` is 1 while `req` is high. Clocking blocks sample just before the edge.

typedef uvm_sequencer #(sbus_item) sbus_sequencer;

// -------------------------------------------------------------------------------------
class sbus_master_driver extends uvm_driver #(sbus_item);
  `uvm_component_utils(sbus_master_driver)

  virtual sbus_if vif;
  int unsigned    timeout_cycles = 5000;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual sbus_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", {"no virtual interface set for ", get_full_name()})
  endfunction

  task run_phase(uvm_phase phase);
    vif.req   = 1'b0;
    vif.we    = 1'b0;
    vif.addr  = '0;
    vif.wdata = '0;
    vif.wstrb = '0;
    while (vif.rst_n !== 1'b1) @(vif.mst_cb);
    @(vif.mst_cb);
    forever begin
      seq_item_port.get_next_item(req);
      drive_item(req);
      seq_item_port.item_done();
    end
  endtask

  task drive_item(sbus_item t);
    int unsigned cycles;
    repeat (t.idle_cycles) @(vif.mst_cb);
    vif.mst_cb.req   <= 1'b1;
    vif.mst_cb.we    <= t.we;
    vif.mst_cb.addr  <= t.addr;
    vif.mst_cb.wdata <= t.wdata;
    vif.mst_cb.wstrb <= t.wstrb;
    cycles = 0;
    do begin
      @(vif.mst_cb);
      cycles++;
      if (cycles > timeout_cycles)
        `uvm_fatal("TIMEOUT", $sformatf("no ready after %0d cycles: %s", cycles, t.convert2string()))
    end while (vif.mst_cb.ready !== 1'b1);
    t.rdata   = vif.mst_cb.rdata;
    t.err     = vif.mst_cb.err;
    t.xfault  = vif.mst_cb.xfault;
    t.latency = cycles - 1;
    vif.mst_cb.req   <= 1'b0;
    vif.mst_cb.we    <= 1'b0;
    vif.mst_cb.wstrb <= 4'h0;
  endtask
endclass

// -------------------------------------------------------------------------------------
// Bus slave: random latency, serves reads/writes from the shared store,
// bus error outside the store's range.
class sbus_slave_responder extends uvm_component;
  `uvm_component_utils(sbus_slave_responder)

  virtual sbus_if vif;
  sbus_mem_store  store;
  int unsigned    max_latency = 3;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual sbus_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", {"no virtual interface set for ", get_full_name()})
  endfunction

  task run_phase(uvm_phase phase);
    bit          c_we;
    bit [31:0]   c_addr, c_wdata;
    bit [3:0]    c_wstrb;
    int unsigned lat;

    if (store == null) `uvm_fatal("NOSTORE", "responder has no memory store")
    vif.rdata  = '0;
    vif.ready  = 1'b0;
    vif.err    = 1'b0;
    vif.xfault = 1'b0;

    forever begin
      @(vif.slv_cb);
      if (vif.rst_n === 1'b1 && vif.slv_cb.req === 1'b1) begin
        c_we    = vif.slv_cb.we;
        c_addr  = vif.slv_cb.addr;
        c_wdata = vif.slv_cb.wdata;
        c_wstrb = vif.slv_cb.wstrb;
        lat     = $urandom_range(0, max_latency);
        repeat (lat) @(vif.slv_cb);

        if (!store.in_range(c_addr)) begin
          vif.slv_cb.err   <= 1'b1;
          vif.slv_cb.rdata <= 32'h0;
        end else begin
          vif.slv_cb.err   <= 1'b0;
          vif.slv_cb.rdata <= store.read_word(c_addr);      // read-before-write
          if (c_we) store.write_word(c_addr, c_wdata, c_wstrb);
        end
        vif.slv_cb.ready <= 1'b1;

        @(vif.slv_cb);                    // the master completes at this edge
        vif.slv_cb.ready <= 1'b0;
        vif.slv_cb.err   <= 1'b0;
        vif.slv_cb.rdata <= 32'h0;
      end
    end
  endtask
endclass

// -------------------------------------------------------------------------------------
class sbus_monitor extends uvm_monitor;
  `uvm_component_utils(sbus_monitor)

  virtual sbus_if vif;
  uvm_analysis_port #(sbus_item) ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    ap = new("ap", this);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual sbus_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", {"no virtual interface set for ", get_full_name()})
  endfunction

  task run_phase(uvm_phase phase);
    sbus_item    t;
    int unsigned waited;
    waited = 0;
    forever begin
      @(vif.mon_cb);
      if (vif.rst_n !== 1'b1) begin
        waited = 0;
      end else if (vif.mon_cb.req === 1'b1) begin
        if (vif.mon_cb.ready === 1'b1) begin
          t = sbus_item::type_id::create("mon_item");
          t.we      = vif.mon_cb.we;
          t.addr    = vif.mon_cb.addr;
          t.wdata   = vif.mon_cb.wdata;
          t.wstrb   = vif.mon_cb.wstrb;
          t.rdata   = vif.mon_cb.rdata;
          t.err     = vif.mon_cb.err;
          t.xfault  = vif.mon_cb.xfault;
          t.latency = waited;
          ap.write(t);
          waited = 0;
        end else begin
          waited++;
        end
      end else begin
        waited = 0;
      end
    end
  endtask
endclass

// -------------------------------------------------------------------------------------
class sbus_master_agent extends uvm_agent;
  `uvm_component_utils(sbus_master_agent)

  sbus_sequencer     seqr;
  sbus_master_driver drv;
  sbus_monitor       mon;
  uvm_analysis_port #(sbus_item) ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon  = sbus_monitor::type_id::create("mon", this);
    seqr = sbus_sequencer::type_id::create("seqr", this);
    drv  = sbus_master_driver::type_id::create("drv", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(seqr.seq_item_export);
    ap = mon.ap;
  endfunction
endclass

class sbus_slave_agent extends uvm_agent;
  `uvm_component_utils(sbus_slave_agent)

  sbus_slave_responder rsp;
  sbus_monitor         mon;
  uvm_analysis_port #(sbus_item) ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = sbus_monitor::type_id::create("mon", this);
    rsp = sbus_slave_responder::type_id::create("rsp", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    ap = mon.ap;
  endfunction
endclass
