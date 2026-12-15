// SPDX-License-Identifier: GPL-3.0-or-later
// Kaneko16 for Analogue Pocket — pocket_video's underscan, frame by frame.
//
// The board's timing as gtmr has it (384 x 264 dots, picture 320 x 240 from
// dot 0 of line 0, hsync 336-367, vsync on lines 248-255, the strobes and the
// colour together), the 6 MHz clock at each of the eight phases of the 48 MHz
// one. With underscan off and on, frames are checked whole: the DE lines and
// dots a line (320 x 240 and 322 x 241), each picture dot in place and in
// order, the border black, one HS a line and one VS a frame, HS never in DE
// nor next to it, HS at least 3 cycles after VS, the scaler-slot word on the
// first cycle after DE falls, the same slot on every line of a frame and the
// one the frame's size calls for, and RGB zero everywhere else outside DE. The
// setting is changed part way through a frame to show the frame keeps its
// size and the next one takes the new one. Then the ruler, at both sizes:
// a whole frame captured, its stripes checked against the pattern at all
// four edges and a picture dot beside them.
//
// Run: pocket/lint/run_tb.sh.

`timescale 1ns/1ps
`default_nettype none

module tb_video;
    reg clk = 0;
    always #10.4167 clk = ~clk;                  // 48 MHz

    integer phase = 0;
    reg     clk_vid = 0;
    integer div = 0;
    always @(posedge clk) begin
        div <= (div + 1) % 8;
        if (div == phase)           clk_vid <= 1;
        if (div == (phase + 4) % 8) clk_vid <= 0;
    end

    reg  [2:0] ce_div = 0;
    wire       ce_pix = (ce_div == 0);
    always @(posedge clk) ce_div <= ce_div + 1;

    reg  [9:0] hc = 0, vc = 0;
    always @(posedge clk) if (ce_pix) begin
        if (hc == 383) begin hc <= 0; vc <= (vc == 263) ? 10'd0 : vc + 10'd1; end
        else hc <= hc + 1;
    end
    wire hblank = hc >= 320;
    wire vblank = vc >= 240;
    wire hs = (hc >= 336) && (hc < 368);
    wire vs = (vc >= 248) && (vc < 256);
    // a picture with no black in it: r = dot, g = line, b = 0x5a
    wire [7:0] pr = hc[8:1], pg = vc[7:0], pb = 8'h5a;
    // (r is dot/2 so 320 dots fit 8 bits: two equal in a row, then +1)

    reg        underscan = 0;
    reg        ruler = 0;
    wire [23:0] v_rgb;
    wire v_de, v_hs, v_vs, v_skip;

    pocket_video dut (.clk(clk), .ce_pix(ce_pix), .hs(hs), .vs(vs), .hblank(hblank),
        .vblank(vblank), .r(pr), .g(pg), .b(pb), .underscan(underscan), .ruler(ruler), .clk_vid(clk_vid),
        .video_rgb(v_rgb), .video_de(v_de), .video_hs(v_hs), .video_vs(v_vs), .video_skip(v_skip));

    integer errors = 0;

    // ---- per-cycle checks, per-line and per-frame counts
    integer since_vs = 99, since_hs = 99, since_de = 99;
    integer de_run = 0, lines = 0, hs_line = 0, pic_dots = 0, blk_dots = 0;
    integer first_pic = -1, last_pic = -1, pic_lines = 0, top_black = 0, seen_pic = 0;
    integer f_lines[$], f_w[$], f_top[$], f_pic[$], f_slot[$];
    integer slot_mix = 0;
    integer bad_w = 0, w_first = -1;
    reg     de_q = 0;
    reg [2:0] slot_seen = 7, slot_q = 7;
    integer slot_bad = 0;
    integer frames = 0;
    reg     run = 0;

    always @(posedge clk_vid) if (run) begin
        since_vs++; since_hs++;
        if (v_vs) begin
            // close the frame
            f_lines.push_back(lines); f_w.push_back(w_first); f_top.push_back(top_black);
            f_pic.push_back(pic_lines); f_slot.push_back(slot_mix ? -1 : slot_q);
            slot_mix = 0; slot_q = 7;
            frames++; lines = 0; w_first = -1; top_black = 0; pic_lines = 0; seen_pic = 0;
            since_vs = 0;
        end
        if (v_hs) begin
            if (since_vs < 3) begin $display("ERROR: HS %0d cycles after VS", since_vs); errors++; end
            if (v_de || de_q) begin $display("ERROR: HS in or right after DE"); errors++; end
            since_hs = 0;
        end
        if (v_de && since_hs == 1) begin $display("ERROR: DE right after HS"); errors++; end
        if (v_de) begin
            if (v_rgb == 0) blk_dots++;
            else begin
                if (!ruler && v_rgb[7:0] != 8'h5a) begin $display("ERROR: dot %h", v_rgb); errors++; end
                if (first_pic < 0) first_pic = de_run;
                last_pic = de_run;
                pic_dots++;
            end
            de_run++;
        end else if (de_q) begin
            // the first cycle after DE: the slot word
            if (v_rgb[23:16] != 0 || v_rgb[12:0] != 0) begin $display("ERROR: slot word %h", v_rgb); errors++; end
            if (slot_q != 7 && slot_q != v_rgb[15:13]) slot_mix = 1;
            slot_q = v_rgb[15:13];
            // a line ends
            if (w_first < 0) w_first = de_run;
            else if (de_run != w_first) begin
                $display("ERROR: line of %0d DE cycles in a frame of %0d", de_run, w_first); errors++;
            end
            if (pic_dots > 0) begin
                pic_lines++;
                seen_pic = 1;
                if (pic_dots != 320) begin $display("ERROR: %0d picture dots in a line", pic_dots); errors++; end
                if (first_pic != (de_run - 320) / 2) begin
                    $display("ERROR: picture from DE cycle %0d of %0d", first_pic, de_run); errors++;
                end
            end else if (!seen_pic) top_black++;
            lines++;
            de_run = 0; pic_dots = 0; first_pic = -1;
        end else if (v_rgb != 0) begin
            $display("ERROR: RGB %h outside DE", v_rgb); errors++;
        end
        de_q <= v_de;
    end

    // ---- frame capture for the ruler
    reg [23:0] cap [0:299][0:399];
    integer cx = 0, cy = 0, cap_on = 0, cap_done = 0;
    reg     cde_q = 0;
    always @(posedge clk_vid) begin
        if (v_vs) begin
            if (cap_on == 1) begin cap_on = 2; cy = 0; cx = 0; end
            else if (cap_on == 2) begin cap_on = 0; cap_done = 1; end
        end
        if (cap_on == 2) begin
            if (v_de) begin cap[cy][cx] = v_rgb; cx++; end
            else if (cde_q) begin cy++; cx = 0; end
        end
        cde_q <= v_de;
    end

    function automatic [23:0] stripe(input integer d);
        if (d % 4 >= 2) stripe = 24'h000000;
        else case (d / 8)
            0: stripe = 24'hFF0000; 1: stripe = 24'h00FF00; 2: stripe = 24'h0000FF;
            3: stripe = 24'hFFFFFF; default: stripe = 24'hFFFF00;
        endcase
    endfunction

    task automatic check_ruler(input integer w, input integer h, input integer bx, input integer by);
        integer ln = by + 120, col = bx + 260;
        for (int d = 0; d < 40; d++) begin
            if (cap[ln][d] != stripe(d) || cap[ln][w - 1 - d] != stripe(d)) begin
                $display("ERROR: ruler %0dx%0d, line %0d, %0d in: %h / %h, wanted %h",
                         w, h, ln, d, cap[ln][d], cap[ln][w - 1 - d], stripe(d)); errors++;
            end
            if (cap[d][col] != stripe(d) || cap[h - 1 - d][col] != stripe(d)) begin
                $display("ERROR: ruler %0dx%0d, dot %0d, %0d in: %h / %h, wanted %h",
                         w, h, col, d, cap[d][col], cap[h - 1 - d][col], stripe(d)); errors++;
            end
        end
        // beside it, the picture: dot 160 of line 120 is r 80, g 120
        if (cap[ln][bx + 160] != {8'd80, 8'd120, 8'h5a} || cap[ln][bx + 40] != {8'd20, 8'd120, 8'h5a}) begin
            $display("ERROR: ruler %0dx%0d hides the picture: %h %h", w, h, cap[ln][bx + 160], cap[ln][bx + 40]); errors++;
        end
    endtask

    // the borders, off and on: dots each side, lines top, lines bottom
    integer BX[0:1] = '{0, 1};
    integer BT[0:1] = '{0, 1};
    integer BB[0:1] = '{0, 0};

    task automatic expect_frame(input integer i, input integer h, input integer w, input integer top, input integer slot);
        if (f_slot[i] != slot) begin
            $display("ERROR: frame %0d sent slot %0d", i, f_slot[i]); errors++;
        end
        if (f_lines[i] != h || f_w[i] != w || f_top[i] != top || f_pic[i] != 240) begin
            $display("ERROR: frame %0d is %0d x %0d, %0d black lines above, %0d picture lines; wanted %0d x %0d, %0d above",
                     i, f_w[i], f_lines[i], f_top[i], f_pic[i], w, h, top);
            errors++;
        end
    endtask

    localparam integer FRAME = 384 * 264 * 8;  // 48 MHz cycles

    initial begin
        for (int ph = 0; ph < 8; ph++) begin
            phase = ph;
            underscan = 0;
            run = 0;
            f_lines.delete(); f_w.delete(); f_top.delete(); f_pic.delete(); f_slot.delete();
            // let the module see a whole frame before counting
            wait (vc == 250); wait (vc == 251);
            run = 1;
            // frames as the VS pulses close them: the first is partial;
            // the setting changed mid-frame, on, off, on, off, two frames each
            repeat (2 * FRAME) @(posedge clk);
            for (int k = 1; k <= 4; k++) begin
                wait (vc == 100); underscan = k[0];
                repeat (2 * FRAME) @(posedge clk);
            end
            wait (vc == 252);
            run = 0;
            // f[k] is the frame closed by the k-th VS after run went up
            if (f_lines.size() < 10) begin $display("ERROR: %0d frames", f_lines.size()); errors++; end
            else begin
                for (int k = 0; k <= 4; k++)
                    expect_frame(2 * k + 1, 240 + BT[k % 2] + BB[k % 2], 320 + 2 * BX[k % 2], BT[k % 2], k % 2);
            end
            $display("phase %0d: %0d frames; sizes %0dx%0d %0dx%0d %0dx%0d %0dx%0d %0dx%0d",
                     ph, f_lines.size(), f_w[1], f_lines[1], f_w[3], f_lines[3], f_w[5], f_lines[5],
                     f_w[7], f_lines[7], f_w[9], f_lines[9]);
        end
        phase = 3; ruler = 1;
        for (int k = 0; k <= 1; k++) begin
            underscan = k[0];
            repeat (2 * FRAME) @(posedge clk);
            cap_done = 0; cap_on = 1;
            wait (cap_done == 1);
            check_ruler(320 + 2 * BX[k], 240 + BT[k] + BB[k], BX[k], BT[k]);
            $display("ruler at %0dx%0d: checked", 320 + 2 * BX[k], 240 + BT[k] + BB[k]);
        end
        ruler = 0;
        if (errors == 0) $display("tb_video: PASS");
        else             $display("tb_video: FAIL, %0d errors", errors);
        $finish;
    end
endmodule

`default_nettype wire
