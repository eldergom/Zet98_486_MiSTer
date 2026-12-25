// SPDX-License-Identifier: GPL-3.0-or-later
// End-to-end MiSTer wrapper + hps_io test for custom FONT.ROM (F1, index 1):
// verifies CONF_STR advertisement, boot.rom (index 0), F1 font load before
// disk mount, HDD mount boot release, and runtime font reload (including
// clamping beyond 288,768B and uninterrupted LDR_DONE).
`timescale 1ns/1ps
module mister_font_loader_tb;
    reg clk = 0;
    always #5 clk = ~clk;
    tri [48:0] bus;
    reg io_enable = 0, fp_enable = 0, strobe = 0;
    reg [15:0] host_data = 0;
    assign bus[48:38] = 0;
    assign bus[35:33] = {fp_enable, io_enable, strobe};
    assign bus[31:16] = host_data;
    wire ioctl_wait_host = bus[37];

    emu #(.NATIVE_IMAGES(0)) dut (.CLK_50M(clk), .RESET(1'b0), .HPS_BUS(bus));
    defparam dut.hps_io.CONF_STR_BRAM = 0;
    defparam dut.hps_io.PS2DIV = 0;
    defparam dut.video_out.BOOT_TEXT_FILE = "rtl/assets/boot-text.mem";
    defparam dut.video_out.BOOT_FONT_FILE = "rtl/assets/boot-font.mem";
    defparam dut.disk_activity.ROM_FILE = "rtl/assets/activity.mem";
    defparam dut.audio_decimator.COEF_FILE = "rtl/assets/audio-decimator-coeffs.mem";

    reg [15:0] response;
    integer i;

    task uio_word(input [15:0] value);
        begin
            @(negedge clk);
            io_enable = 1; fp_enable = 0; strobe = 1; host_data = value;
            @(negedge clk);
            strobe = 0;
            repeat (3) @(negedge clk);
            response = bus[15:0];
        end
    endtask

    task uio_end;
        begin
            @(negedge clk);
            io_enable = 0; strobe = 0;
            repeat (3) @(negedge clk);
        end
    endtask

    task fio_word(input [15:0] value);
        begin
            @(negedge clk);
            io_enable = 0; fp_enable = 1; strobe = 1; host_data = value;
            @(negedge clk);
            strobe = 0;
            repeat (2) @(negedge clk);
        end
    endtask

    task fio_end;
        begin
            @(negedge clk);
            fp_enable = 0; strobe = 0;
            repeat (3) @(negedge clk);
        end
    endtask

    task wait_ready;
        integer guard;
        begin
            guard = 0;
            while (ioctl_wait_host) begin
                @(negedge clk);
                guard = guard + 1;
                if (guard > 200) $fatal(1, "Timed out waiting for ioctl_wait to clear");
            end
        end
    endtask

    task fio_set_index(input [15:0] idx);
        begin
            fio_word(16'h0055);
            fio_word(idx);
            fio_end;
        end
    endtask

    task fio_start(input [26:0] start_addr);
        begin
            fio_word(16'h0053);
            fio_word(16'h0001);
            if (start_addr != 0) begin
                fio_word(start_addr[15:0]);
                fio_word({5'd0, start_addr[26:16]});
            end
            fio_end;
        end
    endtask

    task fio_stop;
        begin
            fio_word(16'h0053);
            fio_word(16'h0000);
            fio_end;
        end
    endtask

    task fio_send_byte(input [7:0] b);
        begin
            wait_ready;
            fio_word(16'h0054);
            fio_word({8'h00, b});
            fio_end;
            wait_ready;
        end
    endtask

    // Track CONF_STR match for "P4F1,ROM,Load font;"
    localparam integer NEEDLE_LEN = 19;
    localparam [8*NEEDLE_LEN-1:0] NEEDLE = "P4F1,ROM,Load font;";
    reg [8*NEEDLE_LEN-1:0] shift_conf = 0;
    reg found_f1 = 0;

    initial begin
        force dut.hps_io.EXT_BUS[32] = 1'b0;
        repeat (5) @(negedge clk);

        // 1. Read CONF_STR over HPS command 0x14 and confirm F1 entry exists.
        uio_word(16'h0014);
        for (i = 0; i < 2048; i = i + 1) begin
            uio_word(16'h0000);
            if (response[7:0] != 8'h00) begin
                shift_conf = {shift_conf[8*(NEEDLE_LEN-1)-1:0], response[7:0]};
                if (shift_conf == NEEDLE) found_f1 = 1;
            end
        end
        uio_end;
        if (!found_f1) $fatal(1, "CONF_STR missing P4F1,ROM,Load font;");

        // 2. Load boot.rom (index 0): bytes at 0x00000 and 0x00001.
        dut.Zet98_top.wr_count = 0;
        fio_set_index(16'd0);
        fio_start(27'h0);
        fio_send_byte(8'h5a);
        fio_send_byte(8'ha5);
        fio_stop;
        repeat (4) @(negedge clk);
        if (!dut.Zet98_top.LDR_DONE) $fatal(1, "LDR_DONE not high after boot.rom");
        if (!dut.Zet98_top.pBootHold) $fatal(1, "pBootHold did not stay high waiting for disk");
        if (dut.Zet98_top.wr_count != 2 ||
            dut.Zet98_top.last_addr !== 20'h00001 ||
            dut.Zet98_top.last_data !== 8'ha5)
            $fatal(1, "boot.rom write mismatch: cnt=%0d addr=%h data=%h",
                   dut.Zet98_top.wr_count, dut.Zet98_top.last_addr, dut.Zet98_top.last_data);

        // 3. MGL step: load custom FONT.ROM (index 1) before HDD mount.
        //    Test byte 0 (0x40000), last valid byte 0x467FF (0x867FF), and
        //    oversized byte 0x46800 (must be clamped!).
        dut.Zet98_top.wr_count = 0;
        dut.Zet98_top.ldr_done_dropped = 0;
        fio_set_index(16'd1);
        fio_start(27'h0);
        fio_send_byte(8'h11);
        if (dut.Zet98_top.wr_count != 1 ||
            dut.Zet98_top.last_addr !== 20'h40000 ||
            dut.Zet98_top.last_data !== 8'h11)
            $fatal(1, "Font byte 0 routing wrong: cnt=%0d addr=%h data=%h",
                   dut.Zet98_top.wr_count, dut.Zet98_top.last_addr, dut.Zet98_top.last_data);
        fio_stop;

        // Jump to 0x467FF and send two bytes: 0x467FF (valid) + 0x46800 (oversized).
        fio_start(27'h467ff);
        fio_send_byte(8'h22);
        fio_send_byte(8'h99);
        fio_stop;
        repeat (4) @(negedge clk);
        if (dut.Zet98_top.ldr_done_dropped)
            $fatal(1, "LDR_DONE dropped during custom font download");
        if (dut.Zet98_top.wr_count != 2 ||
            dut.Zet98_top.last_addr !== 20'h867ff ||
            dut.Zet98_top.last_data !== 8'h22)
            $fatal(1, "Font tail/clamping wrong: cnt=%0d addr=%h data=%h",
                   dut.Zet98_top.wr_count, dut.Zet98_top.last_addr, dut.Zet98_top.last_data);
        if (!dut.Zet98_top.pBootHold)
            $fatal(1, "Boot released before disk mounted");

        // 4. Mount IDE HDD (slot 2, 1024 bytes): boot must now release!
        uio_word(16'h001d);
        uio_word(16'h0400); uio_word(16'h0000); uio_word(16'h0000); uio_word(16'h0000);
        uio_end;
        uio_word(16'h001c);
        uio_word(16'h0004);
        uio_end;
        repeat (6) @(negedge clk);
        if (dut.Zet98_top.pBootHold) $fatal(1, "Boot did not release after HDD mount");

        // 5. Runtime font reload (e.g., switching back to default Japanese font):
        //    pBootHold must assert during download, LDR_DONE stay 1, and boot
        //    must automatically resume once download finishes.
        dut.Zet98_top.wr_count = 0;
        dut.Zet98_top.ldr_done_dropped = 0;
        fio_set_index(16'd1);
        fio_start(27'h0);
        repeat (2) @(negedge clk);
        if (!dut.Zet98_top.pBootHold)
            $fatal(1, "pBootHold did not hold CPU in reset during runtime font reload");
        fio_send_byte(8'h33);
        fio_stop;
        repeat (6) @(negedge clk);
        if (dut.Zet98_top.ldr_done_dropped)
            $fatal(1, "LDR_DONE dropped during runtime font reload");
        if (dut.Zet98_top.wr_count != 1 || dut.Zet98_top.last_addr !== 20'h40000 ||
            dut.Zet98_top.last_data !== 8'h33)
            $fatal(1, "Runtime font reload write mismatch");
        if (dut.Zet98_top.pBootHold)
            $fatal(1, "Boot did not resume after runtime font reload with HDD mounted");

        $display("PASS: MiSTer emu/hps_io F1 custom font load, CONF_STR, clamping, HDD boot hold/release, runtime reload");
        $finish;
    end
    initial begin #2000000; $fatal(1, "Font loader integration test timed out"); end
endmodule

module pll(input refclk, rst, output outclk_0, outclk_1, outclk_2, locked);
    assign {outclk_0, outclk_1, outclk_2} = {3{refclk}};
    assign locked = !rst;
endmodule

module altddio_out #(
    parameter extend_oe_disable = "", intended_device_family = "", invert_output = "",
    lpm_hint = "", lpm_type = "", oe_reg = "", power_up_high = "", width = 1
) (
    input datain_h, datain_l, outclock, aclr, aset, oe, outclocken, sclr, sset,
    output dataout
);
    assign dataout = outclock ? datain_h : datain_l;
endmodule

module Zet98MiSTer #(parameter SYSFREQ = 20000, CPU486 = 0, EXT_RAM_MB = 0, LOWMEM_CACHE = 0, LOWMEM_CACHE_KB = 8, UPPER_RAM_ICACHE = 0, PEGC_ENABLE = 0, SND = 2, USE_JT08 = 0, USE_IDE_BOOTROM = 0) (
    input ramclk, cpuclk, vidclk, plllock,
    input [64:0] sysrtc,
    output pMemCke, pMemCs_n, pMemRas_n, pMemCas_n, pMemWe_n, pMemUdq, pMemLdq, pMemBa1, pMemBa0,
    output [12:0] pMemAdr, inout [15:0] pMemDat,
    output [28:0] pDdrAddress,
    output [63:0] pDdrWriteData,
    output [7:0] pDdrByteEnable, pDdrBurstCount,
    output pDdrRead, pDdrWrite,
    input pDdrBusy, pDdrReadValid,
    input [63:0] pDdrReadData,
    input [19:0] LDR_ADDR, input [7:0] LDR_WDAT, input LDR_OE, LDR_WR, LDR_DONE,
    output reg LDR_ACK = 0,
    input pBootHold,
    output [1:0] pFloppyPresent,
    output [127:0] pCPUDebug,
    input [10:0] pKbKey, input [24:0] pMsPkt,
    output [2:0] pKbLed,
    input [7:0] pMsExtDX, pMsExtDY, input pMsExtStb, input [1:0] pMsExtBtn,
    input [5:0] pJoyA, pJoyB,
    input [15:0] pPadKeys,
    input [1:0] pFDSYNC, pFDEJECT,
    input [3:0] mist_mounted, mist_readonly,
    input [63:0] mist_imgsize,
    output [31:0] mist_lba,
    output [3:0] mist_rd, mist_wr,
    input mist_ack,
    input [8:0] mist_buffaddr,
    input [7:0] mist_buffdout,
    output [7:0] mist_buffdin,
    input mist_buffwr,
    output [15:0] pIDEAddress, pIDEWriteData, pIDEOddAddress,
    output [1:0] pIDESelect,
    output pIDERead, pIDEWrite, pIDEResetn,
    input [15:0] pIDEReadData,
    input pIDEOE, pIDEIRQ,
    input [1:0] pCPUSpeed,
    input [1:0] pRamSize,
    input [7:0] pMPUReadData,
    input pMPUOE, pMPUIRQ,
    output pLed, output [1:0] pFloppyAccess, output pFloppyWriteGate,
    input [1:0] pDip1, input [7:0] pDip2,
    input pSramld, pSramst,
    output [7:0] pVideoR, pVideoG, pVideoB,
    output pVideoHS, pVideoVS, pVideoEN, pVideoClk,
    output [15:0] pSndL, pSndR,
    input pStartupBeeps, rstn
);
    integer wr_count = 0;
    reg [19:0] last_addr = 0;
    reg [7:0]  last_data = 0;
    reg        ldr_done_dropped = 0;
    reg        seen_ldr_done = 0;
    reg        wr_d = 0;

    always @(posedge cpuclk) begin
        if (LDR_DONE) seen_ldr_done <= 1;
        if (seen_ldr_done && !LDR_DONE) ldr_done_dropped <= 1;

        wr_d <= LDR_OE && LDR_WR;
        LDR_ACK <= wr_d && LDR_OE && LDR_WR;
        if (LDR_OE && LDR_WR && !wr_d) begin
            wr_count <= wr_count + 1;
            last_addr <= LDR_ADDR;
            last_data <= LDR_WDAT;
        end
    end

    assign {mist_lba, mist_rd, mist_wr, mist_buffdin} = 0;
    assign {pIDEAddress, pIDEWriteData, pIDEOddAddress, pIDESelect, pIDERead, pIDEWrite, pIDEResetn} = 0;
    assign {pLed, pFloppyAccess, pFloppyWriteGate, pFloppyPresent, pCPUDebug, pKbLed} = 0;
    assign {pVideoR, pVideoG, pVideoB, pVideoHS, pVideoVS, pVideoEN, pVideoClk, pSndL, pSndR} = 0;
endmodule
