`default_nettype none

// =============================================================================
// TinyTapeout 1x1 Tile (v11 Demoscene Edition for GF180):
// 60 FPS Twisting 3D Tunnel + 4-Voice Synthwave Engine + Audio-Reactive HUD
// - 2-stage pipelined pixel datapath + registered inputs/outputs (25.175 MHz)
// - Seamless 4-wall corkscrew twist, 4 procedural shaders, 4 palettes, 4x4 Bayer
// - Beat-synced shockwave ring, 3D warp sparks, 8-bar mirrored LED VU HUD
// - 4-voice synth (PWM Arp, Sidechain Sub-Bass, Pitch-Sweep Kick, LFSR Drums)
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
    reg [2:0] uio_reg;
    always @(posedge clk) begin
        if (!rst_n) begin
            ui_reg  <= 8'd0;
            uio_reg <= 3'd0;
        end else begin
            ui_reg  <= ui_in;
            uio_reg <= uio_in[2:0];
        end
    end

    wire       manual_en = ui_reg[0];
    wire [1:0] man_mode  = ui_reg[2:1];
    wire [1:0] man_pal   = ui_reg[4:3];
    wire       fast_mode = ui_reg[5];
    wire       mute_en   = ui_reg[6];
    wire       clean_en  = ui_reg[7];
    wire       no_dither = uio_reg[0];
    wire       scan_en   = uio_reg[1];
    wire       freeze_en = uio_reg[2];

    // -------------------------------------------------------------------------
    // 1. Exact Standard 640x480 @ 60 Hz VGA Timing (800x525) & 10-Bit Frame Cnt
    // -------------------------------------------------------------------------
    reg [9:0] h_cnt;
    reg [9:0] v_cnt;
    reg [9:0] frame_cnt;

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
            frame_cnt <= 10'd0;
        end else begin
            if (h_last) begin
                h_cnt <= 10'd0;
                v_cnt <= v_next;
            end else begin
                h_cnt <= h_cnt + 10'd1;
            end

            if (frame_tick && !freeze_en) begin
                frame_cnt <= frame_cnt + 10'd1;
            end
        end
    end

    wire [6:0] scroll_z    = fast_mode ? {frame_cnt[5:0], 1'b0} : frame_cnt[6:0];
    wire [1:0] auto_mode   = frame_cnt[9:8];
    wire [1:0] auto_pal    = frame_cnt[9:8] + {1'b0, frame_cnt[7]};
    wire [1:0] active_mode = manual_en ? man_mode : auto_mode;
    wire [1:0] active_pal  = manual_en ? man_pal  : auto_pal;

    // -------------------------------------------------------------------------
    // 2. Centered Figure-8 Camera Sway (320x240 space)
    // -------------------------------------------------------------------------
    wire [5:0] tx = frame_cnt[6] ? ~frame_cnt[5:0] : frame_cnt[5:0]; // 0..63
    wire [4:0] ty = frame_cnt[5] ? ~frame_cnt[4:0] : frame_cnt[4:0]; // 0..31 (2x freq)
    wire [7:0] cx = !clean_en ? {2'b10, tx}                : 8'd160; // 128..191
    wire [7:0] cy = !clean_en ? (8'd104 + {3'd0, ty})      : 8'd120; // 104..135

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
    // 4. 4-Voice Synthwave Audio Engine + Registered 25 MHz 4-Bit DS-DAC
    //    (Runs at ~3.934 kHz arp_tick / 31.47 kHz line_tick -> low routing load)
    // -------------------------------------------------------------------------
    wire line_tick = (h_cnt == 10'd656);                         // ~31.47 kHz
    wire arp_tick  = line_tick && (v_cnt[2:0] == 3'b000);        // ~3.934 kHz

    reg [8:0] arp_phase;
    reg [8:0] bass_phase;
    reg [6:0] kick_phase;
    reg [9:0] lfsr;
    reg [3:0] dsdac_acc;
    reg       audio_out;

    wire [1:0] arp_step   = fast_mode ? frame_cnt[3:2] : frame_cnt[4:3];
    wire [2:0] chord_idx  = fast_mode ? frame_cnt[8:6] : frame_cnt[9:7];
    wire [3:0] beat_phase = fast_mode ? frame_cnt[3:0] : frame_cnt[4:1];
    wire [3:0] beat_env   = ~beat_phase;

    // 8-Bar Synthwave Progression: Am - F - C - G - Am - F - Dm - E
    reg [5:0] arp_root;
    reg       is_minor;
    always @* begin
        case (chord_idx)
            3'd0: begin arp_root = 6'd29; is_minor = 1'b1; end // A3 minor
            3'd1: begin arp_root = 6'd23; is_minor = 1'b0; end // F3 major
            3'd2: begin arp_root = 6'd34; is_minor = 1'b0; end // C4 major
            3'd3: begin arp_root = 6'd26; is_minor = 1'b0; end // G3 major
            3'd4: begin arp_root = 6'd29; is_minor = 1'b1; end // A3 minor
            3'd5: begin arp_root = 6'd23; is_minor = 1'b0; end // F3 major
            3'd6: begin arp_root = 6'd38; is_minor = 1'b1; end // D4 minor
            3'd7: begin arp_root = 6'd43; is_minor = 1'b0; end // E4 major
        endcase
    end

    // Voice 1: Just-Intonation PWM Arpeggio
    wire [6:0] arp_3rd = {1'b0, arp_root} + {3'd0, arp_root[5:2]}
                       - (is_minor ? {5'd0, arp_root[5:4]} : 7'd0);
    wire [6:0] arp_5th = {1'b0, arp_root} + {2'd0, arp_root[5:1]};
    reg  [6:0] arp_inc;
    always @* begin
        case (arp_step)
            2'b00: arp_inc = {1'b0, arp_root};
            2'b01: arp_inc = arp_3rd;
            2'b10: arp_inc = arp_5th;
            2'b11: arp_inc = {arp_root, 1'b0};
        endcase
    end

    wire [1:0] arp_env = fast_mode ? ~frame_cnt[1:0] : ~frame_cnt[2:1];
    wire [2:0] pwm_th  = {1'b0, frame_cnt[5:4]} + 3'd1;
    wire [1:0] arp_v   = (arp_phase[8:6] < pwm_th) ? arp_env : 2'd0;

    // Voice 2: Sidechain-Pumped Sawtooth Sub-Bass (1 Octave Below Root)
    wire [1:0] bass_env = (beat_phase[3:2] == 2'b00) ? 2'd1
                        : (beat_phase[1] ? 2'd2 : 2'd3);
    wire [2:0] bass_v   = (bass_phase[8] ? {1'b0, bass_env}    : 3'd0)
                        + (bass_phase[7] ? {2'b00, bass_env[1]} : 3'd0);

    // Voice 3: Pitch-Sweeping 808-Style Kick Drum
    wire       kick_on  = (beat_phase[3:2] == 2'b00);
    wire [1:0] kick_env = kick_on ? ~beat_phase[1:0] : 2'd0;
    wire [2:0] kick_v   = (kick_on && kick_phase[6]) ? {kick_env, 1'b0} : 3'd0;

    // Voice 4: Crisp 31.5 kHz Galois LFSR Snare & Hi-Hat
    wire       snare_on = (beat_phase[3:1] == 3'b100); // Beats 8..9
    wire       hat_on   = (beat_phase[1:0] == 2'b00) && (beat_phase != 4'd0);
    wire [1:0] perc_env = snare_on ? (beat_phase[0] ? 2'd2 : 2'd3)
                        : (hat_on  ? 2'd1 : 2'd0);
    wire [2:0] perc_v   = lfsr[0] ? {1'b0, perc_env} : 3'd0;

    // Mixer (Max simultaneous sum = 10 -> clean headroom in 4-bit DS-DAC)
    wire [3:0] audio_sum    = {2'b00, arp_v} + {1'b0, bass_v}
                            + {1'b0, kick_v} + {1'b0, perc_v};
    wire [3:0] audio_sample = mute_en ? 4'd0 : audio_sum;
    wire [4:0] dsdac_next   = {1'b0, dsdac_acc} + {1'b0, audio_sample};

    always @(posedge clk) begin
        if (!rst_n) begin
            arp_phase  <= 9'd0;
            bass_phase <= 9'd0;
            kick_phase <= 7'd0;
            lfsr       <= 10'h2A5;
            dsdac_acc  <= 4'd0;
            audio_out  <= 1'b0;
        end else begin
            if (arp_tick) begin
                arp_phase  <= arp_phase  + {2'b00, arp_inc};
                bass_phase <= bass_phase + {4'b0000, arp_root[5:1]};
            end
            if (!kick_on) begin
                kick_phase <= 7'd0;
            end else if (arp_tick) begin
                kick_phase <= kick_phase + {4'b0000, ~beat_phase[1:0], 1'b0} + 7'd2;
            end
            if (line_tick) begin
                // Primitive polynomial x^10 + x^7 + 1
                lfsr <= {lfsr[8:0], 1'b0} ^ (lfsr[9] ? 10'b00_1000_0001 : 10'd0);
            end
            dsdac_acc <= dsdac_next[3:0];
            audio_out <= mute_en ? 1'b0 : dsdac_next[4];
        end
    end

    // -------------------------------------------------------------------------
    // 5. STAGE 1: 4-Wall Projection + Seamless Corkscrew Twist + Sparks + HUD
    // -------------------------------------------------------------------------
    wire [8:0] dy_s_9  = v_cnt[9:1] - {1'b0, cy};
    wire       dy_neg  = dy_s_9[8];
    wire [7:0] dy_abs  = dy_neg ? ~dy_s_9[7:0] : dy_s_9[7:0];

    wire [8:0] dx_s_9  = h_cnt[9:1] - {1'b0, cx};
    wire       dx_neg  = dx_s_9[8];
    wire [7:0] abs_dx  = dx_neg ? ~dx_s_9[7:0] : dx_s_9[7:0];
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

    // Add-then-truncate wall vertical projection
    wire [7:0] uw_s0      = (r_lo[3] ? {1'b0, dy_s_6, 1'b0} : 8'd0)
                          + (r_lo[2] ? {2'b00, dy_s_6}      : 8'd0)
                          + {3'd0, dy_s_6[5:1]};
    wire [8:0] uw_s1      = (r_lo[4] ? {1'b0, dy_s_6, 2'b00} : 9'd0)
                          + {1'b0, uw_s0};
    wire [6:0] uw_s2_hi   = {1'b0, dy_s_6} + {1'b0, uw_s1[8:3]};
    wire [4:0] u_wall_hi  = uw_s2_hi[6] ? 5'd31 : uw_s2_hi[5:1];
    wire [5:0] u_wall_tex = dy_neg ? {1'b0, ~u_wall_hi} : {1'b1, u_wall_hi};
    wire [5:0] u_fc_tex   = {~u_acc[11], u_acc[10:6]};

    // Continuously oriented clockwise perimeter coordinate (0..63 per face)
    wire [5:0] u_cw_s1      = is_wall ? (dx_neg ? ~u_wall_tex : u_wall_tex)
                                      : (dy_neg ? ~u_fc_tex   : u_fc_tex);
    wire       corner_ao_s1 = (&u_cw_s1[5:1]) || ~(|u_cw_s1[5:1]);

    // Depth-proportional breathing corkscrew twist (100% seamless across corners)
    wire [7:0] dist_s1   = is_wall ? abs_dx : dy_abs;
    wire [4:0] d_far     = ~(dist_s1[7] ? 5'd31 : dist_s1[6:2]);
    wire       twist_dir = frame_cnt[8];
    wire [1:0] twist_tri = frame_cnt[7] ? ~frame_cnt[6:5] : frame_cnt[6:5];

    reg [5:0] twist_mag;
    always @* begin
        case (twist_tri)
            2'd0: twist_mag = 6'd0;
            2'd1: twist_mag = {3'd0, d_far[4:2]};
            2'd2: twist_mag = {2'd0, d_far[4:1]};
            2'd3: twist_mag = {2'd0, d_far[4:1]} + {3'd0, d_far[4:2]};
        endcase
    end

    wire [5:0] u_tex_s1   = clean_en  ? u_cw_s1
                          : twist_dir ? (u_cw_s1 + twist_mag)
                                      : (u_cw_s1 - twist_mag);
    wire [6:0] z_depth_s1 = is_wall ? z_wall : inv_dy[6:0];
    wire [6:0] v_tex_s1   = z_depth_s1 + scroll_z;

    // 2x-speed procedural 3D warp sparks streaming from vanishing core
    wire [6:0] v_spark  = z_depth_s1 + {scroll_z[5:0], 1'b0};
    wire [5:0] sp_hash  = (u_cw_s1 ^ {v_spark[3:1], v_spark[6:4]})
                        + {v_spark[5:2], 2'b00};
    wire       spark_s1 = !clean_en && (dist_s1[7:4] != 4'd0)
                       && (sp_hash == 6'b101101) && !u_cw_s1[0] && !v_spark[1];

    // Zero-Adder Cyberpunk HUD: 4 Corner Brackets + 8-Bar Mirrored Audio VU Meter
    wire h_edge      = (h_cnt[9:4] == 6'd1) || (h_cnt[9:4] == 6'd38);
    wire v_edge      = (v_cnt[9:4] == 6'd1) || (v_cnt[9:4] == 6'd28);
    wire h_arm       = (h_cnt[9:1] == 9'd8) || (h_cnt[9:1] == 9'd311);
    wire v_arm       = (v_cnt[9:1] == 9'd8) || (v_cnt[9:1] == 9'd231);
    wire hud_bracket = (h_edge && v_arm) || (v_edge && h_arm);

    wire [3:0] hud_y  = ~v_cnt[3:0]; // 0 at bottom (y=463), 15 at top (y=448)
    wire [1:0] bar_ch = h_cnt[6] ? h_cnt[5:4] : ~h_cnt[5:4];
    reg  [3:0] vu_h;
    always @* begin
        if (mute_en) begin
            vu_h = 4'd1;
        end else begin
            case (bar_ch)
                2'd0: vu_h = {kick_env, kick_on, 1'b0}; // Inner: Kick
                2'd1: vu_h = {bass_env, 2'b10};         // Mid-In: Sub-Bass
                2'd2: vu_h = {arp_env,  2'b10};         // Mid-Out: PWM Arp
                2'd3: vu_h = {perc_env, 2'b00};         // Outer: Snare/Hat
            endcase
        end
    end

    wire hud_vu    = (v_cnt[9:4] == 6'd28) && (h_cnt[9:7] == 3'b010)
                  && (h_cnt[3:1] != 3'b000) && (h_cnt[3:1] != 3'b111)
                  && !v_cnt[1] && (hud_y <= vu_h);
    wire hud_on_s1 = !clean_en && (hud_bracket || hud_vu);
    wire hud_hi_s1 = hud_vu && (hud_y[3:2] == 2'b11);

    // Mid-pipeline registers (cleanly splits 25.175 MHz critical path)
    reg [5:0] p_u_tex;
    reg [5:0] p_v_tex;    // Holds v_tex_s1[6:1]
    reg [7:0] p_dist;
    reg       p_wall;
    reg       p_corner_ao;
    reg       p_spark;
    reg       p_hud_on;
    reg       p_hud_hi;
    reg       p_vis;
    reg       p_hsync;
    reg       p_vsync;
    reg [3:0] p_bayer_xy; // {v_cnt[1:0], h_cnt[1:0]}

    always @(posedge clk) begin
        if (!rst_n) begin
            p_u_tex     <= 6'd0;
            p_v_tex     <= 6'd0;
            p_dist      <= 8'd0;
            p_wall      <= 1'b0;
            p_corner_ao <= 1'b0;
            p_spark     <= 1'b0;
            p_hud_on    <= 1'b0;
            p_hud_hi    <= 1'b0;
            p_vis       <= 1'b0;
            p_hsync     <= 1'b1;
            p_vsync     <= 1'b1;
            p_bayer_xy  <= 4'd0;
        end else begin
            p_u_tex     <= u_tex_s1;
            p_v_tex     <= v_tex_s1[6:1];
            p_dist      <= dist_s1;
            p_wall      <= is_wall;
            p_corner_ao <= corner_ao_s1;
            p_spark     <= spark_s1;
            p_hud_on    <= hud_on_s1;
            p_hud_hi    <= hud_hi_s1;
            p_vis       <= video_active;
            p_hsync     <= hsync_s1;
            p_vsync     <= vsync_s1;
            p_bayer_xy  <= {v_cnt[1:0], h_cnt[1:0]};
        end
    end

    // -------------------------------------------------------------------------
    // 6. STAGE 2: 4 Shaders, Beat Shockwave, Fog, Palettes, 4x4 Bayer -> VGA
    // -------------------------------------------------------------------------
    wire       u_grid   = (p_u_tex[2:0] == 3'd0);
    wire       v_ring   = (p_v_tex[3:0] == 4'd0);
    wire       uv_check = p_u_tex[3] ^ p_v_tex[4];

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

    // Mode 11: Quantum Circuit Conduit (Interlocking Traces + Pulsing Nodes)
    wire [2:0] m3_bus    = p_u_tex[3:1] ^ {p_v_tex[2:1], p_u_tex[4]};
    wire       m3_trc    = (p_u_tex[2:0] == 3'b100)
                        || ((p_v_tex[2:0] == 3'b000) && p_u_tex[3]);
    wire       m3_node   = (p_u_tex[2:0] == 3'b100) && (p_v_tex[2:0] == 3'b000);
    wire [3:0] m3_luma   = m3_node ? 4'd15 : (m3_trc ? 4'd12 : {1'b0, m3_bus});
    wire       m3_accent = m3_node || (m3_trc ^ p_v_tex[3]);

    reg [3:0] tex_luma;
    reg       tex_accent;
    always @* begin
        case (active_mode)
            2'b00: begin tex_luma = m0_luma; tex_accent = m0_accent; end
            2'b01: begin tex_luma = m1_luma; tex_accent = m1_accent; end
            2'b10: begin tex_luma = m2_luma; tex_accent = m2_accent; end
            2'b11: begin tex_luma = m3_luma; tex_accent = m3_accent; end
        endcase
    end

    // Distance fog, corner AO, pulsing vanishing core, beat ring, sparks & HUD
    wire [3:0] bright4   = (|p_dist[7:6]) ? 4'd15 : p_dist[5:2];
    wire [3:0] luma_ao   = p_corner_ao ? {1'b0, tex_luma[3:1]} : tex_luma;
    wire [4:0] sh_sub    = {1'b0, luma_ao} - {1'b0, ~bright4};
    wire [3:0] shade     = sh_sub[4] ? 4'd0 : sh_sub[3:0];

    wire       in_core   = (p_dist[7:4] == 4'd0);
    wire [3:0] glow4     = in_core ? (~p_dist[3:0] | {1'b0, beat_env[3:1]}) : 4'd0;
    wire       beat_ring = !clean_en && !p_dist[7]
                        && (p_dist[6:3] == beat_phase) && (p_dist[6:3] != 4'd0);

    wire [3:0] luma_fx   = shade | glow4
                         | (beat_ring ? 4'd11 : 4'd0)
                         | (p_spark   ? 4'd15 : 4'd0);
    wire [3:0] luma_scan = (scan_en && p_bayer_xy[2]) ? {1'b0, luma_fx[3:1]} : luma_fx;
    wire [3:0] luma4     = p_hud_on ? 4'd15 : luma_scan;

    wire       eff_acc   = p_hud_on ? p_hud_hi  : ((beat_ring || p_spark) ? 1'b1 : tex_accent);
    wire       eff_core  = p_hud_on ? !p_hud_hi : (in_core || p_spark);

    // 3-level 4-palette colorizer -> RGB444
    reg r_hi, r_hl, g_hi, g_hl, b_hi, b_hl;
    always @* begin
        case (active_pal)
            2'b00: begin // Synthwave Magenta / Cyan
                r_hi = eff_core || (!eff_acc && !p_wall);
                r_hl = !eff_acc && p_wall;
                g_hi = !eff_core && eff_acc;
                g_hl = eff_core;
                b_hi = 1'b1;
                b_hl = 1'b0;
            end
            2'b01: begin // Matrix Phosphor Green
                r_hi = 1'b0;
                r_hl = eff_core || eff_acc;
                g_hi = 1'b1;
                g_hl = 1'b0;
                b_hi = 1'b0;
                b_hl = eff_core || eff_acc;
            end
            2'b10: begin // Amber CRT
                r_hi = 1'b1;
                r_hl = 1'b0;
                g_hi = eff_core || eff_acc;
                g_hl = 1'b1;
                b_hi = 1'b0;
                b_hl = eff_core;
            end
            default: begin // Ice / Fire
                r_hi = eff_core || eff_acc;
                r_hl = 1'b0;
                g_hi = eff_core || !eff_acc;
                g_hl = eff_acc;
                b_hi = !eff_core && !eff_acc;
                b_hl = eff_core;
            end
        endcase
    end

    wire [3:0] r4 = scale3(luma4, r_hi, r_hl);
    wire [3:0] g4 = scale3(luma4, g_hi, g_hl);
    wire [3:0] b4 = scale3(luma4, b_hi, b_hl);

    // Ordered 4x4 Bayer dithering (ON by default; disable with uio_in[0])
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

    wire dither_on = !no_dither;
    wire [1:0] r_pre = r4[3:2] + {1'b0, dither_on && r_gt && (r4[3:2] != 2'b11)};
    wire [1:0] g_pre = g4[3:2] + {1'b0, dither_on && g_gt && (g4[3:2] != 2'b11)};
    wire [1:0] b_pre = b4[3:2] + {1'b0, dither_on && b_gt && (b4[3:2] != 2'b11)};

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
        uio_in[7:3],
        div_sub[8],
        uw_s1[2:0],
        uw_s2_hi[0],
        v_tex_s1[0],
        v_spark[0],
        d_far[0],
        beat_env[0],
        1'b0
    };

endmodule

`default_nettype wire
