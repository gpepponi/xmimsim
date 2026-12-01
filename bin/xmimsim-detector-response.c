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
 * xmimsim-detector-response: print the Scholze-Procop response function of
 * the detector described in an XMSI file (<detector><response_function>)
 * for a monochromatic photon energy, component by component (CSV).
 * Escape peaks are not included (XMI-MSIM computes them by Monte Carlo).
 */

#include <config.h>
#include "xmi_msim.h"
#include <glib.h>
#include <stdio.h>
#include <stdlib.h>
#include <math.h>

extern void xmi_sp_response(double E0, int nch, double zero, double gain, double noise, double fano, double pair_energy,
	double C0, double a, double z0, int contact_Z, double contact_thickness, int crystal_Z, double crystal_density,
	double crystal_thickness, double *total, double *comp);

int main(int argc, char *argv[]) {
	double energy = 5.9;
	double gain = -1.0, zero = -1.0, emax = -1.0;
	GError *error = NULL;
	int i, j;

	GOptionEntry entries[] = {
		{"energy", 'e', 0, G_OPTION_ARG_DOUBLE, &energy, "Photon energy (keV), default 5.9", "E"},
		{"gain", 0, 0, G_OPTION_ARG_DOUBLE, &gain, "Channel width (keV), default: from the XMSI file", "G"},
		{"zero", 0, 0, G_OPTION_ARG_DOUBLE, &zero, "Energy of channel 0 (keV), default: from the XMSI file", "Z"},
		{"emax", 0, 0, G_OPTION_ARG_DOUBLE, &emax, "Upper energy of the output (keV), default: E + 0.5 keV", "E"},
		{NULL}
	};
	GOptionContext *context = g_option_context_new("XMSI-file");
	g_option_context_add_main_entries(context, entries, NULL);
	g_option_context_set_summary(context, "xmimsim-detector-response: Scholze-Procop detector response function (CSV: energy, total, main, tail, shelf_crystal, shelf_contact, contact_fluorescence; probability per channel per photon absorbed in the crystal)");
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
	xmi_detector *det = input->detector;
	if (det->response_model != 1) {
		fprintf(stderr, "%s has no <response_function model=\"scholze_procop\"> in <detector>\n", argv[1]);
		return 1;
	}
	if (gain <= 0.0) gain = det->gain;
	if (zero < 0.0) zero = det->zero;
	if (emax <= 0.0) emax = energy + 0.5;
	int nch = (int) ceil((emax - zero) / gain) + 1;

	/* crystal: dominant element of the first crystal layer, total thickness */
	xmi_layer *cl = &det->crystal_layers[0];
	int k = 0;
	for (i = 1 ; i < cl->n_elements ; i++)
		if (cl->weight[i] > cl->weight[k]) k = i;
	double thickness = 0.0;
	for (i = 0 ; i < det->n_crystal_layers ; i++)
		thickness += det->crystal_layers[i].thickness;

	double *total = g_malloc(sizeof(double) * nch);
	double *comp = g_malloc(sizeof(double) * nch * 5);
	xmi_sp_response(energy, nch, zero, gain, det->noise, det->fano, det->sp_pair_energy, det->sp_C0, det->sp_a, det->sp_z0,
		det->sp_contact_Z, det->sp_contact_thickness, cl->Z[k], cl->density, thickness, total, comp);

	double sums[6] = {0};
	for (i = 0 ; i < nch ; i++) {
		sums[0] += total[i];
		for (j = 0 ; j < 5 ; j++) sums[j+1] += comp[j * nch + i];
	}
	fprintf(stdout, "# E0 %g keV; integrals: total %.6g main %.6g tail %.6g shelf_crystal %.6g shelf_contact %.6g contact_fluorescence %.6g\n",
		energy, sums[0], sums[1], sums[2], sums[3], sums[4], sums[5]);
	fprintf(stdout, "energy_keV,total,main,tail,shelf_crystal,shelf_contact,contact_fluorescence\n");
	for (i = 0 ; i < nch ; i++) {
		fprintf(stdout, "%.6g,%.6e", zero + gain * i, total[i]);
		for (j = 0 ; j < 5 ; j++) fprintf(stdout, ",%.6e", comp[j * nch + i]);
		fprintf(stdout, "\n");
	}
	return 0;
}
