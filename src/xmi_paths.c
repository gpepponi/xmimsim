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

/*
 * Runtime location of installed files, replacing the Windows registry and
 * macOS app bundle lookups: environment variable, then relative to the
 * installation prefix of the loaded libxmimsim, then the configure-time
 * location.
 *
 * Expects XMI_PREFIX, XMI_BINDIR, XMI_LIBDIR and XMI_DATADIR (absolute,
 * configure time) to be defined by the build system.
 */

#include <config.h>
#include "xmi_paths.h"
#include <string.h>
#include <glib/gstdio.h>

#ifdef G_OS_WIN32
  #include <windows.h>
  #define XMI_EXE_SUFFIX ".exe"
#else
  #include <dlfcn.h>
  #define XMI_EXE_SUFFIX ""
#endif

/* path of the folder that contains the running libxmimsim */
static gchar* library_dir(void) {
#ifdef G_OS_WIN32
	HMODULE module = NULL;
	if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
			GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
			(LPCWSTR) &library_dir, &module))
		return NULL;
	wchar_t wpath[MAX_PATH];
	DWORD n = GetModuleFileNameW(module, wpath, MAX_PATH);
	if (n == 0 || n == MAX_PATH)
		return NULL;
	gchar *path = g_utf16_to_utf8((const gunichar2 *) wpath, -1, NULL, NULL, NULL);
#else
	Dl_info info;
	if (dladdr((void *) &library_dir, &info) == 0 || info.dli_fname == NULL)
		return NULL;
	gchar *path = g_canonicalize_filename(info.dli_fname, NULL);
#endif
	if (path == NULL)
		return NULL;
	gchar *dir = g_path_get_dirname(path);
	g_free(path);
	return dir;
}

/* configure-time path relative to the configure-time prefix */
static const gchar* relative_to_prefix(const gchar *path) {
	size_t n = strlen(XMI_PREFIX);
	if (strncmp(path, XMI_PREFIX, n) == 0 && (path[n] == '/' || path[n] == '\\'))
		return path + n + 1;
	return NULL;
}

/* strip a relative folder (e.g. "lib/x86_64-linux-gnu") from the end of dir */
static gchar* strip_suffix(const gchar *dir, const gchar *rel) {
	gchar **parts = g_strsplit_set(rel, "/\\", -1);
	gchar *cur = g_strdup(dir);
	gint n = g_strv_length(parts), i;
	for (i = n - 1 ; i >= 0 ; i--) {
		if (parts[i][0] == '\0')
			continue;
		gchar *base = g_path_get_basename(cur);
		gboolean ok = g_ascii_strcasecmp(base, parts[i]) == 0;
		g_free(base);
		if (!ok) {
			g_free(cur);
			g_strfreev(parts);
			return NULL;
		}
		gchar *up = g_path_get_dirname(cur);
		g_free(cur);
		cur = up;
	}
	g_strfreev(parts);
	return cur;
}

gchar* xmi_msim_get_prefix(void) {
	gchar *dir = library_dir();
	gchar *prefix = NULL;
	const gchar *rel;

	if (dir == NULL)
		return NULL;
	/* shared library in libdir (Unix) or, for DLLs, in bindir (Windows) */
	if ((rel = relative_to_prefix(XMI_LIBDIR)) != NULL)
		prefix = strip_suffix(dir, rel);
	if (prefix == NULL && (rel = relative_to_prefix(XMI_BINDIR)) != NULL)
		prefix = strip_suffix(dir, rel);
	g_free(dir);
	return prefix;
}

static gchar* relocated(const gchar *configured, const gchar *tail) {
	const gchar *rel = relative_to_prefix(configured);
	gchar *rv = NULL;
	if (rel != NULL) {
		gchar *prefix = xmi_msim_get_prefix();
		if (prefix != NULL) {
			rv = g_build_filename(prefix, rel, tail, NULL);
			g_free(prefix);
		}
	}
	return rv;
}

static gchar* locate(const gchar *env, const gchar *configured, const gchar *tail) {
	const gchar *env_value = g_getenv(env);
	if (env_value != NULL && env_value[0] != '\0')
		return g_strdup(env_value);

	gchar *candidate = relocated(configured, tail);
	if (candidate != NULL && g_file_test(candidate, G_FILE_TEST_EXISTS))
		return candidate;
	g_free(candidate);

	return g_build_filename(configured, tail, NULL);
}

gchar* xmi_msim_get_path(XmiMsimPath kind) {
	gchar *rv = NULL;

	switch (kind) {
	case XMI_MSIM_PATH_HDF5_DATA:
		return locate("XMIMSIM_HDF5_DATA", XMI_DATADIR, "xmimsim" G_DIR_SEPARATOR_S "xmimsimdata.h5");
	case XMI_MSIM_PATH_PKGDATADIR:
		return locate("XMIMSIM_DATA_DIR", XMI_DATADIR, "xmimsim");
	case XMI_MSIM_PATH_PLUGINDIR:
		return locate("XMIMSIM_PLUGIN_DIR", XMI_LIBDIR, "xmimsim");
	case XMI_MSIM_PATH_GUI_SOURCES_DIR:
		return locate("XMIMSIM_GUI_SOURCES_DIR", XMI_LIBDIR, "xmimsim-gui" G_DIR_SEPARATOR_S "sources");
	case XMI_MSIM_PATH_TYPELIBDIR:
		return locate("XMIMSIM_TYPELIB_DIR", XMI_LIBDIR, "girepository-1.0");
	case XMI_MSIM_PATH_XMIMSIM_EXEC:
		rv = locate("XMIMSIM_EXEC", XMI_BINDIR, "xmimsim" XMI_EXE_SUFFIX);
		if (g_file_test(rv, G_FILE_TEST_IS_EXECUTABLE))
			return rv;
		g_free(rv);
		/* e.g. when used from a build directory */
		return g_find_program_in_path("xmimsim");
	}
	return NULL;
}
