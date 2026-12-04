// tb/verilator/sim_main.cpp : Verilator testbench for soc_top
//
// Run-time options (plusargs):
//   +BOOTROM_INIT=<hex>   boot ROM image                      (required)
//   +SRAM_INIT=<hex>      preload SRAM (use with +boot_mode=1)
//   +boot_mode=<0..3>     0 UART load, 1 jump to SRAM, 2 selftest (default 1)
//   +uart_load=<bin>      with boot_mode 0: send LEN,DATA,CRC32 to the boot ROM over uart_rxd
//   +uart_start=<cycles>  delay before the first byte is sent   (default 20000)
//   +uart_gap=<cycles>    idle cycles between bytes             (default 600)
//   +uart_bit=<cycles>    clocks per UART bit                   (default 16)
//   +max_cycles=<n>       timeout                               (default 30000000)
//   +vcd=<file>           write a waveform
//   +trace=<file>         write the CPU retire trace ("pc insn" per instruction)
// Console text comes from the UART itself (rtl/periph/uart.sv prints with $write
// when built with -DSIM_CONSOLE). This program prints one final line:
//   [TB] RESULT=PASS|FAIL|TIMEOUT ...
// Exit code: 0 pass, 1 fail, 2 timeout, 3 usage/file error.
#include <cinttypes>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <memory>
#include <string>
#include <vector>

#include "Vsoc_top.h"
#include "verilated.h"
#include "verilated_vcd_c.h"

namespace {

std::string plus_str(VerilatedContext* ctx, const char* key, const std::string& def = "")
{
    const char* m = ctx->commandArgsPlusMatch(key);
    if (!m || !m[0]) return def;
    const char* eq = std::strchr(m, '=');
    return eq ? std::string(eq + 1) : std::string();
}

uint64_t plus_u64(VerilatedContext* ctx, const char* key, uint64_t def)
{
    std::string s = plus_str(ctx, key);
    return s.empty() ? def : std::strtoull(s.c_str(), nullptr, 0);
}

std::vector<uint8_t> read_file(const std::string& path)
{
    std::ifstream f(path, std::ios::binary);
    if (!f) {
        std::fprintf(stderr, "[TB] cannot open %s\n", path.c_str());
        std::exit(3);
    }
    return std::vector<uint8_t>((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}

uint32_t crc32_ieee(const std::vector<uint8_t>& d)
{
    uint32_t c = 0xFFFFFFFFu;
    for (uint8_t b : d) {
        c ^= b;
        for (int i = 0; i < 8; i++) c = (c >> 1) ^ (0xEDB88320u & (0u - (c & 1u)));
    }
    return ~c;
}

// 8N1 serial transmitter that drives the SoC's uart_rxd.
class UartFeeder {
public:
    void configure(std::vector<uint8_t> bytes, uint32_t bit_cycles, uint32_t start_delay, uint32_t gap)
    {
        bytes_ = std::move(bytes);
        bit_cycles_ = bit_cycles;
        gap_ = gap;
        gapcnt_ = start_delay;
    }
    uint8_t out() const
    {
        switch (st_) {
        case START: return 0;
        case DATA:  return (cur_ >> bit_) & 1u;
        default:    return 1;
        }
    }
    void advance()   // call once per clock, after the clock edge
    {
        switch (st_) {
        case GAP:
            if (idx_ < bytes_.size()) {
                if (gapcnt_) { gapcnt_--; }
                else { cur_ = bytes_[idx_++]; st_ = START; cnt_ = bit_cycles_; }
            }
            break;
        case START:
            if (--cnt_ == 0) { st_ = DATA; bit_ = 0; cnt_ = bit_cycles_; }
            break;
        case DATA:
            if (--cnt_ == 0) {
                cnt_ = bit_cycles_;
                if (++bit_ == 8) st_ = STOP;
            }
            break;
        case STOP:
            if (--cnt_ == 0) { st_ = GAP; gapcnt_ = gap_; }
            break;
        }
    }
private:
    enum State { GAP, START, DATA, STOP };
    State st_ = GAP;
    std::vector<uint8_t> bytes_;
    size_t idx_ = 0;
    uint32_t bit_cycles_ = 16, gap_ = 0, gapcnt_ = 0, cnt_ = 0;
    unsigned bit_ = 0;
    uint8_t cur_ = 0;
};

}  // namespace

int main(int argc, char** argv)
{
    const std::unique_ptr<VerilatedContext> ctx{new VerilatedContext};
    ctx->commandArgs(argc, argv);
    ctx->traceEverOn(true);

    if (plus_str(ctx.get(), "BOOTROM_INIT").empty()) {
        std::fprintf(stderr, "[TB] usage: Vsoc_top +BOOTROM_INIT=bootrom.hex [+SRAM_INIT=t.hex +boot_mode=1] "
                             "[+uart_load=t.bin +boot_mode=0] [+max_cycles=N] [+vcd=f] [+trace=f]\n");
        return 3;
    }

    const uint64_t max_cycles = plus_u64(ctx.get(), "max_cycles", 30000000);
    const unsigned boot_mode  = static_cast<unsigned>(plus_u64(ctx.get(), "boot_mode", 1)) & 3u;
    const uint32_t bit_cycles = static_cast<uint32_t>(plus_u64(ctx.get(), "uart_bit", 16));
    const uint32_t start_dly  = static_cast<uint32_t>(plus_u64(ctx.get(), "uart_start", 20000));
    const uint32_t gap        = static_cast<uint32_t>(plus_u64(ctx.get(), "uart_gap", 600));
    const std::string vcd_path   = plus_str(ctx.get(), "vcd");
    const std::string trace_path = plus_str(ctx.get(), "trace");
    const std::string load_path  = plus_str(ctx.get(), "uart_load");

    UartFeeder feeder;
    if (!load_path.empty()) {
        std::vector<uint8_t> img = read_file(load_path);
        std::vector<uint8_t> frame;
        auto put32 = [&](uint32_t v) { for (int i = 0; i < 4; i++) frame.push_back((v >> (8 * i)) & 0xFF); };
        put32(static_cast<uint32_t>(img.size()));
        frame.insert(frame.end(), img.begin(), img.end());
        put32(crc32_ieee(img));
        feeder.configure(std::move(frame), bit_cycles, start_dly, gap);
    }

    const std::unique_ptr<Vsoc_top> top{new Vsoc_top{ctx.get()}};

    std::unique_ptr<VerilatedVcdC> tfp;
    if (!vcd_path.empty()) {
        tfp.reset(new VerilatedVcdC);
        top->trace(tfp.get(), 99);
        tfp->open(vcd_path.c_str());
    }
    FILE* tracef = trace_path.empty() ? nullptr : std::fopen(trace_path.c_str(), "w");

    auto half = [&](uint8_t clk) {
        top->clk = clk;
        top->eval();
        if (tfp) tfp->dump(ctx->time());
        ctx->timeInc(1);
    };

    top->clk = 0;
    top->rst_n = 0;
    top->uart_rxd = 1;
    top->boot_mode = boot_mode;
    for (int i = 0; i < 8; i++) { half(0); half(1); }
    top->rst_n = 1;

    uint64_t cycles = 0, instret = 0;
    bool finished = false;
    unsigned extra = 0;

    while (!ctx->gotFinish() && cycles < max_cycles) {
        top->uart_rxd = feeder.out();
        half(0);
        if (top->trace_valid) {           // retirement happens at the coming rising edge
            instret++;
            if (tracef) std::fprintf(tracef, "%08x %08x\n", top->trace_pc, top->trace_insn);
        }
        half(1);
        feeder.advance();
        cycles++;
        if (top->test_valid) finished = true;
        if (finished && ++extra > 20) break;   // a few extra cycles for the waveform
    }

    const uint32_t value = top->test_value;
    top->final();
    if (tfp) tfp->close();
    if (tracef) std::fclose(tracef);

    const double cpi = instret ? static_cast<double>(cycles) / static_cast<double>(instret) : 0.0;
    if (!finished) {
        std::printf("\n[TB] RESULT=TIMEOUT cycles=%" PRIu64 " instret=%" PRIu64 "\n", cycles, instret);
        return 2;
    }
    if (value == 1) {
        std::printf("\n[TB] RESULT=PASS cycles=%" PRIu64 " instret=%" PRIu64 " cpi=%.2f\n", cycles, instret, cpi);
        return 0;
    }
    std::printf("\n[TB] RESULT=FAIL code=%u cycles=%" PRIu64 " instret=%" PRIu64 "\n", value >> 1, cycles, instret);
    return 1;
}
