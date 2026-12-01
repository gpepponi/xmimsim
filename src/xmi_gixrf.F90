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
!       xmi_gixrf.F90
!
!       Grazing incidence / total reflection X-ray fluorescence support.
!
!       The primary (source) photon field inside a stratified sample is
!       computed with the dynamical (wave-optical) formalism of
!       D.K.G. de Boer, Phys. Rev. B 44, 498 (1991): in each layer j the
!       field is the superposition of a transmitted (downward) and a
!       reflected (upward) plane wave,
!
!          E_j(u) = A_j exp(+i kz_j u) + B_j exp(-i kz_j u),
!
!       u being the depth below the top of layer j, with
!          kz_j = k sqrt(n_j^2 - cos^2 phi),  n_j = 1 - delta_j + i beta_j.
!       Above the critical angle this gives X-ray standing waves, below it
!       an evanescent field, and in multilayers any mixture of the two.
!       Interface roughness is included through Nevot-Croce factors
!       (as in de Boer, PRB 49, 5817 (1994) and GIMPy, Brigidi & Pepponi,
!       X-Ray Spectrom. 46, 116 (2017)).
!
!       The absorbed-power density (per unit illuminated surface, normalised
!       to the incident power) is
!
!          dP/du = k^2 Im(n_j^2) |E_j(u)|^2 / kz_0
!
!       which reduces to mu exp(-mu u/sin phi)/sin phi at large angles. It is
!       used as the probability density of the FIRST interaction of a source
!       photon. All subsequent transport (fluorescence, scattering, cascades,
!       variance reduction towards the detector, detector response) is left
!       to the regular XMI-MSIM Monte Carlo.
!
!       Optical constants: delta from xraylib (Z + f'(E), Fi) and beta from
!       the same total attenuation coefficients that the Monte Carlo uses
!       (CS_Total_Kissel), so that both descriptions are consistent.
!       Optionally, per-element f1/f2 tables in Henke .nff format can
!       override both for selected elements (e.g. near absorption edges).
!

#include "config.h"

MODULE xmimsim_gixrf

USE, INTRINSIC :: ISO_C_BINDING
USE, INTRINSIC :: ISO_FORTRAN_ENV
USE :: xmimsim_aux
USE :: xraylib

IMPLICIT NONE

PRIVATE

PUBLIC :: xmi_gixrf_exit_setup, xmi_gixrf_exit_factor
PUBLIC :: xmi_gixrf_init, xmi_gixrf_first_interaction, xmi_gixrf_field,&
          xmi_gixrf_stack, xmi_gixrf_cumulative, xmi_gixrf_sample_depth,&
          xmi_gixrf_eval_intensity,&
          xmi_gixrf_scan, xmi_gixrf_profile
!xmi_gixrf_scan/profile are called from C (xmimsim-gixrf): they must be
!PUBLIC, otherwise gfortran on macOS does not export their symbols

!classical electron radius * N_A * (hc)^2/(2 pi) in units such that
!delta = KD * rho * sum(w * f1 / A) / E^2   (E in keV, rho in g/cm3)
REAL (C_DOUBLE), PARAMETER :: GIXRF_KD = 4.15179082788E-4_C_DOUBLE
!hc in keV cm
REAL (C_DOUBLE), PARAMETER :: GIXRF_HC = 1.239841984E-7_C_DOUBLE
REAL (C_DOUBLE), PARAMETER :: GIXRF_PI = 3.14159265358979323846_C_DOUBLE

INTEGER, PARAMETER :: GIXRF_MAXZ = 100

!optional f1/f2 tables (read-only after xmi_gixrf_init -> thread safe)
TYPE :: xmi_gixrf_nff
        LOGICAL :: present = .FALSE.
        REAL (C_DOUBLE), ALLOCATABLE, DIMENSION(:) :: energies !keV
        REAL (C_DOUBLE), ALLOCATABLE, DIMENSION(:) :: f1
        REAL (C_DOUBLE), ALLOCATABLE, DIMENSION(:) :: f2
ENDTYPE

TYPE (xmi_gixrf_nff), DIMENSION(GIXRF_MAXZ), SAVE :: nff_tables
LOGICAL, SAVE :: nff_any = .FALSE.

!
! Field solution for one photon energy and glancing angle
! Index 0 is the ambient (vacuum) above the sample, 1..N the layers,
! N+1 the ambient (vacuum) below the last layer.
!
TYPE, PUBLIC :: xmi_gixrf_solution
        INTEGER :: n_layers
        REAL (C_DOUBLE) :: k        ! vacuum wavenumber (1/cm)
        REAL (C_DOUBLE) :: sinphi
        REAL (C_DOUBLE) :: R        ! specular reflectivity
        REAL (C_DOUBLE) :: T        ! transmission through the whole stack
        REAL (C_DOUBLE) :: A_total  ! absorbed fraction (sum over layers)
        COMPLEX (C_DOUBLE_COMPLEX), ALLOCATABLE, DIMENSION(:) :: n2   !(0:N+1)
        COMPLEX (C_DOUBLE_COMPLEX), ALLOCATABLE, DIMENSION(:) :: kz   !(0:N+1)
        COMPLEX (C_DOUBLE_COMPLEX), ALLOCATABLE, DIMENSION(:) :: amp_down !A_j at top of layer
        COMPLEX (C_DOUBLE_COMPLEX), ALLOCATABLE, DIMENSION(:) :: amp_up_bot !B_j at bottom of layer
        REAL (C_DOUBLE), ALLOCATABLE, DIMENSION(:) :: d          ! thickness along normal (cm)
        REAL (C_DOUBLE), ALLOCATABLE, DIMENSION(:) :: absorbed   ! absorbed fraction per layer
        REAL (C_DOUBLE), ALLOCATABLE, DIMENSION(:) :: delta, beta
ENDTYPE

!
! Grazing exit: geometry of one forced detection (point -> detector point)
!
TYPE, PUBLIC :: xmi_gixrf_exit
        LOGICAL :: active = .FALSE.
        REAL (C_DOUBLE) :: sinphi   ! sine of the exit angle w.r.t. the surface
        INTEGER :: layer            ! sample layer index (1 = reference layer)
        REAL (C_DOUBLE) :: u        ! depth below the top of that layer (cm)
ENDTYPE

!above this exit angle the reciprocal field factor equals the straight-line
!attenuation to better than 1e-4 for any realistic sample
REAL (C_DOUBLE), PARAMETER, PUBLIC :: GIXRF_EXIT_SIN_MAX = 0.2_C_DOUBLE

CONTAINS

!
! Grazing exit (GEXRF) by reciprocity: the intensity emitted by a point
! source at depth z into vacuum at exit angle theta, at energy E, is
! |E(z)|^2 of a unit plane wave of energy E incident on the sample at
! glancing angle theta (Becker, Golovchenko & Patel, PRL 50 (1983) 153;
! de Boer, PRB 44 (1991) 498). It replaces the straight-line attenuation
! exp(-sum mu rho d) through the sample layers; the ambient layers above
! the sample are still crossed along a straight line.
!
SUBROUTINE xmi_gixrf_exit_setup(inputF, coords, current_layer, dirv, ex)
        IMPLICIT NONE
        TYPE (xmi_input), INTENT(IN) :: inputF
        REAL (C_DOUBLE), DIMENSION(3), INTENT(IN) :: coords, dirv
        INTEGER (C_INT), INTENT(IN) :: current_layer
        TYPE (xmi_gixrf_exit), INTENT(OUT) :: ex
        REAL (C_DOUBLE), DIMENSION(3) :: nv
        REAL (C_DOUBLE) :: depth, top
        INTEGER :: ref, j

        ex%active = .FALSE.
        IF (inputF%geometry%grazing_incidence == 0_C_INT) RETURN
        ref = inputF%composition%reference_layer
        IF (current_layer < ref) RETURN
        nv = inputF%geometry%n_sample_orientation
        ex%sinphi = -DOT_PRODUCT(dirv, nv)/SQRT(DOT_PRODUCT(dirv, dirv))
        IF (ex%sinphi <= 1.0E-9_C_DOUBLE .OR. ex%sinphi >= GIXRF_EXIT_SIN_MAX) RETURN
        depth = DOT_PRODUCT(coords - [0.0_C_DOUBLE, 0.0_C_DOUBLE, &
        inputF%composition%layers(ref)%Z_coord_begin], nv)
        top = 0.0_C_DOUBLE
        DO j=ref,current_layer-1
                top = top + inputF%composition%layers(j)%thickness
        ENDDO
        ex%layer = current_layer - ref + 1
        ex%u = MIN(MAX(depth - top, 0.0_C_DOUBLE), &
        inputF%composition%layers(current_layer)%thickness)
        ex%active = .TRUE.
ENDSUBROUTINE xmi_gixrf_exit_setup

!
! Escape probability towards the detector at energy E.
!   mus(:): mass attenuation coefficients of all layers at E
!   distances(:), step_do_max, step_do_dir: straight-line path lengths per
!   layer as computed by the variance reduction
!
FUNCTION xmi_gixrf_exit_factor(inputF, ex, E, mus, current_layer, distances,&
        step_do_max, step_do_dir) RESULT(P)
        IMPLICIT NONE
        TYPE (xmi_input), INTENT(IN) :: inputF
        TYPE (xmi_gixrf_exit), INTENT(IN) :: ex
        REAL (C_DOUBLE), INTENT(IN) :: E
        REAL (C_DOUBLE), DIMENSION(:), INTENT(IN) :: mus, distances
        INTEGER (C_INT), INTENT(IN) :: current_layer, step_do_max, step_do_dir
        REAL (C_DOUBLE) :: P, tau
        TYPE (xmi_gixrf_solution) :: sol
        INTEGER :: j, ref

        tau = 0.0_C_DOUBLE
        IF (.NOT. ex%active) THEN
                DO j=current_layer,step_do_max,step_do_dir
                        tau = tau + mus(j)*inputF%composition%layers(j)%density*distances(j)
                ENDDO
                P = EXP(-tau)
                RETURN
        ENDIF
        ref = inputF%composition%reference_layer
        !straight line through the ambient medium only
        !(exit towards the surface: only the ambient layers 1..ref-1 that the
        !straight path actually crosses have non-zero distances)
        DO j=1,ref-1
                tau = tau + mus(j)*inputF%composition%layers(j)%density*distances(j)
        ENDDO
        CALL xmi_gixrf_field(inputF%composition, E, ex%sinphi, mus, sol)
        P = EXP(-tau)*xmi_gixrf_eval_intensity(sol, ex%layer, ex%u)
ENDFUNCTION xmi_gixrf_exit_factor

!
! Initialisation: must be called once, before any (OpenMP parallel) use.
! nff_dir may be C_NULL_PTR: then no f1/f2 overrides are used.
!
SUBROUTINE xmi_gixrf_init(inputF, nff_dir, verbose)
        IMPLICIT NONE
        TYPE (xmi_input), INTENT(IN) :: inputF
        TYPE (C_PTR), INTENT(IN) :: nff_dir
        INTEGER (C_INT), INTENT(IN) :: verbose
        CHARACTER (LEN=:), ALLOCATABLE :: dir
        INTEGER :: i, j, Z

        DO i=inputF%composition%reference_layer,inputF%composition%n_layers
                IF (inputF%composition%layers(i)%density < 0.01_C_DOUBLE) THEN
                        WRITE (error_unit, '(A,I0,A)') 'GIXRF warning: layer ', i, &
                        ' looks like a gas (density < 0.01 g/cm3) but is part of the sample '//&
                        '(at or below reference_layer). Put ambient air ABOVE the reference '//&
                        'layer: it is then treated as the medium between sample and detector.'
                ENDIF
        ENDDO
        IF (inputF%composition%reference_layer > 1 .AND. &
        inputF%geometry%air_path_in + inputF%geometry%air_path_out <= 0.0_C_DOUBLE .AND. &
        verbose == 1) THEN
                WRITE (output_unit, '(A)') 'GIXRF: ambient layers present but air_path_in/out '//&
                'are zero: the primary and reflected beams will not interact in the ambient medium'
        ENDIF

        IF (.NOT. C_ASSOCIATED(nff_dir)) RETURN
        dir = c_string_to_fortran(nff_dir)
        IF (LEN_TRIM(dir) == 0) RETURN

        DO i=1,inputF%composition%n_layers
                DO j=1,inputF%composition%layers(i)%n_elements
                        Z = inputF%composition%layers(i)%Z(j)
                        IF (Z < 1 .OR. Z > GIXRF_MAXZ) CYCLE
                        IF (nff_tables(Z)%present) CYCLE
                        CALL xmi_gixrf_read_nff(dir, Z, verbose)
                ENDDO
        ENDDO
ENDSUBROUTINE xmi_gixrf_init

FUNCTION c_string_to_fortran(cptr) RESULT(rv)
        IMPLICIT NONE
        TYPE (C_PTR), INTENT(IN) :: cptr
        CHARACTER (LEN=:), ALLOCATABLE :: rv
        CHARACTER (KIND=C_CHAR), DIMENSION(:), POINTER :: chars
        INTEGER :: n
        INTERFACE
                FUNCTION strlen(s) BIND(C,NAME='strlen')
                        IMPORT :: C_PTR, C_SIZE_T
                        TYPE (C_PTR), VALUE :: s
                        INTEGER (C_SIZE_T) :: strlen
                ENDFUNCTION
        ENDINTERFACE

        n = INT(strlen(cptr))
        CALL C_F_POINTER(cptr, chars, [n])
        ALLOCATE(CHARACTER(LEN=n) :: rv)
        rv = TRANSFER(chars(1:n), rv)
ENDFUNCTION c_string_to_fortran

!
! Read a Henke style .nff file: header line, then columns E(eV) f1 f2.
! Rows with f1 = -9999 (no data) are skipped.
!
SUBROUTINE xmi_gixrf_read_nff(dir, Z, verbose)
        IMPLICIT NONE
        CHARACTER (LEN=*), INTENT(IN) :: dir
        INTEGER, INTENT(IN) :: Z
        INTEGER (C_INT), INTENT(IN) :: verbose
        CHARACTER (LEN=3) :: symbol
        CHARACTER (LEN=:), ALLOCATABLE :: fname
        CHARACTER (LEN=512) :: line
        INTEGER :: unit, ios, n, i
        REAL (C_DOUBLE) :: e, f1, f2
        REAL (C_DOUBLE), DIMENSION(:), ALLOCATABLE :: te, tf1, tf2
        LOGICAL :: exists

        symbol = AtomicNumberToSymbol(INT(Z, C_INT))
        DO i=1,LEN_TRIM(symbol)
                IF (symbol(i:i) >= 'A' .AND. symbol(i:i) <= 'Z') &
                symbol(i:i) = ACHAR(IACHAR(symbol(i:i))+32)
        ENDDO
        fname = dir // '/' // TRIM(symbol) // '.nff'
        INQUIRE(FILE=fname, EXIST=exists)
        IF (.NOT. exists) RETURN

        ALLOCATE(te(1024), tf1(1024), tf2(1024))
        n = 0
        OPEN(NEWUNIT=unit, FILE=fname, STATUS='OLD', ACTION='READ', IOSTAT=ios)
        IF (ios /= 0) RETURN
        DO
                READ (unit, '(A)', IOSTAT=ios) line
                IF (ios /= 0) EXIT
                READ (line, *, IOSTAT=ios) e, f1, f2
                IF (ios /= 0) CYCLE !header or garbage
                IF (f1 < -9000.0_C_DOUBLE) CYCLE
                n = n + 1
                IF (n > SIZE(te)) THEN
                        te = [te, te] ; tf1 = [tf1, tf1] ; tf2 = [tf2, tf2]
                ENDIF
                te(n) = e/1000.0_C_DOUBLE
                tf1(n) = f1
                tf2(n) = f2
        ENDDO
        CLOSE(unit)

        IF (n < 2) RETURN
        nff_tables(Z)%energies = te(1:n)
        nff_tables(Z)%f1 = tf1(1:n)
        nff_tables(Z)%f2 = tf2(1:n)
        nff_tables(Z)%present = .TRUE.
        nff_any = .TRUE.
        IF (verbose == 1) THEN
                WRITE (output_unit, '(A,A,A,I0,A)') 'GIXRF: using f1/f2 table ', &
                fname, ' (', n, ' points)'
        ENDIF
ENDSUBROUTINE xmi_gixrf_read_nff

!
! Linear interpolation in an nff table (log-log would be more accurate for
! f2 but the Henke grid is dense near edges; linear keeps the edge sharp)
!
SUBROUTINE nff_interpolate(tab, E, f1, f2)
        IMPLICIT NONE
        TYPE (xmi_gixrf_nff), INTENT(IN) :: tab
        REAL (C_DOUBLE), INTENT(IN) :: E
        REAL (C_DOUBLE), INTENT(OUT) :: f1, f2
        INTEGER :: lo, hi, mid, n
        REAL (C_DOUBLE) :: w

        n = SIZE(tab%energies)
        IF (E <= tab%energies(1)) THEN
                f1 = tab%f1(1) ; f2 = tab%f2(1) ; RETURN
        ELSEIF (E >= tab%energies(n)) THEN
                f1 = tab%f1(n) ; f2 = tab%f2(n) ; RETURN
        ENDIF
        lo = 1 ; hi = n
        DO WHILE (hi - lo > 1)
                mid = (lo + hi)/2
                IF (tab%energies(mid) > E) THEN
                        hi = mid
                ELSE
                        lo = mid
                ENDIF
        ENDDO
        w = (E - tab%energies(lo))/(tab%energies(hi) - tab%energies(lo))
        f1 = tab%f1(lo) + w*(tab%f1(hi) - tab%f1(lo))
        f2 = tab%f2(lo) + w*(tab%f2(hi) - tab%f2(lo))
ENDSUBROUTINE nff_interpolate

!
! delta and beta of a layer at energy E (keV).
! mu_mass: total mass attenuation coefficient of the layer (cm2/g) as
! used by the Monte Carlo (photon%mus); used for beta of elements without
! an f2 override.
!
SUBROUTINE xmi_gixrf_optical_constants(layer, E, mu_mass, delta, beta)
        IMPLICIT NONE
        TYPE (xmi_layer), INTENT(IN) :: layer
        REAL (C_DOUBLE), INTENT(IN) :: E, mu_mass
        REAL (C_DOUBLE), INTENT(OUT) :: delta, beta
        INTEGER :: i
        INTEGER (C_INT) :: Z
        REAL (C_DOUBLE) :: f1, f2, sum_d, sum_b, mu_override, aw

        sum_d = 0.0_C_DOUBLE
        sum_b = 0.0_C_DOUBLE
        mu_override = 0.0_C_DOUBLE
        DO i=1,layer%n_elements
                Z = layer%Z(i)
                aw = AtomicWeight(Z)
                IF (nff_any .AND. Z <= GIXRF_MAXZ) THEN
                        IF (nff_tables(Z)%present) THEN
                                CALL nff_interpolate(nff_tables(Z), E, f1, f2)
                                sum_d = sum_d + layer%weight(i)*f1/aw
                                sum_b = sum_b + layer%weight(i)*f2/aw
                                !remove this element from the MC mu
                                mu_override = mu_override + &
                                layer%weight(i)*CS_Total_Kissel(Z, E)
                                CYCLE
                        ENDIF
                ENDIF
                sum_d = sum_d + layer%weight(i)*(REAL(Z, C_DOUBLE) + Fi(Z, E))/aw
        ENDDO
        delta = GIXRF_KD*layer%density*sum_d/E/E
        !beta = mu_lin * lambda / (4 pi)
        beta = GIXRF_KD*layer%density*sum_b/E/E + &
        (mu_mass - mu_override)*layer%density*GIXRF_HC/(4.0_C_DOUBLE*GIXRF_PI*E)
ENDSUBROUTINE xmi_gixrf_optical_constants

!
! Solve the wave field in the stratified medium.
!   E: energy (keV), sinphi: sine of glancing angle w.r.t. the surface,
!   mus: mass attenuation coefficient of each layer at E (cm2/g)
!
SUBROUTINE xmi_gixrf_field(composition, E, sinphi, mus, sol)
        IMPLICIT NONE
        TYPE (xmi_composition), INTENT(IN) :: composition
        REAL (C_DOUBLE), INTENT(IN) :: E, sinphi
        REAL (C_DOUBLE), DIMENSION(:), INTENT(IN) :: mus
        TYPE (xmi_gixrf_solution), INTENT(INOUT) :: sol
        REAL (C_DOUBLE), DIMENSION(:), ALLOCATABLE :: delta, beta, d, sigma
        INTEGER :: j, N, ref

        !the layers above the reference layer form the ambient medium (e.g.
        !air): they are not part of the optical stack (n = 1)
        ref = composition%reference_layer
        N = composition%n_layers - ref + 1
        ALLOCATE(delta(N), beta(N), d(N), sigma(N))
        DO j=1,N
                CALL xmi_gixrf_optical_constants(composition%layers(ref+j-1), E, &
                mus(ref+j-1), delta(j), beta(j))
                d(j) = composition%layers(ref+j-1)%thickness
                sigma(j) = composition%layers(ref+j-1)%roughness
        ENDDO
        CALL xmi_gixrf_stack(N, E, sinphi, delta, beta, d, sigma, sol)
ENDSUBROUTINE xmi_gixrf_field

!
! Generic stack solver (also used by tests / diagnostic tool)
!   sigma(j): rms roughness (cm) of the TOP interface of layer j
!
SUBROUTINE xmi_gixrf_stack(N, E, sinphi, delta, beta, d, sigma, sol)
        IMPLICIT NONE
        INTEGER, INTENT(IN) :: N
        REAL (C_DOUBLE), INTENT(IN) :: E, sinphi
        REAL (C_DOUBLE), DIMENSION(N), INTENT(IN) :: delta, beta, d, sigma
        TYPE (xmi_gixrf_solution), INTENT(INOUT) :: sol

        COMPLEX (C_DOUBLE_COMPLEX), DIMENSION(0:N+1) :: X
        COMPLEX (C_DOUBLE_COMPLEX), DIMENSION(0:N) :: r, t
        COMPLEX (C_DOUBLE_COMPLEX) :: eps_m1, ph, denom
        COMPLEX (C_DOUBLE_COMPLEX), PARAMETER :: ci = (0.0_C_DOUBLE, 1.0_C_DOUBLE)
        REAL (C_DOUBLE) :: s2, sig
        INTEGER :: j

        IF (.NOT. ALLOCATED(sol%kz) .OR. sol%n_layers /= N) THEN
                IF (ALLOCATED(sol%kz)) THEN
                        DEALLOCATE(sol%n2, sol%kz, sol%amp_down, sol%amp_up_bot, &
                        sol%d, sol%absorbed, sol%delta, sol%beta)
                ENDIF
                ALLOCATE(sol%n2(0:N+1), sol%kz(0:N+1), sol%amp_down(0:N+1),&
                sol%amp_up_bot(0:N+1), sol%d(0:N+1), sol%absorbed(N), &
                sol%delta(N), sol%beta(N))
        ENDIF
        sol%n_layers = N
        sol%sinphi = sinphi
        sol%k = 2.0_C_DOUBLE*GIXRF_PI*E/GIXRF_HC
        sol%delta = delta
        sol%beta = beta
        sol%d(0) = 0.0_C_DOUBLE
        sol%d(1:N) = d
        sol%d(N+1) = 0.0_C_DOUBLE

        s2 = sinphi*sinphi

        !wavevector z-components; n^2 - cos^2 = sin^2 + (n^2 - 1) avoids
        !catastrophic cancellation
        sol%n2(0) = (1.0_C_DOUBLE, 0.0_C_DOUBLE)
        sol%kz(0) = CMPLX(sol%k*sinphi, 0.0_C_DOUBLE, C_DOUBLE_COMPLEX)
        DO j=1,N
                eps_m1 = CMPLX(-delta(j), beta(j), C_DOUBLE_COMPLEX)*&
                CMPLX(2.0_C_DOUBLE - delta(j), beta(j), C_DOUBLE_COMPLEX)
                sol%n2(j) = 1.0_C_DOUBLE + eps_m1
                !principal branch: argument in upper half plane -> Im(kz) >= 0
                sol%kz(j) = sol%k*SQRT(s2 + eps_m1)
        ENDDO
        sol%n2(N+1) = sol%n2(0)
        sol%kz(N+1) = sol%kz(0)

        !Fresnel coefficients (s-polarization; at grazing angles s and p
        !differ by O(delta)) with Nevot-Croce roughness factors
        DO j=0,N
                r(j) = (sol%kz(j) - sol%kz(j+1))/(sol%kz(j) + sol%kz(j+1))
                t(j) = 2.0_C_DOUBLE*sol%kz(j)/(sol%kz(j) + sol%kz(j+1))
                IF (j < N) THEN
                        sig = sigma(j+1)
                ELSE
                        sig = 0.0_C_DOUBLE
                ENDIF
                IF (sig > 0.0_C_DOUBLE) THEN
                        r(j) = r(j)*EXP(-2.0_C_DOUBLE*sol%kz(j)*sol%kz(j+1)*sig*sig)
                        t(j) = t(j)*EXP(0.5_C_DOUBLE*(sol%kz(j) - sol%kz(j+1))**2*sig*sig)
                ENDIF
        ENDDO

        !Parratt recursion from the bottom: X(j) = B/A at the top of medium j
        X(N+1) = (0.0_C_DOUBLE, 0.0_C_DOUBLE)
        DO j=N,0,-1
                X(j) = (r(j) + X(j+1))/(1.0_C_DOUBLE + r(j)*X(j+1))
                IF (j > 0) X(j) = X(j)*EXP(2.0_C_DOUBLE*ci*sol%kz(j)*sol%d(j))
        ENDDO
        sol%R = ABS(X(0))**2

        !downward propagation of amplitudes, incident amplitude 1
        sol%amp_down(0) = (1.0_C_DOUBLE, 0.0_C_DOUBLE)
        sol%amp_up_bot(0) = X(0)
        DO j=0,N
                IF (j > 0) THEN
                        ph = EXP(ci*sol%kz(j)*sol%d(j))
                ELSE
                        ph = (1.0_C_DOUBLE, 0.0_C_DOUBLE)
                ENDIF
                denom = 1.0_C_DOUBLE + r(j)*X(j+1)
                !reflected amplitude at the bottom of medium j
                sol%amp_up_bot(j) = sol%amp_down(j)*ph*(r(j) + X(j+1))/denom
                sol%amp_down(j+1) = t(j)*sol%amp_down(j)*ph/denom
        ENDDO
        sol%amp_up_bot(N+1) = (0.0_C_DOUBLE, 0.0_C_DOUBLE)
        sol%T = ABS(sol%amp_down(N+1))**2

        !absorbed fraction per layer
        sol%A_total = 0.0_C_DOUBLE
        DO j=1,N
                sol%absorbed(j) = xmi_gixrf_cumulative(sol, j, sol%d(j))
                sol%A_total = sol%A_total + sol%absorbed(j)
        ENDDO
ENDSUBROUTINE xmi_gixrf_stack

!
! Normalisation factor of the absorbed-power density in layer j
!
PURE FUNCTION absorption_prefactor(sol, j) RESULT(rv)
        TYPE (xmi_gixrf_solution), INTENT(IN) :: sol
        INTEGER, INTENT(IN) :: j
        REAL (C_DOUBLE) :: rv
        rv = sol%k*sol%k*AIMAG(sol%n2(j))/REAL(sol%kz(0), C_DOUBLE)
ENDFUNCTION absorption_prefactor

!
! |E_j(u)|^2, u = depth below the top of layer j
!
FUNCTION xmi_gixrf_eval_intensity(sol, j, u, down, up) RESULT(rv)
        IMPLICIT NONE
        TYPE (xmi_gixrf_solution), INTENT(IN) :: sol
        INTEGER, INTENT(IN) :: j
        REAL (C_DOUBLE), INTENT(IN) :: u
        REAL (C_DOUBLE), INTENT(OUT), OPTIONAL :: down, up
        REAL (C_DOUBLE) :: rv
        COMPLEX (C_DOUBLE_COMPLEX), PARAMETER :: ci = (0.0_C_DOUBLE, 1.0_C_DOUBLE)
        COMPLEX (C_DOUBLE_COMPLEX) :: ed, eu

        ed = sol%amp_down(j)*EXP(ci*sol%kz(j)*u)
        eu = sol%amp_up_bot(j)*EXP(ci*sol%kz(j)*(sol%d(j) - u))
        rv = ABS(ed + eu)**2
        IF (PRESENT(down)) down = ABS(ed)**2
        IF (PRESENT(up)) up = ABS(eu)**2
ENDFUNCTION xmi_gixrf_eval_intensity

!
! Cumulative absorbed fraction in layer j between the top of the layer and
! depth u (analytic integral of the absorbed-power density)
!
FUNCTION xmi_gixrf_cumulative(sol, j, u) RESULT(rv)
        IMPLICIT NONE
        TYPE (xmi_gixrf_solution), INTENT(IN) :: sol
        INTEGER, INTENT(IN) :: j
        REAL (C_DOUBLE), INTENT(IN) :: u
        REAL (C_DOUBLE) :: rv
        REAL (C_DOUBLE) :: a, b, dd, t1, t2, x
        COMPLEX (C_DOUBLE_COMPLEX) :: C, osc
        COMPLEX (C_DOUBLE_COMPLEX), PARAMETER :: ci = (0.0_C_DOUBLE, 1.0_C_DOUBLE)

        b = REAL(sol%kz(j), C_DOUBLE)
        a = AIMAG(sol%kz(j))
        dd = sol%d(j)

        ! downward wave: |A|^2 (1-exp(-2au))/(2a)
        x = 2.0_C_DOUBLE*a*u
        IF (x > 1.0E-12_C_DOUBLE) THEN
                t1 = -expm1(-x)/(2.0_C_DOUBLE*a)
        ELSE
                t1 = u
        ENDIF
        t1 = t1*ABS(sol%amp_down(j))**2

        ! upward wave (referenced to the bottom of the layer):
        ! |Bb|^2 (exp(-2a(d-u)) - exp(-2ad))/(2a)
        x = 2.0_C_DOUBLE*a*u
        IF (x > 1.0E-12_C_DOUBLE) THEN
                t2 = EXP(-2.0_C_DOUBLE*a*(dd - u))*(-expm1(-x))/(2.0_C_DOUBLE*a)
        ELSE
                t2 = u*EXP(-2.0_C_DOUBLE*a*(dd - u))
        ENDIF
        t2 = t2*ABS(sol%amp_up_bot(j))**2

        ! interference term: 2 Re[C (exp(2ibu)-1)/(2ib)],
        ! C = A conj(Bb) exp(-i conj(kz) d)
        C = sol%amp_down(j)*CONJG(sol%amp_up_bot(j))*&
        EXP(-ci*CONJG(sol%kz(j))*dd)
        x = 2.0_C_DOUBLE*b*u
        IF (ABS(x) > 1.0E-8_C_DOUBLE) THEN
                osc = (EXP(ci*x) - 1.0_C_DOUBLE)/(2.0_C_DOUBLE*ci*b)
        ELSE
                osc = CMPLX(u, 0.0_C_DOUBLE, C_DOUBLE_COMPLEX)
        ENDIF

        rv = absorption_prefactor(sol, j)*(t1 + t2 + 2.0_C_DOUBLE*REAL(C*osc, C_DOUBLE))
        rv = MAX(rv, 0.0_C_DOUBLE)
ENDFUNCTION xmi_gixrf_cumulative

!
! Sample a depth u in layer j such that cumulative(u) = xi * absorbed(j)
! (bisection: the cumulative is monotonic, the integrand being >= 0)
!
FUNCTION xmi_gixrf_sample_depth(sol, j, xi) RESULT(u)
        IMPLICIT NONE
        TYPE (xmi_gixrf_solution), INTENT(IN) :: sol
        INTEGER, INTENT(IN) :: j
        REAL (C_DOUBLE), INTENT(IN) :: xi
        REAL (C_DOUBLE) :: u, lo, hi, target_val, total, a
        INTEGER :: it

        total = sol%absorbed(j)
        target_val = xi*total
        lo = 0.0_C_DOUBLE
        hi = sol%d(j)
        !for strongly absorbing thick layers restrict the search interval
        a = AIMAG(sol%kz(j))
        IF (a > 0.0_C_DOUBLE) THEN
                IF (50.0_C_DOUBLE/a < hi .AND. &
                xmi_gixrf_cumulative(sol, j, 50.0_C_DOUBLE/a) >= target_val) &
                hi = 50.0_C_DOUBLE/a
        ENDIF
        DO it=1,200
                u = 0.5_C_DOUBLE*(lo + hi)
                IF (xmi_gixrf_cumulative(sol, j, u) < target_val) THEN
                        lo = u
                ELSE
                        hi = u
                ENDIF
                IF (hi - lo <= 1.0E-12_C_DOUBLE*MAX(hi, 1.0E-10_C_DOUBLE)) EXIT
        ENDDO
        u = 0.5_C_DOUBLE*(lo + hi)
ENDFUNCTION xmi_gixrf_sample_depth

!
! Optical depth along a ray in the ambient medium (layers 1..ref-1 above the
! sample surface), from the footprint (s = 0) up to distance s = L along the
! ray, the ray making glancing angle phi with the surface: the height above
! the surface is s*sin(phi). Beyond the top of layer 1 there is vacuum.
!
FUNCTION ambient_tau(composition, mus, sinphi, L) RESULT(tau)
        IMPLICIT NONE
        TYPE (xmi_composition), INTENT(IN) :: composition
        REAL (C_DOUBLE), DIMENSION(:), INTENT(IN) :: mus
        REAL (C_DOUBLE), INTENT(IN) :: sinphi, L
        REAL (C_DOUBLE) :: tau, s_lo, s_hi, h
        INTEGER :: k

        tau = 0.0_C_DOUBLE
        h = 0.0_C_DOUBLE
        DO k=composition%reference_layer-1,1,-1
                s_lo = h/sinphi
                h = h + composition%layers(k)%thickness
                s_hi = MIN(h/sinphi, L)
                IF (s_hi > s_lo) tau = tau + &
                mus(k)*composition%layers(k)%density*(s_hi - s_lo)
                IF (s_hi >= L) EXIT
        ENDDO
ENDFUNCTION ambient_tau

!
! Inverse of ambient_tau: distance s from the footprint at which the optical
! depth (measured from the footprint outwards) equals tau; also returns the
! ambient layer containing that point
!
SUBROUTINE ambient_s_at_tau(composition, mus, sinphi, tau, s, layer)
        IMPLICIT NONE
        TYPE (xmi_composition), INTENT(IN) :: composition
        REAL (C_DOUBLE), DIMENSION(:), INTENT(IN) :: mus
        REAL (C_DOUBLE), INTENT(IN) :: sinphi, tau
        REAL (C_DOUBLE), INTENT(OUT) :: s
        INTEGER, INTENT(OUT) :: layer
        REAL (C_DOUBLE) :: acc, s_lo, s_hi, h, mul, dtau
        INTEGER :: k

        acc = 0.0_C_DOUBLE
        h = 0.0_C_DOUBLE
        s = 0.0_C_DOUBLE
        layer = composition%reference_layer - 1
        DO k=composition%reference_layer-1,1,-1
                s_lo = h/sinphi
                h = h + composition%layers(k)%thickness
                s_hi = h/sinphi
                mul = mus(k)*composition%layers(k)%density
                dtau = mul*(s_hi - s_lo)
                layer = k
                IF (acc + dtau >= tau .OR. k == 1) THEN
                        s = s_lo + (tau - acc)/mul
                        RETURN
                ENDIF
                acc = acc + dtau
        ENDDO
ENDSUBROUTINE ambient_s_at_tau

!
! Replace the Beer-Lambert sampling of the first interaction of a source
! photon by:
!   - the incident beam in the ambient medium (air) over air_path_in before
!     the footprint,
!   - the wave-field absorbed-power distribution inside the sample,
!   - the specularly reflected beam (intensity R) in the ambient medium over
!     air_path_out after the footprint.
! Summed over photons, the ambient medium above the footprint sees I0(1+R):
! the interference term of the standing wave above the surface oscillates
! with period lambda/(2 sin phi) (tens of nm) and averages out over the
! (micrometre to millimetre high) excited gas volume.
!
! On return:
!   photon%inside = .TRUE.  -> photon positioned at its first interaction
!                              site, photon%current_layer set
!   photon%inside = .FALSE. -> (brute force only) photon reflected or
!                              transmitted without interacting
!
SUBROUTINE xmi_gixrf_first_interaction(photon, inputF, rng)
        IMPLICIT NONE
        TYPE (xmi_photon), INTENT(INOUT) :: photon
        TYPE (xmi_input), INTENT(IN) :: inputF
        TYPE (easy_rng), INTENT(IN) :: rng
        TYPE (xmi_gixrf_solution) :: sol
        TYPE (xmi_plane) :: plane
        TYPE (xmi_line) :: line
        REAL (C_DOUBLE) :: sinphi, xi, cum, u, depth, down, up, dummy
        REAL (C_DOUBLE) :: tau_in, tau_out, T_in, P_in, P_s, P_out, P_tot
        REAL (C_DOUBLE) :: s, tau, Pesc_out
        REAL (C_DOUBLE), DIMENSION(3) :: nv, footprint, dirv_ref, elecv_ref
        INTEGER :: j, layer, ref, region
        INTEGER, PARAMETER :: REGION_AIR_IN = 1, REGION_SAMPLE = 2, REGION_AIR_OUT = 3

        nv = inputF%geometry%n_sample_orientation
        ref = inputF%composition%reference_layer
        sinphi = DOT_PRODUCT(photon%dirv, nv)

        IF (sinphi <= 1.0E-9_C_DOUBLE) THEN
                !photon does not hit the sample surface
                photon%inside = .FALSE.
                photon%weight = 0.0_C_DOUBLE
                RETURN
        ENDIF

        !footprint: intersection with the sample surface
        line%point = photon%coords
        line%dirv = photon%dirv
        plane%normv = nv
        plane%point = [0.0_C_DOUBLE, 0.0_C_DOUBLE, inputF%composition%layers(ref)%Z_coord_begin]
        IF (xmi_intersection_plane_line(plane, line, footprint) == 0) THEN
                photon%inside = .FALSE.
                photon%weight = 0.0_C_DOUBLE
                RETURN
        ENDIF
        dirv_ref = photon%dirv - 2.0_C_DOUBLE*sinphi*nv
        elecv_ref = photon%elecv - 2.0_C_DOUBLE*DOT_PRODUCT(photon%elecv, nv)*nv

        CALL xmi_gixrf_field(inputF%composition, photon%energy, sinphi, &
        photon%mus, sol)

        tau_in = 0.0_C_DOUBLE
        tau_out = 0.0_C_DOUBLE
        IF (ref > 1) THEN
                tau_in = ambient_tau(inputF%composition, photon%mus, sinphi, &
                inputF%geometry%air_path_in)
                tau_out = ambient_tau(inputF%composition, photon%mus, sinphi, &
                inputF%geometry%air_path_out)
        ENDIF
        T_in = EXP(-tau_in)
        P_in = -expm1(-tau_in)
        P_s = T_in*sol%A_total
        Pesc_out = -expm1(-tau_out)
        P_out = T_in*sol%R*Pesc_out
        P_tot = P_in + P_s + P_out

        IF (P_tot <= 0.0_C_DOUBLE) THEN
                photon%inside = .FALSE.
                photon%weight = 0.0_C_DOUBLE
                RETURN
        ENDIF

        IF (photon%options%use_variance_reduction == 1_C_INT) THEN
                !forced interaction
                photon%weight = photon%weight*P_tot
                xi = easy_rng_uniform(rng)*P_tot
                IF (xi < P_in) THEN
                        region = REGION_AIR_IN
                ELSEIF (xi < P_in + P_s) THEN
                        region = REGION_SAMPLE
                ELSE
                        region = REGION_AIR_OUT
                ENDIF
        ELSE
                xi = easy_rng_uniform(rng)
                IF (xi < P_in) THEN
                        region = REGION_AIR_IN
                ELSE
                        xi = easy_rng_uniform(rng)
                        IF (xi < sol%R) THEN
                                IF (easy_rng_uniform(rng) < Pesc_out) THEN
                                        region = REGION_AIR_OUT
                                ELSE
                                        !specularly reflected, leaves without
                                        !interacting
                                        photon%coords = footprint
                                        photon%dirv = dirv_ref
                                        photon%elecv = elecv_ref
                                        photon%current_layer = MAX(ref - 1, 1)
                                        photon%inside = .FALSE.
                                        RETURN
                                ENDIF
                        ELSEIF (xi < sol%R + sol%A_total) THEN
                                region = REGION_SAMPLE
                        ELSE
                                !transmitted through the whole stack
                                depth = SUM(sol%d(1:sol%n_layers))
                                photon%coords = footprint + photon%dirv*depth/sinphi
                                photon%inside = .FALSE.
                                RETURN
                        ENDIF
                ENDIF
        ENDIF

        SELECT CASE (region)
        CASE (REGION_AIR_IN)
                !optical depth travelled from the start of the air path,
                !converted to optical depth measured from the footprint
                tau = -log1p(-easy_rng_uniform(rng)*P_in)
                CALL ambient_s_at_tau(inputF%composition, photon%mus, sinphi, &
                MAX(tau_in - tau, 0.0_C_DOUBLE), s, layer)
                photon%coords = footprint - photon%dirv*s
                photon%current_layer = layer
                photon%inside = .TRUE.
        CASE (REGION_AIR_OUT)
                tau = -log1p(-easy_rng_uniform(rng)*Pesc_out)
                CALL ambient_s_at_tau(inputF%composition, photon%mus, sinphi, &
                tau, s, layer)
                photon%coords = footprint + dirv_ref*s
                photon%dirv = dirv_ref
                photon%elecv = elecv_ref
                photon%current_layer = layer
                photon%inside = .TRUE.
        CASE (REGION_SAMPLE)
                !select layer
                xi = easy_rng_uniform(rng)*sol%A_total
                cum = 0.0_C_DOUBLE
                layer = sol%n_layers
                DO j=1,sol%n_layers
                        cum = cum + sol%absorbed(j)
                        IF (xi < cum) THEN
                                layer = j
                                EXIT
                        ENDIF
                ENDDO

                !select depth inside layer
                u = xmi_gixrf_sample_depth(sol, layer, easy_rng_uniform(rng))
                depth = SUM(sol%d(1:layer-1)) + u

                !move the photon along its incident direction (the lateral
                !offset due to refraction is negligible compared to the
                !beam footprint)
                photon%coords = footprint + photon%dirv*depth/sinphi
                photon%current_layer = ref - 1 + layer
                photon%inside = .TRUE.

                !incoming direction for the subsequent (Rayleigh/Compton)
                !scattering event: downward (transmitted) or upward
                !(reflected) plane wave according to their local intensities
                dummy = xmi_gixrf_eval_intensity(sol, layer, u, down, up)
                IF (up > 0.0_C_DOUBLE) THEN
                        IF (easy_rng_uniform(rng)*(down + up) < up) THEN
                                photon%dirv = dirv_ref
                                photon%elecv = elecv_ref
                        ENDIF
                ENDIF
        ENDSELECT
ENDSUBROUTINE xmi_gixrf_first_interaction

!
! C-callable diagnostics (used by the xmimsim-gixrf tool)
!
! Angular scan at fixed energy: angles in rad (glancing, w.r.t. surface),
! R(n_angles), T(n_angles), A(n_layers, n_angles) column-major
!
SUBROUTINE xmi_gixrf_scan(inputFPtr, nff_dir, energy, n_angles, angles, R, T, A)&
BIND(C,NAME='xmi_gixrf_scan')
        IMPLICIT NONE
        TYPE (C_PTR), INTENT(IN) :: inputFPtr
        TYPE (C_PTR), VALUE, INTENT(IN) :: nff_dir
        REAL (C_DOUBLE), VALUE, INTENT(IN) :: energy
        INTEGER (C_INT), VALUE, INTENT(IN) :: n_angles
        REAL (C_DOUBLE), DIMENSION(n_angles), INTENT(IN) :: angles
        REAL (C_DOUBLE), DIMENSION(n_angles), INTENT(OUT) :: R, T
        TYPE (C_PTR), VALUE, INTENT(IN) :: A
        REAL (C_DOUBLE), DIMENSION(:,:), POINTER :: A_F
        TYPE (xmi_input), POINTER :: inputF
        TYPE (xmi_gixrf_solution) :: sol
        REAL (C_DOUBLE), DIMENSION(:), ALLOCATABLE :: mus
        INTEGER :: i

        CALL C_F_POINTER(inputFPtr, inputF)
        CALL C_F_POINTER(A, A_F, [inputF%composition%n_layers, INT(n_angles)])
        CALL xmi_gixrf_init(inputF, nff_dir, 0_C_INT)
        mus = xmi_mu_calc(inputF%composition, energy)
        A_F = 0.0_C_DOUBLE
        DO i=1,n_angles
                CALL xmi_gixrf_field(inputF%composition, energy, SIN(angles(i)), mus, sol)
                R(i) = sol%R
                T(i) = sol%T
                !ambient layers (above the reference layer) stay zero
                A_F(inputF%composition%reference_layer:,i) = sol%absorbed
        ENDDO
ENDSUBROUTINE xmi_gixrf_scan

!
! |E(z)|^2 at depths z (cm, measured along the normal from the sample
! surface; z < 0 is above the surface) and the absorbed-power density
! dP/dz (1/cm)
!
SUBROUTINE xmi_gixrf_profile(inputFPtr, nff_dir, energy, angle, n_points, z, I, P)&
BIND(C,NAME='xmi_gixrf_profile')
        IMPLICIT NONE
        TYPE (C_PTR), INTENT(IN) :: inputFPtr
        TYPE (C_PTR), VALUE, INTENT(IN) :: nff_dir
        REAL (C_DOUBLE), VALUE, INTENT(IN) :: energy, angle
        INTEGER (C_INT), VALUE, INTENT(IN) :: n_points
        REAL (C_DOUBLE), DIMENSION(n_points), INTENT(IN) :: z
        REAL (C_DOUBLE), DIMENSION(n_points), INTENT(OUT) :: I, P
        TYPE (xmi_input), POINTER :: inputF
        TYPE (xmi_gixrf_solution) :: sol
        REAL (C_DOUBLE), DIMENSION(:), ALLOCATABLE :: mus
        REAL (C_DOUBLE) :: top
        INTEGER :: ip, j

        CALL C_F_POINTER(inputFPtr, inputF)
        CALL xmi_gixrf_init(inputF, nff_dir, 0_C_INT)
        mus = xmi_mu_calc(inputF%composition, energy)
        CALL xmi_gixrf_field(inputF%composition, energy, SIN(angle), mus, sol)
        DO ip=1,n_points
                IF (z(ip) < 0.0_C_DOUBLE) THEN
                        I(ip) = xmi_gixrf_eval_intensity(sol, 0, z(ip))
                        P(ip) = 0.0_C_DOUBLE
                        CYCLE
                ENDIF
                top = 0.0_C_DOUBLE
                DO j=1,sol%n_layers
                        IF (z(ip) <= top + sol%d(j)) EXIT
                        top = top + sol%d(j)
                ENDDO
                IF (j > sol%n_layers) THEN
                        !below the stack
                        I(ip) = ABS(sol%amp_down(j)*EXP((0.0_C_DOUBLE,1.0_C_DOUBLE)*&
                        sol%kz(j)*(z(ip) - top)))**2
                        P(ip) = 0.0_C_DOUBLE
                ELSE
                        I(ip) = xmi_gixrf_eval_intensity(sol, j, z(ip) - top)
                        P(ip) = absorption_prefactor(sol, j)*I(ip)
                ENDIF
        ENDDO
ENDSUBROUTINE xmi_gixrf_profile

ENDMODULE xmimsim_gixrf
