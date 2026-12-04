// tb/uvm/sbus_seq_item.svh : bus transaction + sparse memory model shared by responder and scoreboard

class sbus_item extends uvm_sequence_item;
  rand bit          we;
  rand bit [31:0]   addr;
  rand bit [31:0]   wdata;
  rand bit [3:0]    wstrb;
  rand int unsigned idle_cycles;   // bus idle cycles before this item is driven

  // filled in by driver / monitor
  bit [31:0]   rdata;
  bit          err;
  bit          xfault;
  int unsigned latency;            // cycles between request and ready

  constraint c_align { addr[1:0] == 2'b00; }
  constraint c_strb  { we  -> (wstrb != 4'h0);
                       !we -> (wstrb == 4'h0); }
  constraint c_idle  { idle_cycles inside {[0:2]}; }

  `uvm_object_utils(sbus_item)

  function new(string name = "sbus_item");
    super.new(name);
  endfunction

  virtual function string convert2string();
    return $sformatf("%s addr=%08h wdata=%08h wstrb=%h | rdata=%08h err=%0b xfault=%0b lat=%0d",
                     we ? "WR" : "RD", addr, wdata, wstrb, rdata, err, xfault, latency);
  endfunction
endclass


// Sparse word-addressed memory. The responder serves bus accesses from it, sequences
// build page tables in it (backdoor), and the scoreboard's walker reads it.
class sbus_mem_store extends uvm_object;
  bit [31:0]   mem [bit [29:0]];
  int unsigned size_words = 16384;       // 64 KiB: anything above gets a bus error

  `uvm_object_utils(sbus_mem_store)

  function new(string name = "sbus_mem_store");
    super.new(name);
  endfunction

  function bit in_range(bit [31:0] byte_addr);
    return (byte_addr[31:2] < size_words);
  endfunction

  function bit [31:0] read_word(bit [31:0] byte_addr);
    bit [29:0] idx;
    idx = byte_addr[31:2];
    if (mem.exists(idx)) return mem[idx];
    return 32'h0;
  endfunction

  function void write_word(bit [31:0] byte_addr, bit [31:0] data, bit [3:0] strb = 4'hF);
    bit [29:0] idx;
    bit [31:0] cur;
    idx = byte_addr[31:2];
    cur = read_word(byte_addr);
    for (int i = 0; i < 4; i++)
      if (strb[i]) cur[8*i +: 8] = data[8*i +: 8];
    mem[idx] = cur;
  endfunction

  function void clear_words(bit [31:0] byte_addr, int unsigned words);
    bit [29:0] idx;
    for (int unsigned i = 0; i < words; i++) begin
      idx = byte_addr[31:2] + i;
      if (mem.exists(idx)) mem.delete(idx);
    end
  endfunction
endclass
