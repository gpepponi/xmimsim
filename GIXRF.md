# Grazing incidence XRF (GIXRF / TXRF) in XMI-MSIM

This branch adds a wave-optical description of the primary beam to XMI-MSIM,
so that grazing incidence and total reflection XRF can be simulated
correctly. This covers:

- X-ray standing waves above the surface and inside layers,
- the evanescent field below the critical angle,
- any mixture of the two in layered materials,
- rough interfaces.

## Physics

The model follows D.K.G. de Boer, *Phys. Rev. B* **44**, 498 (1991). The
implementation is in the same spirit as GIMPy (F. Brigidi, G. Pepponi,
*X-Ray Spectrom.* **46**, 116 (2017)).

For a photon of energy *E* hitting the surface at glancing angle φ, the
field in layer *j* is the sum of a transmitted (downward) wave and a
reflected (upward) wave:

    E_j(u) = A_j exp(+i kz_j u) + B_j exp(-i kz_j u)
    kz_j   = k sqrt(n_j² - cos² φ)
    n_j    = 1 - δ_j + i β_j

Here *u* is the depth below the top of layer *j*.

The solver works as follows:

- **Reflectivity:** a Parratt recursion runs from the bottom vacuum upwards.
- **Amplitudes:** they are then propagated downwards.
- **Fresnel coefficients:** s-polarisation is used. At grazing angles, s and
  p differ only by O(δ).
- **Roughness:** each interface can carry an rms roughness σ through the
  Névot–Croce factors:
  - reflection: `r → r·exp(-2 kz_j kz_{j+1} σ²)`
  - transmission: `t → t·exp((kz_j - kz_{j+1})² σ²/2)`

The absorbed-power density, normalised to the incident power per unit
illuminated area, is

    dP/du = k² Im(n_j²) |E_j(u)|² / kz_0

This is integrated analytically, as exponential terms plus an interference
term.

### Coupling to the Monte Carlo

The density dP/du is used as the probability density of the **first
interaction** of every source photon. It replaces the Beer–Lambert
sampling along the incident direction.

| Mode | What happens at the first interaction |
| --- | --- |
| Variance reduction (default) | The interaction is forced. The weight is multiplied by the absorbed fraction A = Σ_j A_j, which equals 1 − R − T for smooth interfaces. The layer is chosen with probability A_j/A, and the depth by inverting the analytic cumulative distribution. |
| Brute force | The photon is reflected specularly with probability R, transmitted with probability T, and absorbed otherwise. |

For Rayleigh and Compton scattering at that first site, the incoming
direction is drawn as either the downward or the upward plane wave,
weighted by their local intensities. Photoabsorption and fluorescence are
isotropic, so this choice doesn't affect them.

Everything after the first interaction is regular XMI-MSIM:

- secondary and tertiary fluorescence, scattering, cascades,
- detector forcing (variance reduction), escape peaks and pile-up,
- detector response.

The beam footprint and the detector field of view are also handled by the
Monte Carlo, because photons start where the real beam hits the surface.

### Optical constants

- **δ:** taken from xraylib, Σ w (Z + f′(E)) / A, the same as
  `Refractive_Index_Re`.
- **β:** taken from the **same** total attenuation coefficients that the
  Monte Carlo uses (`CS_Total_Kissel`). This keeps the field model and the
  transport consistent.
- **Optional f1/f2 override:** `--gixrf-nff-dir=DIR` loads
  `DIR/<symbol>.nff` tables (Henke/CXRO format, with E in eV, f1 and f2).
  For each element that has a table, both δ and β come from f1 and f2. This
  is useful near absorption edges.

### Large-angle limit

At large angles the model reduces exactly to the standard behaviour.
For a 0.5 mm Si wafer at 300 mrad, the GIXRF depth quantiles match
Beer–Lambert to better than 10⁻⁶ (see `tests/test-gixrf-field.F90`).

## Usage

```
xmimsim --enable-gixrf sample.xmsi
xmimsim --enable-gixrf --gixrf-nff-dir=/path/to/henke sample.xmsi
```

### Interface roughness

Roughness is an optional new per-layer element, in **cm**, which is the
same unit as `thickness`. It is the roughness of the **top** interface of
that layer:

```xml
<layer>
  <element><atomic_number>28</atomic_number><weight_fraction>100</weight_fraction></element>
  <density>8.9</density>
  <thickness>2e-6</thickness>
  <roughness>5e-8</roughness>   <!-- 0.5 nm -->
</layer>
```

The element is optional, and it is only written when it is non-zero.
Existing files therefore stay valid, and older XMI-MSIM versions can still
read files without roughness.

### Geometry

The beam travels along +z. The glancing angle is φ = asin(n·ẑ), where n is
`n_sample_orientation`. For example, φ = 2 mrad with the detector looking
straight down onto the surface:

```
n_sample_orientation   = (0, cos φ, sin φ)
p_detector_window      = (0, 0, d_sample_source) - h · n
n_detector_orientation = n
```

Keep the slits small, so that the beam divergence (slit / d_source_slit)
is well below the angular structure you want to resolve.

For an angular scan, run one input file per angle (scripted), or use the
GUI batch mode with an XPath on `n_sample_orientation` (and on
`p_detector_window`).

### Field diagnostics: `xmimsim-gixrf`

`xmimsim-gixrf` uses the same solver as the simulation:

```
xmimsim-gixrf -e 17.479 --angle-start 0.1 --angle-end 8 --angle-step 0.02 sample.xmsi
     -> CSV: angle_mrad, R, T, A_layer1..N   (XRR curve + absorbed fraction per layer)
xmimsim-gixrf -e 17.479 -p 2.5 --z-min -20 --z-max 50 --z-step 0.1 sample.xmsi
     -> CSV: z_nm, |E|², dP/dz               (standing wave / evanescent profile)
```

## Limitations and possible next steps

- **Gas layers:** all sample layers are part of the optical stack. Don't put
  an air layer in `composition`; use the excitation and detector absorbers
  instead. A warning is printed if a layer has density < 0.01 g/cm³.
- **Grazing exit (GEXRF):** this isn't included. Fluorescence leaving the
  sample at grazing angles is still attenuated along straight lines,
  without the reciprocal standing-wave factor. With the usual
  detector-normal-to-surface geometry this doesn't matter.
- **Polarisation and refraction:**
  - Only s-polarisation is used for the Fresnel coefficients.
  - Refraction of the lateral position is ignored, which is negligible
    compared with the footprint.
- **Bottom interface:** the bottom of the last layer is treated as smooth.
- **GUI:** it doesn't expose roughness or the GIXRF switch yet. The GIXRF
  switch is passed through `xmi_main_options`/`xmi_job`. Editing a layer in
  the GUI layer dialog resets its roughness to 0.

## Validation

Validation is done by `tests/test-gixrf-field.F90`, which runs under
`make check`. It covers:

- **Single interface:** reflectivity matches the analytic Fresnel result.
- **Energy conservation:** |R + T + A − 1| < 10⁻¹⁰ in smooth multilayers.
- **Depth sampling:** inverting the cumulative distribution returns the
  requested quantile.
- **Large angles:** the result agrees with Beer–Lambert, as described above.
- **Roughness:** the σ → 0 limit equals the smooth result, and roughness
  damps R.
- **Total reflection:** below the critical angle, the evanescent
  penetration is under 20 nm.

The solver was also compared with an independent characteristic-matrix
(Abelès) implementation. Agreement was within 10⁻⁸ relative for R, |E(z)|²
and the per-layer absorption, over 0.3–300 mrad for Si and Ni/C/Si stacks.
