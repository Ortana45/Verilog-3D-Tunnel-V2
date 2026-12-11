`default_nettype none

// =============================================================================
// TinyTapeout 1x1 Tile (v10 Pipelined for GF180): 60 FPS 3D Tunnel + Synth
// - 2-stage pipelined pixel datapath + registered ui_in / uo_out / uio_out
//   (cuts critical path ~3x so all GF180 corners close easily at 25.175 MHz)
// - Exact 640x480 @ 60 Hz VGA timing, 4-walled perspective, 4x4 Bayer, audio
// - Zero SRAM, zero hardware multipliers (*), zero combinational dividers
// =============================================================================
module tt_um_vga_3d_tunnel (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

    // Compact 3-level channel scaler: hi -> x, half -> x/2, else 0
    function [3:0] scale3;
        input [3:0] x;
        input       hi;
        input       half;
        begin
            scale3 = hi ? x : (half ? {1'b0, x[3:1]} : 4'd0);
        end
    endfunction

    // -------------------------------------------------------------------------
    // 0. Register Control Inputs (Eliminates Input Delay From Critical Paths)
    // -------------------------------------------------------------------------
    reg [7:0] ui_reg;
    always @(posedge clk) begin
        if (!rst_n) ui_reg <= 8'd0;
        else        ui_reg <= ui_in;
    end

    // -------------------------------------------------------------------------
    // 1. Exact Standard 640x480 @ 60 Hz VGA Timing (800x525) & Frame Counter
    // -------------------------------------------------------------------------
    reg [9:0] h_cnt;
    reg [9:0] v_cnt;
    reg [8:0] frame_cnt;

    wire       h_last       = (h_cnt == 10'd799);
    wire       v_last       = (v_cnt == 10'd524);
    wire [9:0] v_next       = v_last ? 10'd0 : (v_cnt + 10'd1);
    wire       h_vis        = !(h_cnt[9] && (h_cnt[8] || h_cnt[7])); // h_cnt < 640
    wire       v_vis        = !(v_cnt[9] || (&v_cnt[8:5]));          // v_cnt < 480
    wire       video_active = h_vis && v_vis;
    wire       hsync_s1     = ~((h_cnt[9:7] == 3'b101)
                             && (h_cnt[6:4] != 3'b000)
                             && (h_cnt[6:4] != 3'b111));             // 656..751
    wire       vsync_s1     = ~(v_cnt[9:1] == 9'd245);               // 490..491
    wire       frame_tick   = (v_cnt == 10'd480) && (h_cnt == 10'd0);

    always @(posedge clk) begin
        if (!rst_n) begin
            h_cnt     <= 10'd0;
            v_cnt     <= 10'd0;
            frame_cnt <= 9'd0;
        end else begin
            if (h_last) begin
                h_cnt <= 10'd0;
                v_cnt <= v_next;
            end else begin
                h_cnt <= h_cnt + 10'd1;
            end

            if (frame_tick) begin
                frame_cnt <= frame_cnt + 9'd1;
            end
        end
    end

    wire [6:0] scroll_z    = ui_reg[5] ? {frame_cnt[5:0], 1'b0} : frame_cnt[6:0];
    wire [1:0] auto_m      = (frame_cnt[8:7] == 2'b11) ? 2'b00 : frame_cnt[8:7];
    wire [1:0] active_mode = (ui_reg[1:0] == 2'b11) ? auto_m : ui_reg[1:0];

    // -------------------------------------------------------------------------
    // 2. Zero-Adder Figure-8 Camera Sway (320x240 space)
    // -------------------------------------------------------------------------
    wire [5:0] tx = frame_cnt[6] ? ~frame_cnt[5:0] : frame_cnt[5:0]; // 0..63
    wire [4:0] ty = frame_cnt[5] ? ~frame_cnt[4:0] : frame_cnt[4:0]; // 0..31 (2x freq)
    wire [7:0] cx = ui_reg[7] ? {2'b10,  tx} : 8'd160;               // 128..191
    wire [7:0] cy = ui_reg[7] ? {3'b011, ty} : 8'd120;               // 96..127

    // -------------------------------------------------------------------------
    // 3. H-Blank 8-Cycle 4096/dy Divider & Sub-Only 12-Bit u_acc Stepper
    // -------------------------------------------------------------------------
    wire [8:0] dy_s_next   = v_next[9:1] - {1'b0, cy};
    wire [7:0] dy_abs_next = dy_s_next[8] ? ~dy_s_next[7:0] : dy_s_next[7:0];

    reg  [7:0] div_rem;
    reg  [7:0] inv_dy;  // floor(4096 / dy_div), dy_div >= 17 -> max 240
    reg [11:0] u_acc;   // 12-bit modular accumulator (mod 4096), sub-only

    wire [7:0] div_d     = (dy_abs_next < 8'd17) ? 8'd17 : dy_abs_next;
    wire [8:0] div_trial = {div_rem, 1'b0};
    wire [9:0] div_sub   = {1'b0, div_trial} - {2'b00, div_d};
    wire       div_ge    = ~div_sub[9];

    wire h_init  = (h_cnt == 10'd640);    // Start of H-Blank
    wire div_run = (h_cnt[9:3] == 7'd81); // 648..655 (8-cycle restoring div)
    wire u_prep  = (h_cnt[9:3] == 7'd82); // 656..663 (8-cycle -cx * (inv_dy>>1))
    wire u_inv   = (h_cnt == 10'd664);    // Invert -> +cx * (inv_dy>>1) - 1

    reg cx_bit;
    always @* begin
        case (h_cnt[2:0])
            3'd0: cx_bit = cx[7];
            3'd1: cx_bit = cx[6];
            3'd2: cx_bit = cx[5];
            3'd3: cx_bit = cx[4];
            3'd4: cx_bit = cx[3];
            3'd5: cx_bit = cx[2];
            3'd6: cx_bit = cx[1];
            3'd7: cx_bit = cx[0];
        endcase
    end

    wire [11:0] u_lhs  = u_prep ? {u_acc[10:0], 1'b0} : u_acc;
    wire [11:0] u_rhs  = (u_prep && !cx_bit) ? 12'd0 : {5'd0, inv_dy[7:1]};
    wire [11:0] u_next = u_lhs - u_rhs;

    always @(posedge clk) begin
        if (!rst_n) begin
            div_rem <= 8'd0;
            inv_dy  <= 8'd34;
            u_acc   <= 12'd0;
        end else begin
            if (h_init) begin
                div_rem <= 8'd16; // 4096 >> 8 for 8-cycle div (div_d >= 17)
                inv_dy  <= 8'd0;
                u_acc   <= 12'd0;
            end else begin
                if (div_run) begin
                    div_rem <= div_ge ? div_sub[7:0] : div_trial[7:0];
                    inv_dy  <= {inv_dy[6:0], div_ge};
                end
                if (u_inv) begin
                    u_acc <= ~u_acc;
                end else if (u_prep || (h_vis && h_cnt[0])) begin
                    u_acc <= u_next;
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // 4. STAGE 1: 4-Walled Perspective Projection -> Mid-Pipeline Registers
    // -------------------------------------------------------------------------
    wire [8:0] dy_s_9  = v_cnt[9:1] - {1'b0, cy};
    wire       dy_neg  = dy_s_9[8];
    wire [7:0] dy_abs  = dy_neg ? ~dy_s_9[7:0] : dy_s_9[7:0];

    wire [8:0] dx_s_9  = h_cnt[9:1] - {1'b0, cx};
    wire [7:0] abs_dx  = dx_s_9[8] ? ~dx_s_9[7:0] : dx_s_9[7:0];
    wire       is_wall = (abs_dx > dy_abs);

    reg [1:0] ex;
    reg [3:0] mx;
    always @* begin
        if (abs_dx[7]) begin
            ex = 2'd3; mx = abs_dx[6:3];
        end else if (abs_dx[6]) begin
            ex = 2'd2; mx = abs_dx[5:2];
        end else if (abs_dx[5]) begin
            ex = 2'd1; mx = abs_dx[4:1];
        end else begin
            ex = 2'd0; mx = abs_dx[3:0];
        end
    end

    reg [4:0] r_lo;
    always @* begin
        case (mx)
            4'd0:  r_lo = 5'd31;
            4'd1:  r_lo = 5'd28;
            4'd2:  r_lo = 5'd25;
            4'd3:  r_lo = 5'd22;
            4'd4:  r_lo = 5'd19;
            4'd5:  r_lo = 5'd17;
            4'd6:  r_lo = 5'd15;
            4'd7:  r_lo = 5'd13;
            4'd8:  r_lo = 5'd11;
            4'd9:  r_lo = 5'd9;
            4'd10: r_lo = 5'd7;
            4'd11: r_lo = 5'd6;
            4'd12: r_lo = 5'd5;
            4'd13: r_lo = 5'd3;
            4'd14: r_lo = 5'd2;
            4'd15: r_lo = 5'd1;
        endcase
    end
    wire [5:0] r_smooth   = {1'b1, r_lo};
    wire [4:0] r_outer_hi = r_smooth[5:1] - {4'd0, (mx[3:2] == 2'b00) && abs_dx[2]};

    reg [6:0] z_wall;
    reg [5:0] dy_s_6;
    always @* begin
        case (ex)
            2'd3: begin z_wall = {2'b00, r_outer_hi};     dy_s_6 = dy_abs[7:2]; end
            2'd2: begin z_wall = {1'b0,  r_smooth};       dy_s_6 = dy_abs[6:1]; end
            2'd1: begin z_wall = {r_smooth, 1'b0};        dy_s_6 = dy_abs[5:0]; end
            2'd0: begin z_wall = {r_smooth[4:0], 2'b00};  dy_s_6 = {dy_abs[4:0], 1'b0}; end
        endcase
    end

    // Add-then-truncate wall vertical projection (zero broken lines)
    wire [7:0] uw_s0      = (r_lo[3] ? {1'b0, dy_s_6, 1'b0} : 8'd0)
                          + (r_lo[2] ? {2'b00, dy_s_6}      : 8'd0)
                          + {3'd0, dy_s_6[5:1]};
    wire [8:0] uw_s1      = (r_lo[4] ? {1'b0, dy_s_6, 2'b00} : 9'd0)
                          + {1'b0, uw_s0};
    wire [6:0] uw_s2_hi   = {1'b0, dy_s_6} + {1'b0, uw_s1[8:3]};
    wire [4:0] u_wall_hi  = uw_s2_hi[6] ? 5'd31 : uw_s2_hi[5:1];
    wire [5:0] u_wall_tex = dy_neg ? {1'b0, ~u_wall_hi} : {1'b1, u_wall_hi};

    wire [5:0] u_fc_tex   = {~u_acc[11], u_acc[10:6]};
    wire [5:0] u_tex_s1   = is_wall ? u_wall_tex : u_fc_tex;
    wire [6:0] z_depth_s1 = is_wall ? z_wall     : inv_dy[6:0];
    wire [6:0] v_tex_s1   = z_depth_s1 + scroll_z;
    wire [7:0] dist_s1    = is_wall ? abs_dx     : dy_abs;

    // Mid-pipeline registers (breaks critical path cleanly in half)
    reg [5:0] p_u_tex;
    reg [5:0] p_v_tex;    // Holds v_tex_s1[6:1]
    reg [7:0] p_dist;
    reg       p_wall;
    reg       p_vis;
    reg       p_hsync;
    reg       p_vsync;
    reg [3:0] p_bayer_xy; // {v_cnt[1:0], h_cnt[1:0]}

    always @(posedge clk) begin
        if (!rst_n) begin
            p_u_tex    <= 6'd0;
            p_v_tex    <= 6'd0;
            p_dist     <= 8'd0;
            p_wall     <= 1'b0;
            p_vis      <= 1'b0;
            p_hsync    <= 1'b1;
            p_vsync    <= 1'b1;
            p_bayer_xy <= 4'd0;
        end else begin
            p_u_tex    <= u_tex_s1;
            p_v_tex    <= v_tex_s1[6:1];
            p_dist     <= dist_s1;
            p_wall     <= is_wall;
            p_vis      <= video_active;
            p_hsync    <= hsync_s1;
            p_vsync    <= vsync_s1;
            p_bayer_xy <= {v_cnt[1:0], h_cnt[1:0]};
        end
    end

    // -------------------------------------------------------------------------
    // 5. Just-Intonation Audio Synth + Registered 25 MHz 1st-Order DS-DAC
    // -------------------------------------------------------------------------
    wire arp_tick = (h_cnt == 10'd656) && (v_cnt[2:0] == 3'b000); // ~3.934 kHz

    reg [7:0] arp_phase;
    reg [2:0] dsdac_acc;
    reg       audio_out;

    wire [1:0] arp_step   = ui_reg[5] ? frame_cnt[3:2] : frame_cnt[4:3];
    wire [1:0] chord_idx  = ui_reg[5] ? frame_cnt[6:5] : frame_cnt[7:6];
    wire [3:0] beat_phase = ui_reg[5] ? frame_cnt[3:0] : frame_cnt[4:1];
    wire [3:0] beat_env   = ~beat_phase;
    wire [1:0] arp_env    = ui_reg[5] ? ~frame_cnt[1:0] : ~frame_cnt[2:1];

    reg [4:0] arp_root;
    always @* begin
        case (chord_idx)
            2'b00: arp_root = 5'd14; // A3
            2'b01: arp_root = 5'd11; // F3
            2'b10: arp_root = 5'd17; // C4
            2'b11: arp_root = 5'd13; // G3
        endcase
    end
    wire [5:0] arp_add = (arp_step == 2'b01) ? {3'd0, arp_root[4:2]}
                       : (arp_step == 2'b10) ? {2'd0, arp_root[4:1]}
                                             : 6'd0;
    wire [5:0] arp_inc = (arp_step == 2'b11) ? {arp_root, 1'b0}
                                             : ({1'b0, arp_root} + arp_add);

    wire [1:0] arp_v        = (arp_phase[7:6] == 2'b00) ? arp_env : 2'd0;
    wire [1:0] bb_v         = (v_cnt[6:5] & frame_cnt[1:0]) ^ (v_cnt[8:7] & chord_idx);
    wire [2:0] audio_sample = ui_reg[6] ? 3'd0 : ({1'b0, arp_v} + {1'b0, bb_v});
    wire [3:0] dsdac_next   = {1'b0, dsdac_acc} + {1'b0, audio_sample};

    always @(posedge clk) begin
        if (!rst_n) begin
            arp_phase <= 8'd0;
            dsdac_acc <= 3'd0;
            audio_out <= 1'b0;
        end else begin
            if (arp_tick) begin
                arp_phase <= arp_phase + {2'b00, arp_inc};
            end
            dsdac_acc <= dsdac_next[2:0];
            audio_out <= ui_reg[6] ? 1'b0 : dsdac_next[3];
        end
    end

    // -------------------------------------------------------------------------
    // 6. STAGE 2: Shaders, Fog, Palettes, 4x4 Bayer -> Registered VGA Outputs
    // -------------------------------------------------------------------------
    wire       u_grid    = (p_u_tex[2:0] == 3'd0); // u_tex[4:2] == 0
    wire       v_ring    = (p_v_tex[3:0] == 4'd0); // v_tex[4:1] == 0
    wire       uv_check  = p_u_tex[3] ^ p_v_tex[4];

    // Mode 00: Neon Grid + Checkerboard
    wire       m0_grid   = u_grid || v_ring;
    wire [3:0] m0_luma   = m0_grid ? 4'd15 : (uv_check ? 4'd10 : 4'd5);
    wire       m0_accent = m0_grid ? 1'b1  : (p_wall ? ~uv_check : 1'b0);

    // Mode 01: Cyber Brick (Walls) + 2x Finer XOR Tunnel (Floor/Ceiling)
    wire [3:0] xor_hi    = p_u_tex[4:1] ^ p_v_tex[5:2];
    wire       m1_mortar = u_grid || (!uv_check && v_ring);
    wire [3:0] m1_luma   = p_wall ? (m1_mortar ? 4'd15 : {1'b1, xor_hi[3:1]})
                                  : xor_hi;
    wire       m1_accent = p_wall ? m1_mortar : (xor_hi[2] ^ xor_hi[1]);

    // Mode 10: Plasma Warp Rings
    wire [3:0] p_ph      = p_v_tex[4:1] + p_u_tex[3:0];
    wire [3:0] p_tri     = p_ph[3] ? {~p_ph[2:0], 1'b1} : {p_ph[2:0], 1'b1};
    wire [3:0] m2_luma   = v_ring ? 4'd15 : p_tri;
    wire       m2_accent = uv_check ^ v_ring;

    reg [3:0] tex_luma;
    reg       tex_accent;
    always @* begin
        case (active_mode)
            2'b00:   begin tex_luma = m0_luma; tex_accent = m0_accent; end
            2'b01:   begin tex_luma = m1_luma; tex_accent = m1_accent; end
            default: begin tex_luma = m2_luma; tex_accent = m2_accent; end
        endcase
    end

    wire [3:0] bright4   = (|p_dist[7:6]) ? 4'd15 : p_dist[5:2];
    wire       corner_ao = (&p_u_tex[5:1]) || ~(|p_u_tex[5:1]);
    wire [3:0] luma_ao   = corner_ao ? {1'b0, tex_luma[3:1]} : tex_luma;
    wire [4:0] sh_sub    = {1'b0, luma_ao} - {1'b0, ~bright4};
    wire [3:0] shade     = sh_sub[4] ? 4'd0 : sh_sub[3:0];

    wire       in_core   = (p_dist[7:4] == 4'd0);
    wire [3:0] glow4     = in_core ? (~p_dist[3:0] | {1'b0, beat_env[3:1]}) : 4'd0;
    wire [3:0] luma4     = shade | glow4;

    // 3-level 4-palette colorizer -> RGB444
    reg r_hi, r_hl, g_hi, g_hl, b_hi, b_hl;
    always @* begin
        case (ui_reg[3:2])
            2'b00: begin // Synthwave Magenta / Cyan
                r_hi = in_core || (!tex_accent && !p_wall);
                r_hl = !tex_accent && p_wall;
                g_hi = !in_core && tex_accent;
                g_hl = in_core;
                b_hi = 1'b1;
                b_hl = 1'b0;
            end
            2'b01: begin // Matrix Phosphor Green
                r_hi = 1'b0;
                r_hl = in_core || tex_accent;
                g_hi = 1'b1;
                g_hl = 1'b0;
                b_hi = 1'b0;
                b_hl = in_core || tex_accent;
            end
            2'b10: begin // Amber CRT
                r_hi = 1'b1;
                r_hl = 1'b0;
                g_hi = in_core || tex_accent;
                g_hl = 1'b1;
                b_hi = 1'b0;
                b_hl = in_core;
            end
            default: begin // Ice / Fire
                r_hi = in_core || tex_accent;
                r_hl = 1'b0;
                g_hi = in_core || !tex_accent;
                g_hl = tex_accent;
                b_hi = !in_core && !tex_accent;
                b_hl = in_core;
            end
        endcase
    end

    wire [3:0] r4 = scale3(luma4, r_hi, r_hl);
    wire [3:0] g4 = scale3(luma4, g_hi, g_hl);
    wire [3:0] b4 = scale3(luma4, b_hi, b_hl);

    // Ordered 4x4 Bayer dithering (aligned to p_bayer_xy = {y[1:0], x[1:0]})
    wire [3:0] bayer4 = {
        p_bayer_xy[2] ^ p_bayer_xy[0],
        p_bayer_xy[2],
        p_bayer_xy[3] ^ p_bayer_xy[1],
        p_bayer_xy[3]
    };
    wire b_lt5  = !bayer4[3] && (!bayer4[2] || (!bayer4[1] && !bayer4[0]));
    wire b_lt10 = !bayer4[3] || (!bayer4[2] && !bayer4[1]);
    wire b_lt15 = !(&bayer4);

    wire r_gt = r4[1] ? (r4[0] ? b_lt15 : b_lt10) : (r4[0] ? b_lt5 : 1'b0);
    wire g_gt = g4[1] ? (g4[0] ? b_lt15 : b_lt10) : (g4[0] ? b_lt5 : 1'b0);
    wire b_gt = b4[1] ? (b4[0] ? b_lt15 : b_lt10) : (b4[0] ? b_lt5 : 1'b0);

    wire [1:0] r_pre = r4[3:2] + {1'b0, ui_reg[4] && r_gt && (r4[3:2] != 2'b11)};
    wire [1:0] g_pre = g4[3:2] + {1'b0, ui_reg[4] && g_gt && (g4[3:2] != 2'b11)};
    wire [1:0] b_pre = b4[3:2] + {1'b0, ui_reg[4] && b_gt && (b4[3:2] != 2'b11)};

    reg [1:0] r_out;
    reg [1:0] g_out;
    reg [1:0] b_out;
    reg       hsync;
    reg       vsync;

    always @(posedge clk) begin
        if (!rst_n) begin
            r_out <= 2'b00;
            g_out <= 2'b00;
            b_out <= 2'b00;
            hsync <= 1'b1;
            vsync <= 1'b1;
        end else begin
            r_out <= p_vis ? r_pre : 2'b00;
            g_out <= p_vis ? g_pre : 2'b00;
            b_out <= p_vis ? b_pre : 2'b00;
            hsync <= p_hsync;
            vsync <= p_vsync;
        end
    end

    // -------------------------------------------------------------------------
    // 7. Exact TinyTapeout Pin Mapping & Lint Tie-Off
    // -------------------------------------------------------------------------
    assign uo_out  = {hsync, b_out[0], g_out[0], r_out[0], vsync, b_out[1], g_out[1], r_out[1]};
    assign uio_oe  = 8'b1000_0000;
    assign uio_out = {audio_out, 7'b000_0000};

    wire _unused = &{
        ena,
        uio_in,
        div_sub[8],
        uw_s1[2:0],
        uw_s2_hi[0],
        v_tex_s1[0],
        beat_env[0],
        1'b0
    };

endmodule

`default_nettype wire