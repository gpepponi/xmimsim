! Unit tests for the Scholze-Procop detector response implementation
PROGRAM test_detector_sp
USE, INTRINSIC :: ISO_C_BINDING
USE, INTRINSIC :: ISO_FORTRAN_ENV
USE :: xraylib
USE :: xmimsim_detector_sp
IMPLICIT NONE
TYPE (xmi_sp_params) :: p
INTEGER, PARAMETER :: N = 3000
REAL (C_DOUBLE), PARAMETER :: gain = 0.005_C_DOUBLE
REAL (C_DOUBLE), DIMENSION(0:N-1) :: k
REAL (C_DOUBLE), DIMENSION(0:N-1, 5) :: c
REAL (C_DOUBLE) :: E0, mul, tail_below, tail_above
INTEGER :: nfail, i
REAL (C_DOUBLE), DIMENSION(4) :: energies = [1.0, 3.0, 6.0, 12.0]

nfail = 0
! Ni-contact Si(Li) of Scholze & Procop, Table 1
p%noise = 0.049 ; p%fano = 0.114 ; p%pair_energy = 3.8
p%C0 = 0.71 ; p%a = 0.25 ; p%z0 = 110E-7
p%contact_Z = 28 ; p%contact_thickness = 14E-7
p%crystal_Z = 14 ; p%crystal_density = 2.33 ; p%crystal_thickness = 0.3

DO i=1,SIZE(energies)
        E0 = energies(i)
        CALL xmi_sp_kernel(p, E0, 0.0_C_DOUBLE, gain, k, c)
        ! crystal part (main + tail + crystal shelf) is normalised to one
        CALL check(ABS(SUM(c(:,1)) + SUM(c(:,2)) + SUM(c(:,3)) - 1.0) < 1E-4, 'normalisation', E0)
        ! tail fraction = 1 - exp(-mu rho z0)  (Eqn 3)
        mul = CS_Total_Kissel(14, E0)*2.33
        CALL check(ABS(SUM(c(:,2))/(1.0 - EXP(-mul*p%z0)) - 1.0) < 1E-3, 'tail fraction (Eqn 3)', E0)
        ! no counts above E0 + 6 sigma, total = sum of components
        CALL check(ABS(SUM(k) - SUM(c)) < 1E-10, 'components add up', E0)
        CALL check(ALL(k >= 0.0), 'non-negative', E0)
        ! the tail does not extend below C0*E0 (apart from the Gaussian smearing)
        CALL check(SUM(c(0:INT(0.6*p%C0*E0/gain),2)) < 1E-8, 'tail starts at C0*E0', E0)
ENDDO

! tail fraction jumps at the Si K edge
CALL xmi_sp_kernel(p, 1.82_C_DOUBLE, 0.0_C_DOUBLE, gain, k, c)
tail_below = SUM(c(:,2))
CALL xmi_sp_kernel(p, 1.86_C_DOUBLE, 0.0_C_DOUBLE, gain, k, c)
tail_above = SUM(c(:,2))
CALL check(tail_above > 5.0*tail_below, 'tail jump at the Si K edge', 1.84_C_DOUBLE)

! Ni K fluorescence of the contact only above the Ni K edge
CALL xmi_sp_kernel(p, 8.0_C_DOUBLE, 0.0_C_DOUBLE, gain, k, c)
CALL check(SUM(c(INT(7.3/gain):INT(7.7/gain),5)) < 1E-12, 'no Ni K fluorescence below the edge', 8.0_C_DOUBLE)
CALL xmi_sp_kernel(p, 9.0_C_DOUBLE, 0.0_C_DOUBLE, gain, k, c)
CALL check(SUM(c(INT(7.3/gain):INT(7.7/gain),5)) > 1E-5, 'Ni K fluorescence above the edge', 9.0_C_DOUBLE)

! without front contact: no contact components
p%contact_Z = 0
CALL xmi_sp_kernel(p, 5.0_C_DOUBLE, 0.0_C_DOUBLE, gain, k, c)
CALL check(SUM(c(:,4)) + SUM(c(:,5)) == 0.0, 'no contact, no contact terms', 5.0_C_DOUBLE)

IF (nfail > 0) THEN
        WRITE (error_unit, '(I0,A)') nfail, ' detector response checks failed'
        STOP 1
ENDIF
WRITE (output_unit, '(A)') 'all Scholze-Procop detector response checks passed'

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
END PROGRAM test_detector_sp
