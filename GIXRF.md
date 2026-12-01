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

Grazing incidence mode is part of the experiment description: add a
`<grazing_incidence>` block at the end of `<geometry>`:

```xml
<geometry>
  ...
  <slit_size>...</slit_size>
  <grazing_incidence>
    <air_path_in>3</air_path_in>    <!-- cm of ambient medium along the beam before the footprint -->
    <air_path_out>3</air_path_out>  <!-- cm along the specularly reflected beam after it -->
  </grazing_incidence>
</geometry>
```

Then run as usual:

```
xmimsim sample.xmsi
xmimsim --gixrf-nff-dir=/path/to/henke sample.xmsi
```

The command-line flags override the file:

- `--enable-gixrf` forces grazing incidence mode, with zero air paths if the
  file has no block.
- `--disable-gixrf` forces standard mode.

The output `.xmso` records the mode that was actually used. Grids cached in
the solid-angle file are kept separate for grazing incidence and standard
runs.

### Ambient air between sample and detector

Layers **above `reference_layer`** are the ambient medium (typically air).
Layers from `reference_layer` down are the sample. The ambient layers are
not part of the optical stack (n = 1), but they do interact with photons:

- **Incident beam:** it crosses `air_path_in` cm of ambient medium before the
  footprint, where it can be Rayleigh or Compton scattered or photoabsorbed
  (e.g. Ar K).
- **Reflected beam:** the specular beam, with intensity R(φ)·I₀, crosses
  `air_path_out` cm after the footprint in the same way.
- **Everything leaving the sample:** fluorescence and scattered photons see
  the ambient layers as ordinary slabs. They are attenuated and can interact
  (e.g. excite Ar) on their way to the detector.
- **Interactions in the air:** photons that interact there go through the
  normal Monte Carlo, including detector forcing.

The ambient layers are stacked upwards from the sample surface. Make their
total thickness at least the sample–detector distance; the attenuation
towards the detector is cut off at the detector window.

A typical setup is a 1 cm air layer above the sample, with the detector
window 1 cm above the surface:

```xml
<layer>   <!-- layer 1: air (ambient) -->
  <element><atomic_number>7</atomic_number><weight_fraction>75.5</weight_fraction></element>
  <element><atomic_number>8</atomic_number><weight_fraction>23.2</weight_fraction></element>
  <element><atomic_number>18</atomic_number><weight_fraction>1.3</weight_fraction></element>
  <density>0.001205</density>
  <thickness>1</thickness>
</layer>
<layer> ... sample layers ... </layer>
<reference_layer>2</reference_layer>
```

**Standing wave above the surface.** Where the incident and reflected beams
overlap, |E(z)|² = 1 + R + 2√R cos(2k sinφ z + arg r). The fringe period is
λ/(2 sinφ), tens of nm, while the excited gas sheet is micrometres to
millimetres high. The interference term therefore averages out, and the
ambient medium sees I₀(1 + R). Below the critical angle that is about 2× the
incident intensity. The Monte Carlo reproduces this by following each
photon's incident ray (weight 1) and reflected ray (weight R).

**Choosing the air paths.** Set `air_path_in` and `air_path_out` to the
lengths of beam in air that the detector can see: from the collimator, slit
or vacuum exit to the footprint, and from the footprint to where the
reflected beam leaves the field of view. Points far from the detector add
little, because the solid angle is computed for each interaction point.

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

## Grazing exit (GEXRF)

In grazing incidence mode, each forced detection of the variance reduction
(fluorescence lines, Rayleigh and Compton) uses a reciprocity factor when the
direction from the interaction point to the sampled detector point leaves
the surface below asin(0.2), about 11.5°. Below that angle, the
straight-line attenuation exp(−Σμρd) through the sample layers is replaced
by:

    |E_j(u; E_line, θ_exit)|²

This is the intensity that a unit plane wave of energy E_line, incident at
the exit angle, produces at the emission depth. By optical reciprocity
(Becker, Golovchenko & Patel, PRL 50, 153 (1983)), it is the angular
distribution of radiation emitted from that depth. It includes:

- the evanescent cut-off below the critical angle,
- the enhancement just below and at the critical angle,
- the standing-wave structure of layered samples,
- roughness.

Ambient layers above the sample are still crossed along straight lines.
Above about 11.5° the reciprocity factor and the straight-line attenuation
agree to better than 10⁻⁴, so the cheaper straight-line formula is kept
there.

Incidence and exit are independent: grazing incidence, grazing exit, or
both together (GI-GE) all work.

**Geometry.** The detector must resolve the exit angle. Put a small
detector, or one behind a slit, far from the footprint, e.g. 10⁻⁴ cm² at
20 cm (about 0.3 mrad). It needs a matching small beam footprint, since the
exit angle varies across the illuminated area. `gixrf_make_input.py`
generates such geometries.

## Limitations and possible next steps

- **Ambient region:** the ambient medium is laterally infinite above the
  sample, and the primary-beam paths in it are straight segments of the given
  lengths. Beam-path air further upstream, outside the detector's view, still
  belongs in the excitation absorbers.
- **Gas inside the sample:** a gas layer at or below `reference_layer` is
  treated as part of the sample, and a warning is printed.
- **Grazing exit, brute-force mode:** the reciprocity factor (next section)
  is applied only in the forced detections of variance-reduction mode. In
  brute-force mode, photons still leave the sample along straight lines.
- **Polarisation and refraction:**
  - Only s-polarisation is used for the Fresnel coefficients.
  - Refraction of the lateral position is ignored, which is negligible
    compared with the footprint.
- **Bottom interface:** the bottom of the last layer is treated as smooth.
- **GUI:** it doesn't expose roughness or the GIXRF switch yet. The GIXRF
  switch is passed through `xmi_main_options`/`xmi_job`. Editing a layer in
  the GUI layer dialog resets its roughness to 0.

## Validation

### Grazing exit

The test is Ni on Si with Mo Kα excitation. The detector is 10⁻⁴ cm² at
20 cm, and the exit angle was scanned from 0.5 to 15 mrad. The simulated
Ni Kα is compared with the reciprocity model ∫|E(z; Ni Kα, θ)|² dz over the
Ni layer, computed independently with `xmimsim-gixrf -e 7.475`.

- **1 nm Ni (ρ = 1) at 10 mrad incidence:** agreement within 0.2–3% from
  1 to 15 mrad. The Si critical-angle peak at 4.1 mrad is reproduced.
- **0.5 mrad:** the simulation is +10% above the model. That is the
  detector's ±0.28 mrad angular acceptance averaging over a curve that
  goes as θ², not a model error.
- **20 nm Ni film at 45° incidence:** within 1.5% rms (3.5% at most),
  including the evanescent cut-off and the Ni critical-angle peak at
  8.4 mrad.
- **Large-angle limit:** at 100 mrad exit, grazing mode and standard mode
  agree within statistics (ratio 1.02 for the film, 1.04 for the thin
  layer).

### Ambient air

The test sample was 1 nm Ni on Si, with 3 cm air paths and the detector 1 cm
above the sample, simulated with 10⁶ photons per angle.

- **Ar Kα from the primary beam:** it follows I₀(1 + R(φ)), with a plateau
  about 2× higher below θc (Si). Agreement is within ±4%, which is the Monte
  Carlo statistics.
- **Multi-interaction contribution:** about 4% of the Ar above θc comes from
  sample-emitted radiation absorbed in the air.
- **Ni Kα attenuation by air:** the transmission with air is 0.983 at 1 mrad
  and 0.981 at 6 mrad. The xraylib estimate (3 cm incident path plus 1 cm
  exit) is 0.983.
- **Scatter from air:** at 1 mrad, with the primary beam in air, Compton is
  10× and Rayleigh 13× what they are without it, so air dominates the scatter
  background under total reflection. At 4 mrad air adds only 1–9%.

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
