/*
Copyright (C) 2010-2019 Tom Schoonjans and Laszlo Vincze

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

#include <config.h>
#include "xmimsim-gui-updater.h"
#include "xmimsim-gui-prefs.h"
#include "xmimsim-gui-utils.h"
#include "xmi_aux.h"
#include <libsoup/soup.h>
#include <json-glib/json-glib.h>
#include <glib.h>
#include <string.h>
#include <stdlib.h>

/*
 * Checks for new releases by parsing the tags of the XMI-MSIM GitHub
 * repository. When a newer version exists, its release notes (the tag
 * message) are shown together with a link to its release page: installing
 * it is left to the package manager the user installed XMI-MSIM with.
 */

#define XMIMSIM_GITHUB_TAGS_LOCATION "https://api.github.com/repos/tschoonj/xmimsim/git/refs/tags"
#define XMIMSIM_GITHUB_RELEASE_PAGE "https://github.com/tschoonj/xmimsim/releases/tag/XMI-MSIM-%s"
#define XMIMSIM_TAG_PREFIX "refs/tags/XMI-MSIM-"

static void update_check_toggled_cb(GtkToggleButton *checkbutton, GtkWidget *update_dialog) {
	GValue prefs = G_VALUE_INIT;

	g_value_init(&prefs, G_TYPE_BOOLEAN);
	g_value_set_boolean(&prefs, gtk_toggle_button_get_active(checkbutton));

	if (xmimsim_gui_set_prefs(XMIMSIM_GUI_PREFS_CHECK_FOR_UPDATES, &prefs) == 0) {
		GtkWidget *dialog = gtk_message_dialog_new(GTK_WINDOW(update_dialog),
			GTK_DIALOG_MODAL, GTK_MESSAGE_ERROR , GTK_BUTTONS_CLOSE, "A serious error occurred while checking\nthe preferences file.\nThe program will abort.");
		gtk_dialog_run(GTK_DIALOG(dialog));
		gtk_widget_destroy(dialog);
		exit(1);
	}
	g_value_unset(&prefs);
}

/* GET url and parse the reply as JSON. Blocking: runs in a GTask thread. */
static JsonNode* fetch_json(SoupSession *session, const gchar *url, GCancellable *cancellable, GError **error) {
	SoupMessage *msg = soup_message_new("GET", url);
	if (msg == NULL) {
		g_set_error(error, G_IO_ERROR, G_IO_ERROR_INVALID_ARGUMENT, "invalid URL %s", url);
		return NULL;
	}

	GInputStream *stream = soup_session_send(session, msg, cancellable, error);
	if (stream == NULL) {
		g_object_unref(msg);
		return NULL;
	}

	if (!SOUP_STATUS_IS_SUCCESSFUL(soup_message_get_status(msg))) {
		g_set_error(error, G_IO_ERROR, G_IO_ERROR_FAILED, "%s: HTTP %u %s", url,
			soup_message_get_status(msg), soup_message_get_reason_phrase(msg));
		g_object_unref(stream);
		g_object_unref(msg);
		return NULL;
	}

	JsonParser *parser = json_parser_new();
	JsonNode *root = NULL;
	if (json_parser_load_from_stream(parser, stream, cancellable, error))
		root = json_node_copy(json_parser_get_root(parser));

	g_input_stream_close(stream, NULL, NULL);
	g_object_unref(stream);
	g_object_unref(parser);
	g_object_unref(msg);

	return root;
}

struct json_loop_data {
	gchar *max_version;
	gchar *url;
};

static void check_version_of_tag(JsonArray *array, guint index, JsonNode *node, struct json_loop_data *jld) {
	if (!JSON_NODE_HOLDS_OBJECT(node))
		return;
	JsonObject *object = json_node_get_object(node);
	if (!json_object_has_member(object, "ref"))
		return;

	const gchar *ref_string = json_object_get_string_member(object, "ref");

	// discard tags that are not XMI-MSIM releases
	if (ref_string == NULL || !g_str_has_prefix(ref_string, XMIMSIM_TAG_PREFIX))
		return;

	const gchar *tag_version_str = ref_string + strlen(XMIMSIM_TAG_PREFIX);
	gdouble tag_version = g_ascii_strtod(tag_version_str, NULL);
	if (tag_version > g_ascii_strtod(jld->max_version, NULL)) {
		g_free(jld->max_version);
		jld->max_version = g_strdup(tag_version_str);
		g_free(jld->url);
		JsonObject *urlObject = json_object_get_object_member(object, "object");
		jld->url = g_strdup(json_object_get_string_member(urlObject, "url"));
	}
}

struct update_data {
	gchar *max_version;
	gchar *message;
};

static void check_for_updates_thread(GTask *task, gpointer source_object, gpointer task_data, GCancellable *cancellable) {
	GError *error = NULL;
	gchar *user_agent = g_strdup_printf("XMI-MSIM " PACKAGE_VERSION " updater using libsoup %d.%d.%d", SOUP_MAJOR_VERSION, SOUP_MINOR_VERSION, SOUP_MICRO_VERSION);
	SoupSession *session = soup_session_new_with_options(
		"user-agent", user_agent,
		"timeout", 5u,
		NULL);
	g_free(user_agent);

	JsonNode *root = fetch_json(session, XMIMSIM_GITHUB_TAGS_LOCATION, cancellable, &error);
	if (root == NULL) {
		g_object_unref(session);
		g_task_return_error(task, error);
		return;
	}

	if (!JSON_NODE_HOLDS_ARRAY(root)) {
		json_node_unref(root);
		g_object_unref(session);
		g_task_return_new_error(task, XMI_MSIM_GUI_UPDATER_ERROR, XMI_MSIM_GUI_UPDATER_JSON_TYPE_MISMATCH,
			"json stream root node is not an array");
		return;
	}

	struct json_loop_data jld = {g_strdup(PACKAGE_VERSION), NULL};
	json_array_foreach_element(json_node_get_array(root), (JsonArrayForeach) check_version_of_tag, &jld);
	json_node_unref(root);

	struct update_data *ud = NULL;

	if (jld.url != NULL && g_ascii_strtod(jld.max_version, NULL) > g_ascii_strtod(PACKAGE_VERSION, NULL)) {
		// the release notes are the message of the annotated tag
		root = fetch_json(session, jld.url, cancellable, &error);
		if (root == NULL) {
			g_free(jld.max_version);
			g_free(jld.url);
			g_object_unref(session);
			g_task_return_error(task, error);
			return;
		}
		JsonObject *object = JSON_NODE_HOLDS_OBJECT(root) ? json_node_get_object(root) : NULL;
		if (object == NULL || !json_object_has_member(object, "message")) {
			json_node_unref(root);
			g_free(jld.max_version);
			g_free(jld.url);
			g_object_unref(session);
			g_task_return_new_error(task, XMI_MSIM_GUI_UPDATER_ERROR, XMI_MSIM_GUI_UPDATER_JSON_MISSING_MEMBER,
				"tag root object has no member called message");
			return;
		}
		ud = g_malloc(sizeof(struct update_data));
		ud->message = g_strdup(json_object_get_string_member(object, "message"));
		ud->max_version = g_strdup(g_strstrip(jld.max_version));
		json_node_unref(root);
	}

	g_free(jld.max_version);
	g_free(jld.url);
	g_object_unref(session);

	g_debug("done checking for updates\n");

	g_task_return_pointer(task, ud, g_free);
}

void xmi_msim_gui_updater_check_for_updates_async(XmiMsimGuiApplication *app, GAsyncReadyCallback callback, gpointer user_data) {
	g_debug("checking for updates...\n");

	GTask *task = g_task_new(app, NULL, callback, user_data);
	g_task_run_in_thread(task, check_for_updates_thread);
	g_object_unref(task);
}

XmiMsimGuiUpdaterCheck xmi_msim_gui_updater_check_for_updates_finish(XmiMsimGuiApplication *app, GAsyncResult *result, gchar **max_version, gchar **message, GError **error) {
	struct update_data *ud = g_task_propagate_pointer(G_TASK(result), error);
	if (g_task_had_error(G_TASK(result)))
		return XMI_MSIM_UPDATES_ERROR;
	if (ud) {
		*max_version = ud->max_version;
		*message = ud->message;
		g_free(ud);
		return XMI_MSIM_UPDATES_AVAILABLE;
	}
	return XMI_MSIM_UPDATES_NONE;
}

static void release_page_button_clicked_cb(GtkButton *button, GtkWidget *update_dialog) {
	const gchar *url = g_object_get_data(G_OBJECT(button), "url");
	GError *error = NULL;

	if (!gtk_show_uri_on_window(GTK_WINDOW(update_dialog), url, GDK_CURRENT_TIME, &error)) {
		GtkWidget *dialog = gtk_message_dialog_new(GTK_WINDOW(update_dialog),
			GTK_DIALOG_MODAL, GTK_MESSAGE_ERROR, GTK_BUTTONS_CLOSE,
			"Could not open %s: %s", url, error->message);
		gtk_dialog_run(GTK_DIALOG(dialog));
		gtk_widget_destroy(dialog);
		g_error_free(error);
	}
}

int xmi_msim_gui_updater_download_updates_dialog(XmiMsimGuiApplication *app, gchar *max_version, gchar *message) {
	// only to be called when check_for_updates found a newer version
	GtkWindow *active_window = gtk_application_get_active_window(GTK_APPLICATION(app));
	GtkWidget *update_dialog = gtk_dialog_new_with_buttons("XMI-MSIM updates", active_window,
		(active_window != NULL ? GTK_DIALOG_MODAL : 0) | GTK_DIALOG_DESTROY_WITH_PARENT, "_Close", GTK_RESPONSE_CLOSE, NULL);
	gtk_window_set_application(GTK_WINDOW(update_dialog), GTK_APPLICATION(app));
	gtk_window_set_default_size(GTK_WINDOW(update_dialog), 600, 600);

	GtkWidget *update_content = gtk_dialog_get_content_area(GTK_DIALOG(update_dialog));
	GtkWidget *label_and_button_hbox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 5);
	gchar *label_text = g_strdup_printf("<span weight=\"bold\">XMI-MSIM %s is now available.\nYou are currently running version %s.\nPlease update in order to take advantage of bugfixes and new features.</span>", max_version, PACKAGE_VERSION);
	GtkWidget *label = gtk_label_new(label_text);
	g_free(label_text);
	gtk_label_set_justify(GTK_LABEL(label), GTK_JUSTIFY_CENTER);
	gtk_label_set_use_markup(GTK_LABEL(label), TRUE);
	GtkWidget *button = gtk_button_new_with_label("Open release page");
	g_object_set_data_full(G_OBJECT(button), "url", g_strdup_printf(XMIMSIM_GITHUB_RELEASE_PAGE, max_version), g_free);
	g_signal_connect(button, "clicked", G_CALLBACK(release_page_button_clicked_cb), update_dialog);
	gtk_box_pack_start(GTK_BOX(label_and_button_hbox), label, TRUE, TRUE, 1);
	gtk_box_pack_end(GTK_BOX(label_and_button_hbox), button, FALSE, TRUE, 1);
	gtk_box_pack_start(GTK_BOX(update_content), label_and_button_hbox, FALSE, FALSE, 5);
	gtk_box_pack_start(GTK_BOX(update_content), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL), FALSE, FALSE, 5);

	// release notes
	GtkWidget *messageBox = gtk_text_view_new();
	gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(messageBox), GTK_WRAP_WORD);
	gtk_text_view_set_left_margin(GTK_TEXT_VIEW(messageBox), 3);
	GtkTextBuffer *textBuffer = gtk_text_view_get_buffer(GTK_TEXT_VIEW(messageBox));
	gtk_text_view_set_editable(GTK_TEXT_VIEW(messageBox), FALSE);
	gtk_text_view_set_cursor_visible(GTK_TEXT_VIEW(messageBox), FALSE);
	GtkWidget *scrolled_window = gtk_scrolled_window_new(NULL, NULL);
	gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(scrolled_window), GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC);
	gtk_container_add(GTK_CONTAINER(scrolled_window), messageBox);
	gtk_box_pack_start(GTK_BOX(update_content), scrolled_window, TRUE, TRUE, 5);
	gtk_box_pack_start(GTK_BOX(update_content), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL), FALSE, FALSE, 5);
	GtkTextTag *tag = gtk_text_buffer_create_tag(textBuffer, NULL, "font", "20", NULL);
	GtkTextTag *tag2 = gtk_text_buffer_create_tag(textBuffer, NULL, "font", "16", NULL);

	gchar **splitted = g_strsplit_set(message, "\n", -1);
	xmi_msim_gui_utils_text_buffer_insert_at_cursor_with_tags(NULL, NULL, textBuffer, splitted[0], -1, tag, NULL);
	int i;
	for (i = 1 ; splitted[i] != NULL ; i++) {
		if (g_ascii_strncasecmp(splitted[i], "Changes", strlen("Changes")) == 0 ||
		   g_ascii_strncasecmp(splitted[i], "Bugfixes", strlen("Bugfixes")) == 0 ||
		   g_ascii_strncasecmp(splitted[i], "New", strlen("New")) == 0 ||
		   g_ascii_strncasecmp(splitted[i], "Important", strlen("Important")) == 0 ||
		   g_ascii_strncasecmp(splitted[i], "Note", strlen("Note")) == 0) {
			xmi_msim_gui_utils_text_buffer_insert_at_cursor_with_tags(NULL, NULL, textBuffer, splitted[i], -1, tag2, NULL);
		}
		else {
			xmi_msim_gui_utils_text_buffer_insert_at_cursor_with_tags(NULL, NULL, textBuffer, splitted[i], -1, NULL);
		}
	}
	g_strfreev(splitted);

	// check for updates on startup preference
	GtkWidget *checkbutton = gtk_check_button_new_with_label("Check for updates on startup?");
	gtk_box_pack_start(GTK_BOX(update_content), checkbutton, FALSE, FALSE, 5);
	GValue prefs = G_VALUE_INIT;
	if (xmimsim_gui_get_prefs(XMIMSIM_GUI_PREFS_CHECK_FOR_UPDATES, &prefs) == 0) {
		GtkWidget *dialog = gtk_message_dialog_new(active_window,
			active_window != NULL ? GTK_DIALOG_MODAL : 0, GTK_MESSAGE_ERROR , GTK_BUTTONS_CLOSE, "A serious error occurred while checking\nthe preferences file.\nThe program will abort.");
		gtk_window_set_application(GTK_WINDOW(dialog), GTK_APPLICATION(app));
		gtk_dialog_run(GTK_DIALOG(dialog));
		gtk_widget_destroy(dialog);
		GAction *action = g_action_map_lookup_action(G_ACTION_MAP(g_application_get_default()), "quit");
		g_action_activate(action, NULL);
		return 0;
	}
	gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(checkbutton), g_value_get_boolean(&prefs));
	g_value_unset(&prefs);
	g_signal_connect(G_OBJECT(checkbutton), "toggled", G_CALLBACK(update_check_toggled_cb), update_dialog);

	gtk_container_set_border_width(GTK_CONTAINER(update_dialog), 10);
	gtk_widget_show_all(update_content);

	gtk_dialog_run(GTK_DIALOG(update_dialog));
	gtk_widget_destroy(update_dialog);

	// nothing is installed from here, so there is never a reason to quit
	return 0;
}

GQuark xmi_msim_gui_updater_error_quark(void) {
	return g_quark_from_static_string("xmi-msim-gui-updater-error-quark");
}
