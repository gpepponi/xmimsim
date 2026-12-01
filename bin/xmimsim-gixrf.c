/*
Copyright (C) 2026 Tom Schoonjans, Giancarlo Pepponi and contributors

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <http://www.gnu.org/licenses/>.
*/

/*
 * xmimsim-gixrf: wave-field diagnostics for the sample described in an
 * XMSI file, using the same solver as the GIXRF mode of xmimsim:
 *
 *  - angular scan: specular reflectivity R, transmission T and the
 *    fraction of the primary beam absorbed in each layer (CSV)
 *  - depth profile at a fixed angle: |E(z)|^2 (standing wave above the
 *    surface, evanescent / standing field below) and absorbed-power
 *    density dP/dz (CSV)
 *
 * Angles are glancing angles w.r.t. the sample surface in mrad, depths in nm.
 */

#include <config.h>
#include "xmi_msim.h"
#include <glib.h>
#include <stdio.h>
#include <stdlib.h>
#include <math.h>

extern void xmi_gixrf_scan(xmi_inputFPtr *inputFPtr, const char *nff_dir, double energy, int n_angles, double *angles, double *R, double *T, double *A);
extern void xmi_gixrf_profile(xmi_inputFPtr *inputFPtr, const char *nff_dir, double energy, double angle, int n_points, double *z, double *I, double *P);

int main(int argc, char *argv[]) {
	double energy = 17.479;
	double angle_start = 0.1, angle_end = 10.0, angle_step = 0.05;
	double profile_angle = -1.0;
	double z_min = -20.0, z_max = 100.0, z_step = 0.1;
	gchar *nff_dir = NULL;
	GError *error = NULL;
	xmi_inputFPtr inputFPtr;
	int i, j;

	GOptionEntry entries[] = {
		{"energy", 'e', 0, G_OPTION_ARG_DOUBLE, &energy, "Photon energy (keV), default 17.479 (Mo-Ka)", "E"},
		{"angle-start", 0, 0, G_OPTION_ARG_DOUBLE, &angle_start, "Scan start (mrad)", "A"},
		{"angle-end", 0, 0, G_OPTION_ARG_DOUBLE, &angle_end, "Scan end (mrad)", "A"},
		{"angle-step", 0, 0, G_OPTION_ARG_DOUBLE, &angle_step, "Scan step (mrad)", "A"},
		{"profile", 'p', 0, G_OPTION_ARG_DOUBLE, &profile_angle, "Print the depth profile at this angle (mrad) instead of the angular scan", "A"},
		{"z-min", 0, 0, G_OPTION_ARG_DOUBLE, &z_min, "Profile start depth (nm, negative = above surface)", "Z"},
		{"z-max", 0, 0, G_OPTION_ARG_DOUBLE, &z_max, "Profile end depth (nm)", "Z"},
		{"z-step", 0, 0, G_OPTION_ARG_DOUBLE, &z_step, "Profile depth step (nm)", "Z"},
		{"nff-dir", 0, 0, G_OPTION_ARG_FILENAME, &nff_dir, "Directory with Henke <symbol>.nff f1/f2 tables", "DIR"},
		{NULL}
	};

	GOptionContext *context = g_option_context_new("XMSI-file");
	g_option_context_add_main_entries(context, entries, NULL);
	g_option_context_set_summary(context, "xmimsim-gixrf: X-ray standing wave / evanescent field diagnostics for the sample in an XMSI file");
	if (!g_option_context_parse(context, &argc, &argv, &error)) {
		fprintf(stderr, "option parsing failed: %s\n", error->message);
		return 1;
	}
	if (argc != 2) {
		fprintf(stderr, "%s\n", g_option_context_get_help(context, TRUE, NULL));
		return 1;
	}

	if (xmi_xmlLoadCatalog(&error) == FALSE) {
		fprintf(stderr, "could not load XML catalog: %s\n", error->message);
		return 1;
	}

	xmi_input *input = xmi_input_read_from_xml_file(argv[1], &error);
	if (input == NULL) {
		fprintf(stderr, "could not read %s: %s\n", argv[1], error->message);
		return 1;
	}
	xmi_input_C2F(input, &inputFPtr);
	if (xmi_init_input(&inputFPtr) == 0) {
		fprintf(stderr, "could not initialize input\n");
		return 1;
	}

	int n_layers = input->composition->n_layers;

	if (profile_angle > 0.0) {
		int n = (int) floor((z_max - z_min) / z_step + 0.5) + 1;
		double *z = g_malloc(sizeof(double) * n);
		double *I = g_malloc(sizeof(double) * n);
		double *P = g_malloc(sizeof(double) * n);
		for (i = 0 ; i < n ; i++)
			z[i] = (z_min + i * z_step) * 1E-7;
		xmi_gixrf_profile(&inputFPtr, nff_dir, energy, profile_angle * 1E-3, n, z, I, P);
		fprintf(stdout, "# energy %g keV, glancing angle %g mrad\n", energy, profile_angle);
		fprintf(stdout, "z_nm,E2,dPdz_per_nm\n");
		for (i = 0 ; i < n ; i++)
			fprintf(stdout, "%g,%.8e,%.8e\n", z[i] * 1E7, I[i], P[i] * 1E-7);
		g_free(z); g_free(I); g_free(P);
	}
	else {
		int n = (int) floor((angle_end - angle_start) / angle_step + 0.5) + 1;
		double *angles = g_malloc(sizeof(double) * n);
		double *R = g_malloc(sizeof(double) * n);
		double *T = g_malloc(sizeof(double) * n);
		double *A = g_malloc(sizeof(double) * n * n_layers);
		for (i = 0 ; i < n ; i++)
			angles[i] = (angle_start + i * angle_step) * 1E-3;
		xmi_gixrf_scan(&inputFPtr, nff_dir, energy, n, angles, R, T, A);
		fprintf(stdout, "# energy %g keV\n", energy);
		fprintf(stdout, "angle_mrad,R,T");
		for (j = 0 ; j < n_layers ; j++)
			fprintf(stdout, ",A_layer%d", j + 1);
		fprintf(stdout, "\n");
		for (i = 0 ; i < n ; i++) {
			fprintf(stdout, "%g,%.8e,%.8e", angles[i] * 1E3, R[i], T[i]);
			for (j = 0 ; j < n_layers ; j++)
				fprintf(stdout, ",%.8e", A[i * n_layers + j]);
			fprintf(stdout, "\n");
		}
		g_free(angles); g_free(R); g_free(T); g_free(A);
	}

	/* no xmi_free_input_F: it assumes HDF5 data was attached */
	xmi_input_free(input);
	return 0;
}
