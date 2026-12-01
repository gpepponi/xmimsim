# Physical detector response function (Scholze & Procop) in XMI-MSIM

XMI-MSIM's built-in detector response is a Gaussian plus an erfc step plus an
exponential tail. The amplitudes of the step and tail are hard-coded,
empirical functions of energy, and channels below 1 keV are dropped.

This branch adds the physical model of F. Scholze and M. Procop,
*X-Ray Spectrom.* **38**, 312–321 (2009), as an optional alternative.
You select it per detector in the input file.

## What is modelled

For a photon of energy E₀ absorbed in the crystal, the model in
`src/xmi_detector_sp.F90` produces the following components. Equation
numbers refer to the paper.

| Component | Physics |
| --- | --- |
| Main peak | Gaussian, FWHM² = E_el² + 8 ln2 · ε · F · E₀ (Eqn 1) |
| Tail | Incomplete charge collection, with C(z) = C₀ + (1−C₀)(z/z₀)^a for z < z₀ and the absorption profile μρ·exp(−μρz) (Eqns 2, 3). The tail fraction is 1 − exp(−μρz₀), so it jumps at the Si K edge. |
| Shelf by crystal | Photo- and Auger electrons leaving the active volume through the front interface (flat approximation, Eqns 14, 15) |
| Shelf by front contact | Photo- and Auger electrons created in the contact or dead layer and entering the crystal (Eqns 18–20) |
| Contact fluorescence | K, L and M lines of the contact emitted into the crystal, e.g. Ni Kα/Kβ or Au Mα |

The ingredients are:

- **Electron range:** R = 90 ρ^−0.8 E^1.3 nm (Eqn 5).
- **Asymmetry parameter:** β = 2 for s states and 1 otherwise.
- **Subshell photoionisation:** taken from `CS_Photo_Partial`, for the K, L, M and N shells.
- **Fluorescence yields:** taken from xraylib.
- **Auger energy:** approximated as E(shell) − 2·E(outer shell).

The tail and shelves are convolved with the Gaussian.

The following are **not** taken from the paper; XMI-MSIM's own calculations
are kept:

- **Escape peaks:** Si K escape, plus Ge K/L escape and Compton escape, come
  from XMI-MSIM's Monte Carlo escape ratios. They are applied before the line
  shape, so each escape peak gets its own tail and shelf, as in the paper.
- **Pile-up and Poisson noise:** unchanged.

**Detection efficiency.** The contact's transmission is included automatically
in the detection efficiency, for both the spectra and the line intensities. So
don't also add the contact as a detector-path absorber.

**Energy range.** In this mode the spectrum is convoluted from 0.1 keV upwards.

## Input

Add the block at the end of `<detector>`, after `<crystal>`:

```xml
<detector>
  ...
  <fano>0.114</fano>
  <noise>0.049</noise>              <!-- electronic noise FWHM, keV: E_el of the paper -->
  <crystal> ... Si ... </crystal>
  <response_function model="scholze_procop">
    <C0>0.71</C0>
    <a>0.25</a>
    <z0>1.1e-05</z0>                <!-- cm (110 nm) -->
    <front_contact>
      <atomic_number>28</atomic_number>
      <thickness>1.4e-06</thickness>  <!-- cm (14 nm) -->
    </front_contact>
    <pair_energy>3.8</pair_energy>  <!-- eV: 3.8 Si(Li) at 77 K, 3.66 SDD -->
  </response_function>
</detector>
```

Lengths are in cm, as everywhere else in XMSI files. Without the block,
nothing changes.

The parameter sets of the paper's Table 1 are:

| Detector | noise (keV) | C0 | a | z0 | front layer |
| --- | --- | --- | --- | --- | --- |
| Si(Li), Au contact | 0.044 | 0.81 | 0.30 | 9.0e-6 cm | Au (Z = 79), 1.81e-6 cm |
| Si(Li), Ni contact | 0.049 | 0.71 | 0.25 | 1.1e-5 cm | Ni (Z = 28), 1.4e-6 cm |
| SDD | 0.035 | 0.90 | 0.50 | 5.0e-6 cm | Al/SiO2, 1.5e-5 cm in total (this implementation: a single element, e.g. Al) |

## Tools

**`xmimsim-detector-response -e E [--gain G] file.xmsi`** writes a CSV of the
response at energy E for the detector in the file: total, main, tail, shelf by
crystal, shelf by front contact and contact fluorescence, per channel and per
absorbed photon.

**`xmi_fit_response.py`** fits the parameters to a measured spectrum of
monochromatic radiation. Run it through `xmi-dev.sh python <version>` so that
it finds libxmimsim.

- **Free parameters:** any subset of noise, C0, a, z0, D and the escape scale,
  plus the number of photons.
- **Fixed:** contact element, Fano factor, pair creation energy, crystal thickness.
- **Fit:** Poisson-weighted, so the tail and shelf channels carry their proper
  weight.
- **Output:** the parameters with uncertainties, and the XML block ready to
  paste.

## Validation

- **Unit test** (`tests/test-detector-sp.F90`):
  - normalisation of the crystal part,
  - tail fraction against Eqn (3),
  - tail jump at the Si K edge,
  - Ni K contact fluorescence appearing only above the Ni K edge,
  - no contact terms without a contact.
- **Comparison with the paper:**
  - With the Table 1 parameters, the peak-plus-tail-to-total ratio against
    energy reproduces Fig. 6: the drop at the Si K edge and the recovery
    towards 10 keV, mostly within about 0.5% of the values read off the figure.
  - The component levels of Fig. 4 (shelf by crystal and by contact, escape,
    Ni Kα) are reproduced to within a factor of about 1.5.
- **Fit round trip:** a synthetic Au-contact spectrum at 4 keV (2·10⁷ photons,
  Poisson noise) is refitted from perturbed starting values. The Table 1
  parameters are recovered within 1–2 standard errors.

## Limitations

- **Front contact:** a single element. A compound or two-layer front (Al/SiO2,
  or Au plus a Si dead layer) isn't supported yet.
- **Crystal:** described by the dominant element of the first crystal layer.
  The model was derived for Si, and its use for Ge is untested.
- **Shelf:** flat approximation (Eqns 15, 20), as used for the paper's figures.
  The d(E)-resolved version (Eqns 13, 17) isn't implemented.
- **Au M fluorescence:** the Au Mα contact fluorescence comes out weaker than
  the shoulder labelled Au Mα in Fig. 4a.
