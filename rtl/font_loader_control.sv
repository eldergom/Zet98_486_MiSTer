// SPDX-License-Identifier: GPL-3.0-or-later
// Route MiSTer ioctl downloads for initial boot.rom (index 0) and runtime
// custom FONT.ROM reloads (index 1) onto the core's LDR_* bus.
//
// boot.rom (index 0) loads once at startup across 0x00000..0x867FF and latches
// boot_done permanently so LDR_DONE / vrstn stay high during subsequent font
// reloads (diskemu, NVRAM and video sync remain undisturbed).
//
// Custom FONT.ROM (index 1) reloads up to 288,768 bytes (0x46800) into CG-ROM
// space (0x40000..0x867FF: SDRAM banks 0/1 plus KNJ2 BRAM bank 2) while
// holding the CPU in reset via font_active. Bytes at or beyond 0x46800 are
// ignored without stalling HPS. A short settle window after font_active rises
// lets any in-flight SDRAM CPU transfer drain before LDR_OE takes the port.
module font_loader_control #(
    parameter [19:0] FONT_OFFSET   = 20'h40000,
    parameter [24:0] FONT_SIZE     = 25'h46800,
    parameter [5:0]  BOOT_INDEX    = 6'd0,
    parameter [5:0]  FONT_INDEX    = 6'd1,
    parameter [3:0]  SETTLE_CYCLES = 4'd15
) (
    input  wire        clk,
    input  wire        reset,
    input  wire        ioctl_download,
    input  wire [7:0]  ioctl_index,
    input  wire        ioctl_wr,
    input  wire [24:0] ioctl_addr,
    input  wire        ldr_ack,
    output wire [19:0] ldr_addr,
    output wire        ldr_oe,
    output reg         ldr_wr,
    output wire        ioctl_wait,
    output reg         boot_done,
    output wire        font_active,
    output reg         reset_n
);
    wire boot_dl = ioctl_download && !boot_done && (ioctl_index[5:0] == BOOT_INDEX);
    wire font_dl = ioctl_download &&  boot_done && (ioctl_index[5:0] == FONT_INDEX);
    wire font_in_range = (ioctl_addr < FONT_SIZE);

    reg       old_ack = 1'b0;
    reg       old_boot_dl = 1'b0;
    reg       old_font_dl = 1'b0;
    reg [3:0] settle_cnt = 4'd0;
    reg       pending_wr = 1'b0;

    wire settling = font_dl && (!old_font_dl || (settle_cnt != 4'd0));

    assign font_active = font_dl;
    assign ldr_oe      = boot_dl || (font_dl && !settling);
    assign ldr_addr    = font_dl ? (FONT_OFFSET + ioctl_addr[18:0]) : ioctl_addr[19:0];
    assign ioctl_wait  = ldr_wr || pending_wr || settling;

    initial begin
        ldr_wr    = 1'b0;
        boot_done = 1'b0;
        reset_n   = 1'b0;
    end

    always @(posedge clk) begin
        if (reset) begin
            old_ack     <= 1'b0;
            old_boot_dl <= 1'b0;
            old_font_dl <= 1'b0;
            settle_cnt  <= 4'd0;
            pending_wr  <= 1'b0;
            ldr_wr      <= 1'b0;
            boot_done   <= 1'b0;
            reset_n     <= 1'b0;
        end else begin
            old_ack     <= ldr_ack;
            old_boot_dl <= boot_dl;
            old_font_dl <= font_dl;

            if (!old_boot_dl && boot_dl)
                reset_n <= 1'b1;

            if (old_boot_dl && !boot_dl)
                boot_done <= 1'b1;

            if (!old_font_dl && font_dl) begin
                settle_cnt <= SETTLE_CYCLES;
                pending_wr <= 1'b0;
            end else if (!font_dl) begin
                settle_cnt <= 4'd0;
                pending_wr <= 1'b0;
            end else if (settle_cnt != 4'd0) begin
                settle_cnt <= settle_cnt - 4'd1;
            end

            if (!ldr_oe || (!old_ack && ldr_ack && ldr_wr))
                ldr_wr <= 1'b0;

            if (ioctl_wr) begin
                if (boot_dl) begin
                    ldr_wr <= 1'b1;
                end else if (font_dl && font_in_range) begin
                    if (settling)
                        pending_wr <= 1'b1;
                    else
                        ldr_wr <= 1'b1;
                end
            end else if (font_dl && !settling && pending_wr) begin
                pending_wr <= 1'b0;
                ldr_wr     <= 1'b1;
            end
        end
    end
endmodule
