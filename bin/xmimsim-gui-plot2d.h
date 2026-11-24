/*
Copyright (C) 2026 Tom Schoonjans and Laszlo Vincze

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

#ifndef XMI_MSIM_GUI_PLOT2D_H
#define XMI_MSIM_GUI_PLOT2D_H

#include <gtkmm-plplot.h>
#include <algorithm>
#include <cmath>

/*
 * Plot2D that refuses zooms, pans and region selections PLplot cannot draw.
 *
 * PLplot terminates the whole program (plexit) when it cannot lay out the
 * axis ticks, for example after zooming out of a logarithmic axis until it
 * spans more than ~10^5 decades (easy with a trackpad pinch). After each
 * interactive change the new range is checked, in PLplot coordinates
 * (log10 values for a logarithmic axis), and the previous range is put back
 * if it is not drawable.
 */
class XmiMsimGuiPlot2D : public Gtk::PLplot::Plot2D {
	public:
	XmiMsimGuiPlot2D(
		const Glib::ustring &axis_title_x,
		const Glib::ustring &axis_title_y) :
		Gtk::PLplot::Plot2D(axis_title_x, axis_title_y) {}

	protected:
	void on_zoom_region(double x, double y, GdkScrollDirection direction) override {
		Saved saved(this);
		try {
			Gtk::PLplot::Plot2D::on_zoom_region(x, y, direction);
		}
		catch (Gtk::PLplot::Exception &e) {
			saved.restore();
			return;
		}
		if (!drawable())
			saved.restore();
	}

	void on_select_region(double xmin, double xmax, double ymin, double ymax) override {
		Saved saved(this);
		try {
			Gtk::PLplot::Plot2D::on_select_region(xmin, xmax, ymin, ymax);
		}
		catch (Gtk::PLplot::Exception &e) {
			saved.restore();
			return;
		}
		if (!drawable())
			saved.restore();
	}

	std::vector<double> on_pan(double old_x, double old_y, double new_x, double new_y) override {
		Saved saved(this);
		std::vector<double> rv = Gtk::PLplot::Plot2D::on_pan(old_x, old_y, new_x, new_y);
		if (!drawable())
			saved.restore();
		return rv;
	}

	private:
	// a log axis spans at most this many decades, and stays within 10^±300
	static constexpr double max_decades = 300.0;
	static constexpr double max_log_value = 300.0;
	// a linear axis spans at least this fraction of its magnitude
	static constexpr double min_relative_span = 1e-12;
	static constexpr double max_linear_value = 1e300;

	static bool range_ok(const double range[2], bool logarithmic) {
		if (!std::isfinite(range[0]) || !std::isfinite(range[1]) || range[1] <= range[0])
			return false;
		const double span = range[1] - range[0];
		const double magnitude = std::max(std::fabs(range[0]), std::fabs(range[1]));
		if (logarithmic)
			return span <= max_decades && magnitude <= max_log_value;
		return magnitude <= max_linear_value && span >= min_relative_span * magnitude;
	}

	bool drawable() {
		return range_ok(plotted_range_x, get_axis_logarithmic_x()) &&
		       range_ok(plotted_range_y, get_axis_logarithmic_y());
	}

	class Saved {
		XmiMsimGuiPlot2D *plot;
		double x[2], y[2];
		public:
		explicit Saved(XmiMsimGuiPlot2D *_plot) : plot(_plot) {
			std::copy(plot->plotted_range_x, plot->plotted_range_x + 2, x);
			std::copy(plot->plotted_range_y, plot->plotted_range_y + 2, y);
		}
		void restore() {
			std::copy(x, x + 2, plot->plotted_range_x);
			std::copy(y, y + 2, plot->plotted_range_y);
			plot->signal_changed().emit();
		}
	};
};

#endif
