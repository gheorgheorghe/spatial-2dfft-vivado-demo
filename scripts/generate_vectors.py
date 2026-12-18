#!/usr/bin/env python3
"""
Generate synthetic quarter-wavelength (d = lambda/4) 16x16 planar phased-array
complex IQ snapshots zero-padded to 64x64 for Vivado 2D Spatial FFT verification.

Outputs:
  - sim/stim_s{0,1,2}.hex : 4096 lines of 32-bit hex ({Q_s16, I_s16}) per scenario
  - sim/golden_reference.json : exact NumPy 2D FFT golden outputs & metadata
"""
import json
import math
from pathlib import Path
import numpy as np

OUT_DIR = Path(__file__).resolve().parent.parent / "sim"
OUT_DIR.mkdir(parents=True, exist_ok=True)

N_ELEM = 16       # 16x16 active planar array elements
N_FFT  = 64       # 64x64 zero-padded 2D spatial FFT
D_OVER_LAM = 0.25 # quarter-wavelength spacing (d = lambda/4)
SCALE_Q15 = 32767.0
RNG = np.random.default_rng(42)

# Scenarios (theta_deg = elevation from broadside, phi_deg = azimuth in XY plane)
SCENARIOS = [
    {
        "id": "s0",
        "name": "Single Off-Axis Drone",
        "desc": "One plane wave at theta=25 deg, phi=40 deg with AWGN (-28 dB/elem). Confirms exact peak localization and Hann sidelobe structure.",
        "targets": [
            {"label": "Drone A", "theta_deg": 25.0, "phi_deg": 40.0, "amp": 0.45, "phase_rad": 0.3}
        ],
        "noise_sigma": 0.018,
    },
    {
        "id": "s1",
        "name": "Two Unequal Drones in Noise",
        "desc": "Strong primary target (0 dB) plus a weaker -10 dB secondary drone on the opposite quadrant. Verifies fixed-point dynamic range and multi-emitter separation.",
        "targets": [
            {"label": "Drone 1 (0 dB)",   "theta_deg": 30.0, "phi_deg": 35.0,   "amp": 0.42, "phase_rad": 0.0},
            {"label": "Drone 2 (-10 dB)", "theta_deg": 45.0, "phi_deg": -125.0, "amp": 0.133, "phase_rad": 1.1},
        ],
        "noise_sigma": 0.015,
    },
    {
        "id": "s2",
        "name": "Near-Horizon Emitter & Visible-Space Boundary",
        "desc": "Grazing emitter at theta=72 deg, phi=160 deg plus a weak boresight return (-12 dB). Confirms the target sits just inside the u^2+v^2=1 visible circle while the outer 80% of the lambda/4 FFT grid stays evanescent noise.",
        "targets": [
            {"label": "Horizon Emitter", "theta_deg": 72.0, "phi_deg": 160.0, "amp": 0.44, "phase_rad": -0.7},
            {"label": "Weak Boresight",  "theta_deg": 6.0,  "phi_deg": -45.0, "amp": 0.11, "phase_rad": 0.8},
        ],
        "noise_sigma": 0.015,
    },
    {
        "id": "s3",
        "name": "5-Drone Swarm (Multi-Target Resolution & Dynamic Range)",
        "desc": "Five simultaneous drones spanning all four quadrants across a 12 dB power range, including a closely spaced lead/wingman pair testing Hann-tapered angular resolution and zero-overflow fixed-point scaling.",
        "targets": [
            {"label": "Swarm Lead (0 dB)",    "theta_deg": 22.0, "phi_deg": 30.0,   "amp": 0.28, "phase_rad": 0.2},
            {"label": "Wingman (-3 dB)",      "theta_deg": 46.0, "phi_deg": 62.0,   "amp": 0.20, "phase_rad": -1.1},
            {"label": "Flanker W (-6 dB)",    "theta_deg": 42.0, "phi_deg": 155.0,  "amp": 0.14, "phase_rad": 2.0},
            {"label": "Flanker S (-9 dB)",    "theta_deg": 52.0, "phi_deg": -110.0, "amp": 0.10, "phase_rad": -0.4},
            {"label": "Scout (-12 dB)",       "theta_deg": 38.0, "phi_deg": -32.0,  "amp": 0.07, "phase_rad": 1.5},
        ],
        "noise_sigma": 0.012,
    },
]

# 2D Hann window over the 16x16 active aperture
w1d = np.hanning(N_ELEM)
w2d = np.outer(w1d, w1d)

# Element indices (row = y, col = x)
yy, xx = np.meshgrid(np.arange(N_ELEM), np.arange(N_ELEM), indexing="ij")

# Spatial frequency axes after fftshift:
# Since phase of incident plane wave from (u, v) is exp(-j * 2*pi * (d/lam) * (x*u + y*v)),
# the forward 2D FFT (sum x[y,x] exp(-j 2*pi (ky*y + kx*x)/N)) peaks at:
#   kx/N = -(d/lam)*u  =>  u = -(1/(d/lam)) * (k_shifted / N)
# Using +j phase convention on RX steering (or conjugate convention exp(+j 2*pi (d/lam)*(x*u + y*v))):
# Let's use exp(+j 2*pi (d/lam)*(x*u + y*v)) so forward FFT peaks directly at +u, +v!
# (In standard radar convention, a wave arriving from +u has phase exp(+j k_0 d n u) relative to origin.)

golden = {
    "n_elem": N_ELEM,
    "n_fft": N_FFT,
    "d_over_lambda": D_OVER_LAM,
    "fft_scale_total": 64.0,  # 8 (row) * 8 (col)
    "u_axis": (np.fft.fftshift(np.fft.fftfreq(N_FFT)) / D_OVER_LAM).tolist(),
    "v_axis": (np.fft.fftshift(np.fft.fftfreq(N_FFT)) / D_OVER_LAM).tolist(),
    "scenarios": [],
}

for sc in SCENARIOS:
    iq_elem = np.zeros((N_ELEM, N_ELEM), dtype=np.complex128)
    target_meta = []
    for t in sc["targets"]:
        th = math.radians(t["theta_deg"])
        ph = math.radians(t["phi_deg"])
        u0 = math.sin(th) * math.cos(ph)
        v0 = math.sin(th) * math.sin(ph)
        # Plane-wave spatial signature across the lambda/4 2D grid
        iq_elem += t["amp"] * np.exp(1j * (2.0 * np.pi * D_OVER_LAM * (xx * u0 + yy * v0) + t["phase_rad"]))
        target_meta.append({**t, "u": u0, "v": v0})

    # Add complex circular AWGN
    sigma = sc["noise_sigma"] / math.sqrt(2.0)
    iq_elem += RNG.normal(0.0, sigma, iq_elem.shape) + 1j * RNG.normal(0.0, sigma, iq_elem.shape)

    # Zero-pad RAW unwindowed 16x16 array to 64x64 (2D Hann taper is applied on-FPGA in rtl/axis_hann_window_64x64.v!)
    iq_pad = np.zeros((N_FFT, N_FFT), dtype=np.complex128)
    iq_pad[:N_ELEM, :N_ELEM] = iq_elem

    # Quantize raw unwindowed IQ to signed 16-bit Q1.15
    i_q15 = np.clip(np.round(iq_pad.real * SCALE_Q15), -32768, 32767).astype(np.int16)
    q_q15 = np.clip(np.round(iq_pad.imag * SCALE_Q15), -32768, 32767).astype(np.int16)

    # Write row-major 32-bit hex stimulus: [31:16]=Q, [15:0]=I (raw unwindowed)
    hex_path = OUT_DIR / f"stim_{sc['id']}.hex"
    with open(hex_path, "w") as f:
        for r in range(N_FFT):
            for c in range(N_FFT):
                word = ((int(q_q15[r, c]) & 0xFFFF) << 16) | (int(i_q15[r, c]) & 0xFFFF)
                f.write(f"{word:08x}\n")

    # Compute floating-point golden 2D FFT: apply ideal float64 2D Hann window to the
    # quantized Q1.15 array input, then fft2 / 64 (matching on-FPGA Hann + /8 row + /8 col)
    w2d_pad = np.zeros((N_FFT, N_FFT), dtype=np.float64)
    w2d_pad[:N_ELEM, :N_ELEM] = w2d
    iq_q_float = (i_q15.astype(np.float64) + 1j * q_q15.astype(np.float64)) * w2d_pad
    # Note: Hardware pipeline does:
    #   Row FFT along axis=1 (x -> kx) -> Transpose -> Col FFT along axis=0 (y -> ky)
    #   Output stream order is column-major of F[ky, kx], i.e., outer loop kx=0..63, inner loop ky=0..63!
    fft2_ref = np.fft.fft2(iq_q_float) / 64.0
    pwr_ref = (fft2_ref.real ** 2 + fft2_ref.imag ** 2)

    # Shifted heatmap [ky_shifted, kx_shifted] (rows=v, cols=u)
    pwr_shifted = np.fft.fftshift(pwr_ref)
    pwr_db = 10.0 * np.log10(np.maximum(pwr_shifted, 1e-6))

    peak_idx = np.unravel_index(np.argmax(pwr_shifted), pwr_shifted.shape)
    u_axis = np.array(golden["u_axis"])
    v_axis = np.array(golden["v_axis"])
    peak_u = float(u_axis[peak_idx[1]])
    peak_v = float(v_axis[peak_idx[0]])

    print(f"[{sc['id']}] {sc['name']}: max|I,Q|={max(np.abs(i_q15).max(), np.abs(q_q15).max())}, "
          f"peak_ref(u={peak_u:+.3f}, v={peak_v:+.3f}), max_pwr={pwr_ref.max():.1f}")

    golden["scenarios"].append({
        "id": sc["id"],
        "name": sc["name"],
        "desc": sc["desc"],
        "targets": target_meta,
        "noise_sigma": sc["noise_sigma"],
        "peak_u_ref": peak_u,
        "peak_v_ref": peak_v,
        "pwr_unshifted_ref": pwr_ref.tolist(), # shape [64][64] = [ky][kx]
        "pwr_shifted_db_ref": pwr_db.tolist(),
    })

with open(OUT_DIR / "golden_reference.json", "w") as f:
    json.dump(golden, f)

print(f"Wrote 3 stimulus files and golden_reference.json to {OUT_DIR}")
