<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

**3D Perspective VGA Tunnel & Synth** is a zero-framebuffer, multiplier-free demoscene ASIC designed for a single 1×1 TinyTapeout tile. Racing the beam at **25.175 MHz** (`640×480 @ 60 Hz` VGA), it generates a real-time 4-walled 3D perspective corridor on the fly alongside frame-synced procedural audio—using only **74 flip-flops**, zero SRAM, zero hardware multipliers (`*`), and zero combinational dividers (`/` or `%`).

### Architecture Highlights
- **H-Blank Bit-Serial `1/dy` Divider (Floor & Ceiling):** During Horizontal Blanking, an 8-cycle bit-serial restoring divider computes `inv_dy = floor(4096 / |y - cy|)` for the upcoming scanline. A single-subtractor 12-bit modular accumulator (`u_acc`) is pre-loaded via an 8-cycle shift-subtract (`-cx * (inv_dy >> 1)`) + bitwise invert and stepped across the visible scanline with zero multipliers.
- **4-Walled Perspective Engine (Left & Right Walls):** When `|x - cx| > |y - cy|`, a 4-octave leading-one priority normalizer indexes a 16-entry × 5-bit mantissa reciprocal LUT with outer-wall depth interpolation (`4096 / |dx|`) and an add-then-truncate 3-tap wall vertical projection—producing solid, unbroken lines that lock seamlessly with the floor and ceiling at all four 90° corridor corners.
- **Zero-Adder Figure-8 Camera Sway:** Folded triangle waves locked to `frame_cnt` (1:2 horizontal-to-vertical ratio) smoothly move the vanishing point `(cx, cy)` during V-Blank with zero LUTs or extra flip-flops.
- **Procedural Shaders, Fog & 4×4 Ordered Bayer Dithering:** Three live texture modes (Neon Grid + Checkerboard, Cyber Brick + XOR Tunnel, Plasma Warp Rings) are shaded with inverse-Z distance fog, perspective corner ambient occlusion, and a beat-pulsing horizon core into internal `RGB444`. An algebraic 4×4 Bayer matrix (2 XOR gates, shared channel thresholds, zero ROM) dithers `RGB444` down to Tiny VGA `RGB222` at full `640×480` resolution with registered RGB outputs strictly zeroed during blanking.
- **Frame-Synced Audio Synth & Delta-Sigma DAC:** Clocked from the HSYNC pulse, a 4-chord Just-Intonation Synthwave arpeggiator (`Am–F–C–G`) mixes with a zero-FF Bytebeat groove derived from `{frame_cnt, v_cnt}` so the music tempo and horizon core pulse stay locked. The mix drives a 25.175 MHz 1st-order Delta-Sigma DAC on `uio_out[7]`.

## How to test

1. Set the clock to **25.175 MHz** (`clk`) and pulse `rst_n` low to reset.
2. Connect a **Tiny VGA Pmod** to `uo_out[7:0]` and a 640×480 @ 60 Hz VGA monitor.
3. *(Optional)* Connect an **Audio Pmod** (or simple RC low-pass filter + amplifier/speaker) to `uio_out[7]`.
4. Toggle `ui_in[7:0]` live to control the visuals and synth:

| Input | Function | Options |
|---|---|---|
| `ui_in[1:0]` | **Texture Mode** | `00` Neon Grid + Checkerboard, `01` Cyber Brick + XOR Tunnel, `10` Plasma Warp Rings, `11` Auto-Cycle |
| `ui_in[3:2]` | **Color Palette** | `00` Synthwave Magenta/Cyan, `01` Matrix Phosphor Green, `10` Amber CRT, `11` Ice/Fire |
| `ui_in[4]` | **4×4 Bayer Dithering** | `0` OFF, `1` ON |
| `ui_in[5]` | **Speed / Turbo** | `0` Normal (112.5 BPM), `1` 2× Hyperdrive (225 BPM) |
| `ui_in[6]` | **Audio Mute** | `0` Sound ON, `1` Muted |
| `ui_in[7]` | **Camera Sway** | `0` Centered, `1` Figure-8 motion |

## External hardware

- **Tiny VGA Pmod** on `uo_out[7:0]` + 640×480 VGA monitor.
- **Audio Pmod** *(optional)* on `uio_out[7]` for 1-bit Delta-Sigma audio playback.
