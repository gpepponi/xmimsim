!Copyright (C) 2026 Tom Schoonjans, Giancarlo Pepponi and contributors

!This program is free software: you can redistribute it and/or modify
!it under the terms of the GNU General Public License as published by
!the Free Software Foundation, either version 3 of the License, or
!(at your option) any later version.

!This program is distributed in the hope that it will be useful,
!but WITHOUT ANY WARRANTY; without even the implied warranty of
!MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
!GNU General Public License for more details.

!You should have received a copy of the GNU General Public License
!along with this program.  If not, see <http://www.gnu.org/licenses/>.

!
!       xmi_detector_sp.F90
!
!       Physical response function of energy dispersive spectrometers with
!       semiconductor (Si) detectors after
!         F. Scholze and M. Procop, X-Ray Spectrom. 38 (2009) 312-321.
!
!       For a photon of energy E0 absorbed in the detector crystal the pulse
!       height distribution consists of:
!         1. main peak: Gaussian, FWHM^2 = Eel^2 + 8 ln2 eps F E0     (Eqn 1)
!         2. tail: incomplete charge collection below the front contact,
!            C(z) = C0 + (1-C0) (z/z0)^a for z < z0, absorption profile
!            mu rho exp(-mu rho z)                                     (Eqn 2,3)
!         3. shelf from photo- and Auger electrons leaving the active
!            volume through the front interface (flat approximation)  (Eqn 14,15)
!         4. shelf from photo- and Auger electrons created in the front
!            contact / dead layer and entering the active volume      (Eqn 18-20)
!         5. fluorescence of the front contact emitted into the crystal
!       Electron range R = 90 rho^-0.8 E^1.3 nm (E in keV)             (Eqn 5)
!       Photoelectron asymmetry beta = 2 for s states, 1 otherwise.
!
!       The escape of crystal fluorescence and Compton photons is NOT part of
!       this module: XMI-MSIM computes it with its Monte Carlo escape ratios
!       before the line shape is applied (so escape peaks get their own tail
!       and shelf, as in Scholze & Procop).
!
!       Normalisation: per photon absorbed in the active crystal, components
!       1-3 sum to one; components 4 and 5 are additional events caused by
!       photons absorbed in the front contact and are scaled accordingly.
!

#include "config.h"

MODULE xmimsim_detector_sp

USE, INTRINSIC :: ISO_C_BINDING
USE :: xraylib

IMPLICIT NONE

PRIVATE
PUBLIC :: xmi_sp_params, xmi_sp_kernel, xmi_sp_contact_transmission, xmi_sp_response

INTEGER, PARAMETER, PUBLIC :: XMI_SP_N_COMPONENTS = 5
INTEGER, PARAMETER, PUBLIC :: XMI_SP_MAIN = 1, XMI_SP_TAIL = 2, &
        XMI_SP_SHELF_CRYSTAL = 3, XMI_SP_SHELF_CONTACT = 4, &
        XMI_SP_CONTACT_FLUO = 5

TYPE, PUBLIC :: xmi_sp_params
        REAL (C_DOUBLE) :: noise        ! electronic noise FWHM (keV)
        REAL (C_DOUBLE) :: fano
        REAL (C_DOUBLE) :: pair_energy  ! eV
        REAL (C_DOUBLE) :: C0, a, z0    ! z0 in cm
        INTEGER (C_INT) :: contact_Z
        REAL (C_DOUBLE) :: contact_thickness ! cm
        INTEGER (C_INT) :: crystal_Z
        REAL (C_DOUBLE) :: crystal_density
        REAL (C_DOUBLE) :: crystal_thickness ! cm
ENDTYPE

REAL (C_DOUBLE), PARAMETER :: LN2 = 0.693147180559945309417_C_DOUBLE

! shells considered for photo- and Auger electrons
INTEGER (C_INT), DIMENSION(16), PARAMETER :: SHELLS = [K_SHELL, L1_SHELL, &
        L2_SHELL, L3_SHELL, M1_SHELL, M2_SHELL, M3_SHELL, M4_SHELL, M5_SHELL, &
        N1_SHELL, N2_SHELL, N3_SHELL, N4_SHELL, N5_SHELL, N6_SHELL, N7_SHELL]
! asymmetry parameter: 2 for s states, 1 otherwise (Scholze & Procop)
REAL (C_DOUBLE), DIMENSION(16), PARAMETER :: BETAS = [2.0_C_DOUBLE, &
        2.0_C_DOUBLE, 1.0_C_DOUBLE, 1.0_C_DOUBLE, 2.0_C_DOUBLE, 1.0_C_DOUBLE,&
        1.0_C_DOUBLE, 1.0_C_DOUBLE, 1.0_C_DOUBLE, 2.0_C_DOUBLE, 1.0_C_DOUBLE,&
        1.0_C_DOUBLE, 1.0_C_DOUBLE, 1.0_C_DOUBLE, 1.0_C_DOUBLE, 1.0_C_DOUBLE]

! front contact fluorescence lines
INTEGER (C_INT), DIMENSION(10), PARAMETER :: CONTACT_LINES = [KL2_LINE, &
        KL3_LINE, KM2_LINE, KM3_LINE, L3M4_LINE, L3M5_LINE, L2M4_LINE, &
        L3N5_LINE, M5N7_LINE, M4N6_LINE]

CONTAINS

!electron range (cm), Fitting's expression, E in keV
PURE FUNCTION electron_range(E, rho) RESULT(R)
        REAL (C_DOUBLE), INTENT(IN) :: E, rho
        REAL (C_DOUBLE) :: R
        R = 90.0_C_DOUBLE*rho**(-0.8_C_DOUBLE)*MAX(E, 0.0_C_DOUBLE)**1.3_C_DOUBLE*1.0E-7_C_DOUBLE
ENDFUNCTION electron_range

!energy of the most intense Auger transition after a vacancy in shell
!(approximation: E(shell) - 2 E(next outer subshell group))
FUNCTION auger_energy(Z, shell) RESULT(E)
        INTEGER (C_INT), INTENT(IN) :: Z, shell
        REAL (C_DOUBLE) :: E, Eouter
        E = 0.0_C_DOUBLE
        SELECT CASE (shell)
        CASE (K_SHELL)
                Eouter = EdgeEnergy(Z, L3_SHELL)
        CASE (L1_SHELL, L2_SHELL, L3_SHELL)
                Eouter = EdgeEnergy(Z, M5_SHELL)
                IF (Eouter <= 0.0_C_DOUBLE) Eouter = EdgeEnergy(Z, M1_SHELL)
        CASE (M1_SHELL, M2_SHELL, M3_SHELL, M4_SHELL, M5_SHELL)
                Eouter = EdgeEnergy(Z, N5_SHELL)
                IF (Eouter <= 0.0_C_DOUBLE) Eouter = EdgeEnergy(Z, N1_SHELL)
        CASE (N1_SHELL, N2_SHELL, N3_SHELL, N4_SHELL, N5_SHELL, N6_SHELL, N7_SHELL)
                Eouter = EdgeEnergy(Z, O5_SHELL)
                IF (Eouter <= 0.0_C_DOUBLE) Eouter = EdgeEnergy(Z, O1_SHELL)
        CASE DEFAULT
                RETURN
        ENDSELECT
        E = MAX(EdgeEnergy(Z, shell) - 2.0_C_DOUBLE*Eouter, 0.0_C_DOUBLE)
ENDFUNCTION auger_energy

FUNCTION fwhm(p, E) RESULT(rv)
        TYPE (xmi_sp_params), INTENT(IN) :: p
        REAL (C_DOUBLE), INTENT(IN) :: E
        REAL (C_DOUBLE) :: rv
        rv = SQRT(p%noise**2 + 8.0_C_DOUBLE*LN2*p%pair_energy*1.0E-3_C_DOUBLE*p%fano*MAX(E, 0.0_C_DOUBLE))
ENDFUNCTION fwhm

!transmission of the front contact
FUNCTION xmi_sp_contact_transmission(p, E) RESULT(T)
        TYPE (xmi_sp_params), INTENT(IN) :: p
        REAL (C_DOUBLE), INTENT(IN) :: E
        REAL (C_DOUBLE) :: T
        T = 1.0_C_DOUBLE
        IF (p%contact_Z > 0 .AND. p%contact_thickness > 0.0_C_DOUBLE) &
        T = EXP(-CS_Total_Kissel(p%contact_Z, E)*ElementDensity(p%contact_Z)*p%contact_thickness)
ENDFUNCTION xmi_sp_contact_transmission

!add a Gaussian line at energy Ec with total weight w (bin-integrated)
SUBROUTINE add_gaussian(spec, zero, gain, Ec, sigma, w)
        REAL (C_DOUBLE), DIMENSION(0:), INTENT(INOUT) :: spec
        REAL (C_DOUBLE), INTENT(IN) :: zero, gain, Ec, sigma, w
        INTEGER :: i, ilo, ihi, n
        REAL (C_DOUBLE) :: lo, hi, s2

        n = SIZE(spec)
        s2 = SQRT(2.0_C_DOUBLE)*sigma
        ilo = MAX(0, FLOOR((Ec - 7.0_C_DOUBLE*sigma - zero)/gain))
        ihi = MIN(n-1, CEILING((Ec + 7.0_C_DOUBLE*sigma - zero)/gain))
        DO i=ilo,ihi
                lo = zero + gain*(i - 0.5_C_DOUBLE)
                hi = lo + gain
                spec(i) = spec(i) + w*0.5_C_DOUBLE*(ERF((hi - Ec)/s2) - ERF((lo - Ec)/s2))
        ENDDO
ENDSUBROUTINE add_gaussian

!flat distribution of weight w over deposited energies [Elo, Ehi]
SUBROUTINE add_flat(raw, zero, gain, Elo, Ehi, w)
        REAL (C_DOUBLE), DIMENSION(0:), INTENT(INOUT) :: raw
        REAL (C_DOUBLE), INTENT(IN) :: zero, gain, Elo, Ehi, w
        INTEGER :: i, ilo, ihi, n
        REAL (C_DOUBLE) :: lo, hi, a, b

        IF (Ehi <= Elo .OR. w <= 0.0_C_DOUBLE) RETURN
        n = SIZE(raw)
        ilo = MAX(0, FLOOR((Elo - zero)/gain + 0.5_C_DOUBLE))
        ihi = MIN(n-1, FLOOR((Ehi - zero)/gain + 0.5_C_DOUBLE))
        DO i=ilo,ihi
                lo = zero + gain*(i - 0.5_C_DOUBLE)
                hi = lo + gain
                a = MAX(lo, Elo)
                b = MIN(hi, Ehi)
                IF (b > a) raw(i) = raw(i) + w*(b - a)/(Ehi - Elo)
        ENDDO
ENDSUBROUTINE add_flat

!discrete convolution with a bin-centred Gaussian of the given sigma
SUBROUTINE gauss_convolve(raw, out, gain, sigma)
        REAL (C_DOUBLE), DIMENSION(0:), INTENT(IN) :: raw
        REAL (C_DOUBLE), DIMENSION(0:), INTENT(INOUT) :: out
        REAL (C_DOUBLE), INTENT(IN) :: gain, sigma
        REAL (C_DOUBLE), DIMENSION(:), ALLOCATABLE :: w
        INTEGER :: m, k, i, j, n
        REAL (C_DOUBLE) :: s2

        n = SIZE(raw)
        m = MAX(1, CEILING(7.0_C_DOUBLE*sigma/gain))
        ALLOCATE(w(-m:m))
        s2 = SQRT(2.0_C_DOUBLE)*sigma
        DO k=-m,m
                w(k) = 0.5_C_DOUBLE*(ERF((gain*(k + 0.5_C_DOUBLE))/s2) - &
                ERF((gain*(k - 0.5_C_DOUBLE))/s2))
        ENDDO
        DO i=0,n-1
                IF (raw(i) == 0.0_C_DOUBLE) CYCLE
                DO k=-m,m
                        j = i + k
                        IF (j < 0 .OR. j >= n) CYCLE
                        out(j) = out(j) + raw(i)*w(k)
                ENDDO
        ENDDO
ENDSUBROUTINE gauss_convolve

!
! Response to photons of energy E0 absorbed in the crystal, on the channel
! grid E_i = zero + gain*i. kernel(0:n-1): total; comp(0:n-1, 1:5): parts.
!
SUBROUTINE xmi_sp_kernel(p, E0, zero, gain, kernel, comp)
        TYPE (xmi_sp_params), INTENT(IN) :: p
        REAL (C_DOUBLE), INTENT(IN) :: E0, zero, gain
        REAL (C_DOUBLE), DIMENSION(0:), INTENT(OUT) :: kernel
        REAL (C_DOUBLE), DIMENSION(0:,:), INTENT(OUT), OPTIONAL :: comp

        REAL (C_DOUBLE), DIMENSION(:), ALLOCATABLE :: raw_tail, raw_shelf_c, &
        raw_shelf_f, tail, shelf_c, shelf_f, fluo
        REAL (C_DOUBLE) :: mul, sigma, ntail, P_shelf, main_w, lo, hi, c1, c2, &
        z1, z2, Eb, Ee, R, beta, sig_lin, Pkl, EA, omega, rho_c, D, &
        norm_contact, T_c, A_cry, EL, cs, Tl
        INTEGER :: n, i, s, l

        n = SIZE(kernel)
        ALLOCATE(raw_tail(0:n-1), raw_shelf_c(0:n-1), raw_shelf_f(0:n-1), &
        tail(0:n-1), shelf_c(0:n-1), shelf_f(0:n-1), fluo(0:n-1))
        raw_tail = 0.0_C_DOUBLE ; raw_shelf_c = 0.0_C_DOUBLE ; raw_shelf_f = 0.0_C_DOUBLE
        tail = 0.0_C_DOUBLE ; shelf_c = 0.0_C_DOUBLE ; shelf_f = 0.0_C_DOUBLE
        fluo = 0.0_C_DOUBLE ; kernel = 0.0_C_DOUBLE
        IF (PRESENT(comp)) comp = 0.0_C_DOUBLE
        IF (E0 <= 0.0_C_DOUBLE) RETURN

        sigma = fwhm(p, E0)/(2.0_C_DOUBLE*SQRT(2.0_C_DOUBLE*LN2))
        mul = CS_Total_Kissel(p%crystal_Z, E0)*p%crystal_density

        !--- 2. tail from incomplete charge collection
        ! pulse height C*E0 with z(C) = z0 ((C-C0)/(1-C0))^(1/a)
        ntail = -expm1_(-mul*p%z0)
        IF (p%C0 < 1.0_C_DOUBLE) THEN
                DO i=0,n-1
                        lo = zero + gain*(i - 0.5_C_DOUBLE)
                        hi = lo + gain
                        c1 = MAX(lo/E0, p%C0)
                        c2 = MIN(hi/E0, 1.0_C_DOUBLE)
                        IF (c2 <= c1) CYCLE
                        z1 = p%z0*((c1 - p%C0)/(1.0_C_DOUBLE - p%C0))**(1.0_C_DOUBLE/p%a)
                        z2 = p%z0*((c2 - p%C0)/(1.0_C_DOUBLE - p%C0))**(1.0_C_DOUBLE/p%a)
                        raw_tail(i) = EXP(-mul*z1) - EXP(-mul*z2)
                ENDDO
        ENDIF

        !--- 3. shelf: electrons leaving the active volume
        P_shelf = 0.0_C_DOUBLE
        DO s=1,SIZE(SHELLS)
                Eb = EdgeEnergy(p%crystal_Z, SHELLS(s))
                IF (Eb <= 0.0_C_DOUBLE .OR. Eb >= E0) CYCLE
                sig_lin = CS_Photo_Partial(p%crystal_Z, SHELLS(s), E0)*p%crystal_density
                IF (sig_lin <= 0.0_C_DOUBLE) CYCLE
                !photoelectron
                Ee = E0 - Eb
                R = electron_range(Ee, p%crystal_density)
                beta = BETAS(s)
                Pkl = sig_lin/4.0_C_DOUBLE*R*(1.0_C_DOUBLE - beta/8.0_C_DOUBLE)
                CALL add_flat(raw_shelf_c, zero, gain, E0 - Ee, E0, Pkl)
                P_shelf = P_shelf + Pkl
                !Auger electron
                EA = auger_energy(p%crystal_Z, SHELLS(s))
                IF (EA > 0.0_C_DOUBLE) THEN
                        omega = FluorYield(p%crystal_Z, SHELLS(s))
                        R = electron_range(EA, p%crystal_density)
                        Pkl = sig_lin/4.0_C_DOUBLE*R*(1.0_C_DOUBLE - omega)
                        CALL add_flat(raw_shelf_c, zero, gain, E0 - EA, E0, Pkl)
                        P_shelf = P_shelf + Pkl
                ENDIF
        ENDDO

        !--- 4./5. front contact: shelf from electrons entering the crystal
        !          and contact fluorescence; per photon absorbed in the crystal
        IF (p%contact_Z > 0 .AND. p%contact_thickness > 0.0_C_DOUBLE) THEN
                rho_c = ElementDensity(p%contact_Z)
                D = p%contact_thickness
                T_c = xmi_sp_contact_transmission(p, E0)
                A_cry = -expm1_(-mul*p%crystal_thickness)
                norm_contact = 1.0_C_DOUBLE/MAX(T_c*A_cry, 1.0E-30_C_DOUBLE)
                DO s=1,SIZE(SHELLS)
                        Eb = EdgeEnergy(p%contact_Z, SHELLS(s))
                        IF (Eb <= 0.0_C_DOUBLE .OR. Eb >= E0) CYCLE
                        sig_lin = CS_Photo_Partial(p%contact_Z, SHELLS(s), E0)*rho_c
                        IF (sig_lin <= 0.0_C_DOUBLE) CYCLE
                        Ee = E0 - Eb
                        R = electron_range(Ee, rho_c)
                        beta = BETAS(s)
                        IF (R <= D) THEN
                                Pkl = sig_lin/4.0_C_DOUBLE*R*(1.0_C_DOUBLE - beta/8.0_C_DOUBLE)
                        ELSE
                                Pkl = sig_lin/4.0_C_DOUBLE*(2.0_C_DOUBLE*D - &
                                (1.0_C_DOUBLE + beta/4.0_C_DOUBLE)*D*D/R + &
                                beta*D**4/(8.0_C_DOUBLE*R**3))
                        ENDIF
                        CALL add_flat(raw_shelf_f, zero, gain, 0.0_C_DOUBLE, Ee, Pkl*norm_contact)
                        EA = auger_energy(p%contact_Z, SHELLS(s))
                        IF (EA > 0.0_C_DOUBLE) THEN
                                omega = FluorYield(p%contact_Z, SHELLS(s))
                                R = electron_range(EA, rho_c)
                                IF (R <= D) THEN
                                        Pkl = sig_lin/4.0_C_DOUBLE*R*(1.0_C_DOUBLE - omega)
                                ELSE
                                        Pkl = sig_lin/4.0_C_DOUBLE*(1.0_C_DOUBLE - omega)*&
                                        (2.0_C_DOUBLE*D - D*D/R)
                                ENDIF
                                CALL add_flat(raw_shelf_f, zero, gain, 0.0_C_DOUBLE, EA, Pkl*norm_contact)
                        ENDIF
                ENDDO
                !fluorescence of the contact towards the crystal: half of the
                !emission, attenuated on average over half the contact
                DO l=1,SIZE(CONTACT_LINES)
                        cs = CS_FluorLine_Kissel(p%contact_Z, CONTACT_LINES(l), E0)
                        IF (cs <= 0.0_C_DOUBLE) CYCLE
                        EL = LineEnergy(p%contact_Z, CONTACT_LINES(l))
                        IF (EL <= 0.0_C_DOUBLE) CYCLE
                        Tl = EXP(-0.5_C_DOUBLE*CS_Total_Kissel(p%contact_Z, EL)*rho_c*D)
                        Pkl = cs*rho_c*D*0.5_C_DOUBLE*Tl*&
                        (-expm1_(-CS_Total_Kissel(p%crystal_Z, EL)*p%crystal_density*p%crystal_thickness))
                        CALL add_gaussian(fluo, zero, gain, EL, &
                        fwhm(p, EL)/(2.0_C_DOUBLE*SQRT(2.0_C_DOUBLE*LN2)), Pkl*norm_contact)
                ENDDO
        ENDIF

        !--- 1. main peak: what is left of the photons absorbed in the crystal
        main_w = MAX(1.0_C_DOUBLE - ntail - P_shelf, 0.0_C_DOUBLE)
        kernel = 0.0_C_DOUBLE
        CALL add_gaussian(kernel, zero, gain, E0, sigma, main_w)
        IF (PRESENT(comp)) comp(:, XMI_SP_MAIN) = kernel

        CALL gauss_convolve(raw_tail, tail, gain, sigma)
        CALL gauss_convolve(raw_shelf_c, shelf_c, gain, sigma)
        CALL gauss_convolve(raw_shelf_f, shelf_f, gain, sigma)
        kernel = kernel + tail + shelf_c + shelf_f + fluo
        IF (PRESENT(comp)) THEN
                comp(:, XMI_SP_TAIL) = tail
                comp(:, XMI_SP_SHELF_CRYSTAL) = shelf_c
                comp(:, XMI_SP_SHELF_CONTACT) = shelf_f
                comp(:, XMI_SP_CONTACT_FLUO) = fluo
        ENDIF
ENDSUBROUTINE xmi_sp_kernel

PURE FUNCTION expm1_(x) RESULT(rv)
        REAL (C_DOUBLE), INTENT(IN) :: x
        REAL (C_DOUBLE) :: rv
        IF (ABS(x) < 1.0E-5_C_DOUBLE) THEN
                rv = x + 0.5_C_DOUBLE*x*x + x*x*x/6.0_C_DOUBLE
        ELSE
                rv = EXP(x) - 1.0_C_DOUBLE
        ENDIF
ENDFUNCTION expm1_

!
! C-callable: response to a monochromatic photon energy E0 (keV)
!   total(nch), comp(nch, 5) (column major: component index slowest)
!   noise (keV FWHM), pair_energy (eV), z0/contact_thickness/
!   crystal_thickness in cm
!
SUBROUTINE xmi_sp_response(E0, nch, zero, gain, noise, fano, pair_energy, &
        C0, a, z0, contact_Z, contact_thickness, crystal_Z, crystal_density, &
        crystal_thickness, total, comp) BIND(C, NAME='xmi_sp_response')
        REAL (C_DOUBLE), VALUE, INTENT(IN) :: E0, zero, gain, noise, fano, &
        pair_energy, C0, a, z0, contact_thickness, crystal_density, crystal_thickness
        INTEGER (C_INT), VALUE, INTENT(IN) :: nch, contact_Z, crystal_Z
        REAL (C_DOUBLE), DIMENSION(0:nch-1), INTENT(OUT) :: total
        REAL (C_DOUBLE), DIMENSION(0:nch-1, XMI_SP_N_COMPONENTS), INTENT(OUT) :: comp
        TYPE (xmi_sp_params) :: p

        p%noise = noise ; p%fano = fano ; p%pair_energy = pair_energy
        p%C0 = C0 ; p%a = a ; p%z0 = z0
        p%contact_Z = contact_Z ; p%contact_thickness = contact_thickness
        p%crystal_Z = crystal_Z ; p%crystal_density = crystal_density
        p%crystal_thickness = crystal_thickness
        CALL xmi_sp_kernel(p, E0, zero, gain, total, comp)
ENDSUBROUTINE xmi_sp_response

ENDMODULE xmimsim_detector_sp
