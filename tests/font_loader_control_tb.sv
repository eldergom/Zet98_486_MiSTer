// SPDX-License-Identifier: GPL-3.0-or-later
`timescale 1ns/1ps
module font_loader_control_tb;
    reg         clk = 0;
    reg         reset = 1;
    reg         ioctl_download = 0;
    reg  [7:0]  ioctl_index = 0;
    reg         ioctl_wr = 0;
    reg  [24:0] ioctl_addr = 0;
    reg         ldr_ack = 0;

    wire [19:0] ldr_addr;
    wire        ldr_oe;
    wire        ldr_wr;
    wire        ioctl_wait;
    wire        boot_done;
    wire        font_active;
    wire        reset_n;

    font_loader_control dut (
        .clk(clk), .reset(reset),
        .ioctl_download(ioctl_download), .ioctl_index(ioctl_index),
        .ioctl_wr(ioctl_wr), .ioctl_addr(ioctl_addr),
        .ldr_ack(ldr_ack),
        .ldr_addr(ldr_addr), .ldr_oe(ldr_oe), .ldr_wr(ldr_wr),
        .ioctl_wait(ioctl_wait), .boot_done(boot_done),
        .font_active(font_active), .reset_n(reset_n)
    );

    always #5 clk = ~clk;

    task tick;
        begin @(posedge clk); #1; end
    endtask

    task send_byte_expect(input [24:0] addr, input [19:0] want_addr);
        begin
            ioctl_addr = addr;
            ioctl_wr = 1;
            tick;
            ioctl_wr = 0;
            if (!ldr_oe) $fatal(1, "LDR_OE low during expected write at %h", addr);
            if (!ldr_wr) $fatal(1, "LDR_WR not asserted for %h", addr);
            if (!ioctl_wait) $fatal(1, "ioctl_wait not asserted while waiting for ACK at %h", addr);
            if (ldr_addr !== want_addr)
                $fatal(1, "Address mismatch for %h: got %h, want %h", addr, ldr_addr, want_addr);
            tick;
            ldr_ack = 1;
            tick;
            if (ldr_wr) $fatal(1, "LDR_WR did not clear on ACK rising edge at %h", addr);
            ldr_ack = 0;
            tick;
            if (ioctl_wait) $fatal(1, "ioctl_wait remained high after ACK at %h", addr);
        end
    endtask

    task send_byte_ignored(input [24:0] addr);
        begin
            ioctl_addr = addr;
            ioctl_wr = 1;
            tick;
            ioctl_wr = 0;
            if (ldr_wr) $fatal(1, "Out-of-range or ignored write asserted LDR_WR at %h", addr);
            if (ioctl_wait) $fatal(1, "Ignored write stalled HPS via ioctl_wait at %h", addr);
            tick;
        end
    endtask

    integer i;
    initial begin
        repeat (3) tick;
        reset = 0;
        tick;
        if (boot_done || reset_n || ldr_oe || font_active)
            $fatal(1, "Non-zero idle state after reset");

        // 1. Stray index 1 download before boot.rom must be ignored completely.
        ioctl_index = 8'd1;
        ioctl_download = 1;
        tick;
        if (ldr_oe || font_active || reset_n || boot_done)
            $fatal(1, "Index 1 accepted before boot.rom completed");
        send_byte_ignored(25'h00000);
        ioctl_download = 0;
        tick;
        if (boot_done) $fatal(1, "Index 1 latched boot_done");

        // 2. Initial boot.rom download (index 0): 0x00000..0x867FF.
        ioctl_index = 8'd0;
        ioctl_download = 1;
        tick;
        if (!reset_n || !ldr_oe || font_active || boot_done)
            $fatal(1, "boot.rom download state wrong");
        send_byte_expect(25'h00000, 20'h00000);
        send_byte_expect(25'h40000, 20'h40000);
        send_byte_expect(25'h867ff, 20'h867ff);
        ioctl_download = 0;
        tick;
        if (!boot_done || ldr_oe || font_active)
            $fatal(1, "boot_done did not latch cleanly after boot.rom");

        // 3. Second index 0 or unrelated index 2 download must be ignored.
        ioctl_index = 8'd0;
        ioctl_download = 1;
        tick;
        if (ldr_oe || font_active) $fatal(1, "Second boot.rom download was not ignored");
        send_byte_ignored(25'h00000);
        ioctl_download = 0;
        tick;

        ioctl_index = 8'd2;
        ioctl_download = 1;
        tick;
        if (ldr_oe || font_active) $fatal(1, "Unrelated index 2 was not ignored");
        send_byte_ignored(25'h00000);
        ioctl_download = 0;
        tick;

        // 4. Custom FONT.ROM download (index 1): settle window, zero-latency byte 0,
        //    stale ACK during settle, all 3 bank boundaries, and >288,768B clamping.
        ioctl_index = 8'd1;
        ioctl_addr = 25'h00000;
        ioctl_download = 1;
        // Inject a zero-latency byte 0 right on the first cycle AND a stale ACK mid-settle.
        ioctl_wr = 1;
        #1;
        if (!font_active) $fatal(1, "font_active did not assert immediately");
        if (ldr_oe) $fatal(1, "LDR_OE asserted before settle window elapsed");
        if (!ioctl_wait) $fatal(1, "ioctl_wait did not backpressure during settle");
        if (!boot_done) $fatal(1, "boot_done dropped during font download");
        tick;
        ioctl_wr = 0;
        for (i = 0; i < 15; i = i + 1) begin
            if (!font_active || !boot_done)
                $fatal(1, "font_active/boot_done wrong during settle cycle %0d", i);
            if (ldr_oe || ldr_wr)
                $fatal(1, "LDR_OE/LDR_WR asserted early during settle cycle %0d", i);
            if (!ioctl_wait)
                $fatal(1, "ioctl_wait dropped during settle cycle %0d", i);
            // Pulse a stale SDRAM ACK mid-settle to confirm it cannot eat byte 0.
            ldr_ack = (i == 5);
            tick;
        end
        ldr_ack = 0;
        // Settle finished: pending byte 0 must now promote cleanly to LDR_WR at 0x40000.
        if (!ldr_oe) $fatal(1, "LDR_OE did not rise after settle window");
        tick;
        if (!ldr_wr || ldr_addr !== 20'h40000)
            $fatal(1, "Pending byte 0 lost after settle: wr=%b addr=%h", ldr_wr, ldr_addr);
        ldr_ack = 1;
        tick;
        ldr_ack = 0;
        tick;
        if (ldr_wr || ioctl_wait)
            $fatal(1, "Byte 0 did not finish cleanly after ACK");

        // Verify all 3 CG-ROM bank boundaries (banks 0, 1, and BRAM bank 2 tail).
        send_byte_expect(25'h00001, 20'h40001);
        send_byte_expect(25'h1ffff, 20'h5ffff);
        send_byte_expect(25'h20000, 20'h60000);
        send_byte_expect(25'h3ffff, 20'h7ffff);
        send_byte_expect(25'h40000, 20'h80000);
        send_byte_expect(25'h467ff, 20'h867ff);

        // Verify oversized bytes (>= 288,768 = 0x46800) are clamped without stalling HPS.
        send_byte_ignored(25'h46800);
        send_byte_ignored(25'h46801);
        send_byte_ignored(25'h80000);
        send_byte_ignored(25'h100000);

        ioctl_download = 0;
        tick;
        if (font_active || ldr_oe || ldr_wr || ioctl_wait || !boot_done)
            $fatal(1, "Post-font state wrong");

        // 5. Second custom font download (e.g., restoring default pc98font.rom).
        ioctl_index = 8'd1;
        ioctl_download = 1;
        repeat (17) tick;
        send_byte_expect(25'h00000, 20'h40000);
        send_byte_expect(25'h467ff, 20'h867ff);
        ioctl_download = 0;
        tick;
        if (!boot_done || font_active || ldr_oe)
            $fatal(1, "Post-second-font state wrong");

        $display("PASS: font_loader_control boot/font routing, settle window, stale ACK immunity, bank boundaries, >288768B clamping, reload");
        $finish;
    end
endmodule
