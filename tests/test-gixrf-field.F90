! Unit tests for the grazing incidence (GIXRF) wave-field solver
PROGRAM test_gixrf_field
USE, INTRINSIC :: ISO_C_BINDING
USE, INTRINSIC :: ISO_FORTRAN_ENV
USE :: xmimsim_gixrf
IMPLICIT NONE

TYPE (xmi_gixrf_solution) :: sol
REAL (C_DOUBLE), PARAMETER :: E = 17.479_C_DOUBLE, HC = 1.239841984E-7_C_DOUBLE
REAL (C_DOUBLE), PARAMETER :: PI = 3.14159265358979323846_C_DOUBLE
!Ni 20 nm / C 10 nm / Si 0.5 mm
REAL (C_DOUBLE), DIMENSION(3) :: delta = [6.4E-6_C_DOUBLE, 1.5E-6_C_DOUBLE, 1.58E-6_C_DOUBLE]
REAL (C_DOUBLE), DIMENSION(3) :: beta = [2.2E-7_C_DOUBLE, 1.0E-9_C_DOUBLE, 8.5E-9_C_DOUBLE]
REAL (C_DOUBLE), DIMENSION(3) :: d = [20E-7_C_DOUBLE, 10E-7_C_DOUBLE, 0.05_C_DOUBLE]
REAL (C_DOUBLE), DIMENSION(3) :: sigma0 = 0.0_C_DOUBLE, sigma
REAL (C_DOUBLE), DIMENSION(9) :: phis = [0.3, 1.0, 1.78, 2.5, 3.5, 4.0, 6.0, 20.0, 300.0]
REAL (C_DOUBLE) :: k, s, R_ana, mu, sp, u, ubl, q, Rsmooth
COMPLEX (C_DOUBLE_COMPLEX) :: kz0, kz1
INTEGER :: i, nfail

nfail = 0
k = 2.0_C_DOUBLE*PI*E/HC

! 1. Fresnel reflectivity of a single thick interface
DO i=1,SIZE(phis)
        s = SIN(phis(i)*1E-3_C_DOUBLE)
        CALL xmi_gixrf_stack(1, E, s, delta(3:3), beta(3:3), [10.0_C_DOUBLE], [0.0_C_DOUBLE], sol)
        kz0 = k*s
        kz1 = k*SQRT(s*s + CMPLX(-delta(3), beta(3), C_DOUBLE_COMPLEX)*&
        CMPLX(2.0_C_DOUBLE-delta(3), beta(3), C_DOUBLE_COMPLEX))
        R_ana = ABS((kz0-kz1)/(kz0+kz1))**2
        CALL check(ABS(sol%R-R_ana) <= 1E-10_C_DOUBLE*MAX(R_ana,1E-12_C_DOUBLE) + 1E-14_C_DOUBLE, 'Fresnel R', phis(i))
        CALL check(ABS(sol%R + sol%A_total - 1.0_C_DOUBLE) < 1E-10_C_DOUBLE, 'bulk R+A=1', phis(i))
ENDDO

! 2. energy conservation in a smooth multilayer + sampling consistency
DO i=1,SIZE(phis)
        s = SIN(phis(i)*1E-3_C_DOUBLE)
        CALL xmi_gixrf_stack(3, E, s, delta, beta, d, sigma0, sol)
        CALL check(ABS(sol%R + sol%T + sol%A_total - 1.0_C_DOUBLE) < 1E-10_C_DOUBLE, 'R+T+A=1', phis(i))
        u = xmi_gixrf_sample_depth(sol, 1, 0.37_C_DOUBLE)
        CALL check(ABS(xmi_gixrf_cumulative(sol, 1, u)/sol%absorbed(1) - 0.37_C_DOUBLE) < 1E-8_C_DOUBLE, &
        'depth sampling inverse', phis(i))
        CALL check(u >= 0.0_C_DOUBLE .AND. u <= d(1), 'depth inside layer', phis(i))
ENDDO

! 3. large angle limit = Beer-Lambert (refracted path)
s = SIN(0.3_C_DOUBLE)
CALL xmi_gixrf_stack(1, E, s, delta(3:3), beta(3:3), d(3:3), [0.0_C_DOUBLE], sol)
mu = 4.0_C_DOUBLE*PI*beta(3)*E/HC
sp = SQRT(s*s - 2.0_C_DOUBLE*delta(3))
CALL check(ABS(sol%A_total - (1.0_C_DOUBLE-sol%R)*(1.0_C_DOUBLE-EXP(-mu*d(3)/sp))) < 1E-5_C_DOUBLE, &
'Beer-Lambert absorbed fraction', 300.0_C_DOUBLE)
DO i=1,9
        q = i/10.0_C_DOUBLE
        u = xmi_gixrf_sample_depth(sol, 1, q)
        ubl = -LOG(1.0_C_DOUBLE - q*(1.0_C_DOUBLE-EXP(-mu*d(3)/sp)))*sp/mu
        CALL check(ABS(u/ubl - 1.0_C_DOUBLE) < 1E-4_C_DOUBLE, 'Beer-Lambert depth quantile', q)
ENDDO

! 4. roughness: sigma -> 0 reproduces the smooth result, finite sigma damps R at large q
sigma = 1E-12_C_DOUBLE
s = SIN(10E-3_C_DOUBLE)
CALL xmi_gixrf_stack(3, E, s, delta, beta, d, sigma0, sol)
Rsmooth = sol%R
CALL xmi_gixrf_stack(3, E, s, delta, beta, d, sigma, sol)
CALL check(ABS(sol%R/Rsmooth - 1.0_C_DOUBLE) < 1E-6_C_DOUBLE, 'sigma->0 limit', 10.0_C_DOUBLE)
sigma = 0.5E-7_C_DOUBLE
CALL xmi_gixrf_stack(3, E, s, delta, beta, d, sigma, sol)
CALL check(sol%R < Rsmooth, 'roughness damps R', 10.0_C_DOUBLE)

! 5. total reflection: evanescent field, absorption confined to the top
s = SIN(0.5E-3_C_DOUBLE)
CALL xmi_gixrf_stack(1, E, s, delta(3:3), beta(3:3), d(3:3), [0.0_C_DOUBLE], sol)
u = xmi_gixrf_sample_depth(sol, 1, 0.99_C_DOUBLE)
CALL check(u < 20E-7_C_DOUBLE, 'evanescent penetration < 20 nm', 0.5_C_DOUBLE)
CALL check(sol%R > 0.99_C_DOUBLE, 'total reflection R > 0.99', 0.5_C_DOUBLE)

IF (nfail > 0) THEN
        WRITE (error_unit, '(I0,A)') nfail, ' GIXRF checks failed'
        STOP 1
ENDIF
WRITE (output_unit, '(A)') 'all GIXRF field checks passed'

CONTAINS

SUBROUTINE check(ok, what, par)
        LOGICAL, INTENT(IN) :: ok
        CHARACTER (LEN=*), INTENT(IN) :: what
        REAL (C_DOUBLE), INTENT(IN) :: par
        IF (.NOT. ok) THEN
                nfail = nfail + 1
                WRITE (error_unit, '(A,A,A,G14.6)') 'FAIL: ', what, ' at ', par
        ENDIF
ENDSUBROUTINE
END PROGRAM test_gixrf_field
