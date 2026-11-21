/*
Copyright (C) 2026 Tom Schoonjans and contributors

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

#ifndef XMI_PATHS_H
#define XMI_PATHS_H

#include <glib.h>

G_BEGIN_DECLS

/**
 * XmiMsimPath:
 * @XMI_MSIM_PATH_HDF5_DATA: the physics database (xmimsimdata.h5). Environment override: XMIMSIM_HDF5_DATA
 * @XMI_MSIM_PATH_PKGDATADIR: the shared data folder (share/xmimsim). Environment override: XMIMSIM_DATA_DIR
 * @XMI_MSIM_PATH_PLUGINDIR: the folder with the optional GPU modules (lib/xmimsim). Environment override: XMIMSIM_PLUGIN_DIR
 * @XMI_MSIM_PATH_XMIMSIM_EXEC: the xmimsim executable. Environment override: XMIMSIM_EXEC
 * @XMI_MSIM_PATH_GUI_SOURCES_DIR: the folder with X-ray source plug-ins of the GUI (lib/xmimsim-gui/sources). Environment override: XMIMSIM_GUI_SOURCES_DIR
 * @XMI_MSIM_PATH_TYPELIBDIR: the folder with the GObject-Introspection typelibs (lib/girepository-1.0). Environment override: XMIMSIM_TYPELIB_DIR
 *
 * Installed files that XMI-MSIM needs to find at runtime.
 */
typedef enum {
	XMI_MSIM_PATH_HDF5_DATA,
	XMI_MSIM_PATH_PKGDATADIR,
	XMI_MSIM_PATH_PLUGINDIR,
	XMI_MSIM_PATH_XMIMSIM_EXEC,
	XMI_MSIM_PATH_GUI_SOURCES_DIR,
	XMI_MSIM_PATH_TYPELIBDIR,
} XmiMsimPath;

/**
 * xmi_msim_get_path:
 * @kind: which file or folder
 *
 * Locates an installed XMI-MSIM file or folder. In order:
 * the environment variable of @kind (if set), the location relative to the
 * installation prefix of the running libxmimsim (so that installations can
 * be moved: Linux, macOS and Windows alike), and finally the location that
 * was configured at build time.
 *
 * Returns: (transfer full) (nullable): the path, or %NULL for
 * %XMI_MSIM_PATH_XMIMSIM_EXEC if no executable could be found.
 */
gchar* xmi_msim_get_path(XmiMsimPath kind);

/**
 * xmi_msim_get_prefix:
 *
 * Returns: (transfer full) (nullable): the installation prefix of the
 * running libxmimsim, or %NULL when it is not installed (e.g. when used
 * from a build directory).
 */
gchar* xmi_msim_get_prefix(void);

G_END_DECLS

#endif
