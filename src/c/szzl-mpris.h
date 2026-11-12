/* SPDX-License-Identifier: AGPL-3.0-or-later */
/*
 * szzl-mpris.h - MPRIS 2 (org.mpris.MediaPlayer2.szzl) on the session bus,
 * so media keys, playerctl, desktop shells and status bars control szzl.
 *
 * GDBus objects take a C vtable, which Tallow cannot build, so the D-Bus
 * side is here and calls two Tallow closures (docs/development/tallow-gaps.org):
 *
 *   status() -> {str: str}     the current state, read for properties
 *   call(method, arg) -> str   a method or a property write, e.g.
 *                              ("Next", ""), ("Seek", "-5000000"),
 *                              ("Set:Volume", "0.5"), ("OpenUri", "http://...")
 *
 * Status keys: PlaybackStatus, LoopStatus, Shuffle, Volume, Position (us),
 * trackid, title, artist, album, length (us), url, art, CanGoNext,
 * CanGoPrevious, CanPlay, CanPause, CanSeek (true/false).
 */
#ifndef SZZL_MPRIS_H
#define SZZL_MPRIS_H

#include <gio/gio.h>
#include <tallow-rt.h>

static const gchar szzl_mpris_xml[] =
	"<node>"
	" <interface name='org.mpris.MediaPlayer2'>"
	"  <method name='Raise'/><method name='Quit'/>"
	"  <property name='CanQuit' type='b' access='read'/>"
	"  <property name='CanRaise' type='b' access='read'/>"
	"  <property name='HasTrackList' type='b' access='read'/>"
	"  <property name='Identity' type='s' access='read'/>"
	"  <property name='DesktopEntry' type='s' access='read'/>"
	"  <property name='SupportedUriSchemes' type='as' access='read'/>"
	"  <property name='SupportedMimeTypes' type='as' access='read'/>"
	" </interface>"
	" <interface name='org.mpris.MediaPlayer2.Player'>"
	"  <method name='Next'/><method name='Previous'/><method name='Pause'/>"
	"  <method name='PlayPause'/><method name='Stop'/><method name='Play'/>"
	"  <method name='Seek'><arg direction='in' name='Offset' type='x'/></method>"
	"  <method name='SetPosition'><arg direction='in' name='TrackId' type='o'/><arg direction='in' name='Position' type='x'/></method>"
	"  <method name='OpenUri'><arg direction='in' name='Uri' type='s'/></method>"
	"  <signal name='Seeked'><arg name='Position' type='x'/></signal>"
	"  <property name='PlaybackStatus' type='s' access='read'/>"
	"  <property name='LoopStatus' type='s' access='readwrite'/>"
	"  <property name='Rate' type='d' access='readwrite'/>"
	"  <property name='Shuffle' type='b' access='readwrite'/>"
	"  <property name='Metadata' type='a{sv}' access='read'/>"
	"  <property name='Volume' type='d' access='readwrite'/>"
	"  <property name='Position' type='x' access='read'/>"
	"  <property name='MinimumRate' type='d' access='read'/>"
	"  <property name='MaximumRate' type='d' access='read'/>"
	"  <property name='CanGoNext' type='b' access='read'/>"
	"  <property name='CanGoPrevious' type='b' access='read'/>"
	"  <property name='CanPlay' type='b' access='read'/>"
	"  <property name='CanPause' type='b' access='read'/>"
	"  <property name='CanSeek' type='b' access='read'/>"
	"  <property name='CanControl' type='b' access='read'/>"
	" </interface>"
	"</node>";

static GDBusConnection *szzl_mpris_conn = NULL;
static TlwClosure *szzl_mpris_status_cb = NULL;
static TlwClosure *szzl_mpris_call_cb = NULL;
static guint szzl_mpris_owner = 0;
static GDBusNodeInfo *szzl_mpris_node = NULL;

/* the status map from Tallow (caller unrefs) */
static GHashTable *
szzl_mpris_status(
	void
){
	return ((GHashTable *(*)(gpointer))szzl_mpris_status_cb->fn)(szzl_mpris_status_cb->env);
}

static const gchar *
szzl_mpris_s(
	GHashTable  *st,
	const gchar *key
){
	const gchar *v = g_hash_table_lookup(st, key);

	return v != NULL ? v : "";
}

static gboolean
szzl_mpris_b(
	GHashTable  *st,
	const gchar *key
){
	return g_strcmp0(szzl_mpris_s(st, key), "true") == 0;
}

/* xesam metadata from the status map */
static GVariant *
szzl_mpris_metadata(
	GHashTable *st
){
	GVariantBuilder b;
	const gchar *artist = szzl_mpris_s(st, "artist");
	gint64 len = g_ascii_strtoll(szzl_mpris_s(st, "length"), NULL, 10);

	g_variant_builder_init(&b, G_VARIANT_TYPE("a{sv}"));
	g_variant_builder_add(&b, "{sv}", "mpris:trackid",
	                      g_variant_new_object_path(szzl_mpris_s(st, "trackid")[0] != '\0' ? szzl_mpris_s(st, "trackid") : "/org/mpris/MediaPlayer2/TrackList/NoTrack"));
	if (len > 0)
		g_variant_builder_add(&b, "{sv}", "mpris:length", g_variant_new_int64(len));
	if (szzl_mpris_s(st, "title")[0] != '\0')
		g_variant_builder_add(&b, "{sv}", "xesam:title", g_variant_new_string(szzl_mpris_s(st, "title")));
	if (artist[0] != '\0') {
		const gchar *one[2];

		one[0] = artist;
		one[1] = NULL;
		g_variant_builder_add(&b, "{sv}", "xesam:artist", g_variant_new_strv(one, 1));
	}
	if (szzl_mpris_s(st, "album")[0] != '\0')
		g_variant_builder_add(&b, "{sv}", "xesam:album", g_variant_new_string(szzl_mpris_s(st, "album")));
	if (szzl_mpris_s(st, "url")[0] != '\0')
		g_variant_builder_add(&b, "{sv}", "xesam:url", g_variant_new_string(szzl_mpris_s(st, "url")));
	return g_variant_builder_end(&b);
}

/* one property's value */
static GVariant *
szzl_mpris_prop(
	GHashTable  *st,
	const gchar *iface,
	const gchar *name
){
	static const gchar *schemes[] = { "file", "http", "https", NULL };
	static const gchar *mimes[] = { "audio/mpeg", "audio/flac", "audio/ogg", "audio/x-wav", "audio/mp4", "audio/aac", "audio/opus", NULL };

	if (g_strcmp0(iface, "org.mpris.MediaPlayer2") == 0) {
		if (g_strcmp0(name, "CanQuit") == 0) return g_variant_new_boolean(TRUE);
		if (g_strcmp0(name, "CanRaise") == 0) return g_variant_new_boolean(FALSE);
		if (g_strcmp0(name, "HasTrackList") == 0) return g_variant_new_boolean(FALSE);
		if (g_strcmp0(name, "Identity") == 0) return g_variant_new_string("szzl");
		if (g_strcmp0(name, "DesktopEntry") == 0) return g_variant_new_string("szzl");
		if (g_strcmp0(name, "SupportedUriSchemes") == 0) return g_variant_new_strv(schemes, -1);
		if (g_strcmp0(name, "SupportedMimeTypes") == 0) return g_variant_new_strv(mimes, -1);
		return NULL;
	}
	if (g_strcmp0(name, "PlaybackStatus") == 0) return g_variant_new_string(szzl_mpris_s(st, "PlaybackStatus"));
	if (g_strcmp0(name, "LoopStatus") == 0) return g_variant_new_string(szzl_mpris_s(st, "LoopStatus"));
	if (g_strcmp0(name, "Rate") == 0 || g_strcmp0(name, "MinimumRate") == 0 || g_strcmp0(name, "MaximumRate") == 0)
		return g_variant_new_double(1.0);
	if (g_strcmp0(name, "Shuffle") == 0) return g_variant_new_boolean(szzl_mpris_b(st, "Shuffle"));
	if (g_strcmp0(name, "Metadata") == 0) return szzl_mpris_metadata(st);
	if (g_strcmp0(name, "Volume") == 0) return g_variant_new_double(g_ascii_strtod(szzl_mpris_s(st, "Volume"), NULL));
	if (g_strcmp0(name, "Position") == 0) return g_variant_new_int64(g_ascii_strtoll(szzl_mpris_s(st, "Position"), NULL, 10));
	if (g_strcmp0(name, "CanControl") == 0) return g_variant_new_boolean(TRUE);
	if (g_str_has_prefix(name, "Can")) return g_variant_new_boolean(szzl_mpris_b(st, name));
	return NULL;
}

/* hand a call to Tallow */
static void
szzl_mpris_call(
	const gchar *method,
	const gchar *arg
){
	gchar *r = ((gchar *(*)(gpointer, const gchar *, const gchar *))szzl_mpris_call_cb->fn)(szzl_mpris_call_cb->env, method, arg);

	g_free(r);
}

static void
szzl_mpris_method(
	GDBusConnection       *conn,
	const gchar           *sender,
	const gchar           *path,
	const gchar           *iface,
	const gchar           *method,
	GVariant              *params,
	GDBusMethodInvocation *inv,
	gpointer               data
){
	gchar *arg = NULL;

	(void)conn; (void)sender; (void)path; (void)iface; (void)data;
	if (g_strcmp0(method, "Seek") == 0) {
		gint64 off = 0;

		g_variant_get(params, "(x)", &off);
		arg = g_strdup_printf("%" G_GINT64_FORMAT, off);
	} else if (g_strcmp0(method, "SetPosition") == 0) {
		const gchar *tid = NULL;
		gint64 pos = 0;

		g_variant_get(params, "(&ox)", &tid, &pos);
		arg = g_strdup_printf("%" G_GINT64_FORMAT, pos);
	} else if (g_strcmp0(method, "OpenUri") == 0) {
		const gchar *uri = NULL;

		g_variant_get(params, "(&s)", &uri);
		arg = g_strdup(uri);
	}
	szzl_mpris_call(method, arg != NULL ? arg : "");
	g_free(arg);
	g_dbus_method_invocation_return_value(inv, NULL);
}

static GVariant *
szzl_mpris_get(
	GDBusConnection *conn,
	const gchar     *sender,
	const gchar     *path,
	const gchar     *iface,
	const gchar     *prop,
	GError         **error,
	gpointer         data
){
	GHashTable *st = szzl_mpris_status();
	GVariant *v = szzl_mpris_prop(st, iface, prop);

	(void)conn; (void)sender; (void)path; (void)data;
	g_hash_table_unref(st);
	if (v == NULL)
		g_set_error(error, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_PROPERTY, "no property %s", prop);
	return v;
}

static gboolean
szzl_mpris_set(
	GDBusConnection *conn,
	const gchar     *sender,
	const gchar     *path,
	const gchar     *iface,
	const gchar     *prop,
	GVariant        *value,
	GError         **error,
	gpointer         data
){
	gchar *arg = NULL;
	gchar *what = g_strconcat("Set:", prop, NULL);

	(void)conn; (void)sender; (void)path; (void)iface; (void)error; (void)data;
	if (g_variant_is_of_type(value, G_VARIANT_TYPE_DOUBLE))
		arg = g_strdup_printf("%f", g_variant_get_double(value));
	else if (g_variant_is_of_type(value, G_VARIANT_TYPE_BOOLEAN))
		arg = g_strdup(g_variant_get_boolean(value) ? "true" : "false");
	else if (g_variant_is_of_type(value, G_VARIANT_TYPE_STRING))
		arg = g_variant_dup_string(value, NULL);
	szzl_mpris_call(what, arg != NULL ? arg : "");
	g_free(arg);
	g_free(what);
	return TRUE;
}

static const GDBusInterfaceVTable szzl_mpris_vtable = {
	szzl_mpris_method, szzl_mpris_get, szzl_mpris_set, { NULL }
};

static void
szzl_mpris_bus_acquired(
	GDBusConnection *conn,
	const gchar     *name,
	gpointer         data
){
	guint i;

	(void)name; (void)data;
	szzl_mpris_conn = g_object_ref(conn);
	for (i = 0; szzl_mpris_node->interfaces[i] != NULL; i++)
		g_dbus_connection_register_object(conn, "/org/mpris/MediaPlayer2", szzl_mpris_node->interfaces[i],
		                                  &szzl_mpris_vtable, NULL, NULL, NULL);
}

/*
 * szzl_mpris_start:
 *
 * Own org.mpris.MediaPlayer2.szzl (a second szzl does not queue for it).
 */
static void
szzl_mpris_start(
	TlwClosure *status,
	TlwClosure *call
){
	if (szzl_mpris_owner != 0)
		return;
	szzl_mpris_node = g_dbus_node_info_new_for_xml(szzl_mpris_xml, NULL);
	if (szzl_mpris_node == NULL)
		return;
	szzl_mpris_status_cb = tlw_closure_ref(status);
	szzl_mpris_call_cb = tlw_closure_ref(call);
	szzl_mpris_owner = g_bus_own_name(G_BUS_TYPE_SESSION, "org.mpris.MediaPlayer2.szzl",
	                                  G_BUS_NAME_OWNER_FLAGS_DO_NOT_QUEUE, szzl_mpris_bus_acquired, NULL, NULL, NULL, NULL);
}

/* PropertiesChanged for the Player interface (after any event) */
static void
szzl_mpris_emit_changed(
	void
){
	GHashTable *st;
	GVariantBuilder b;
	static const gchar *props[] = { "PlaybackStatus", "LoopStatus", "Shuffle", "Metadata", "Volume",
	                                "CanGoNext", "CanGoPrevious", "CanPlay", "CanPause", "CanSeek", NULL };
	guint i;

	if (szzl_mpris_conn == NULL)
		return;
	st = szzl_mpris_status();
	g_variant_builder_init(&b, G_VARIANT_TYPE("a{sv}"));
	for (i = 0; props[i] != NULL; i++) {
		GVariant *v = szzl_mpris_prop(st, "org.mpris.MediaPlayer2.Player", props[i]);

		if (v != NULL)
			g_variant_builder_add(&b, "{sv}", props[i], v);
	}
	g_hash_table_unref(st);
	g_dbus_connection_emit_signal(szzl_mpris_conn, NULL, "/org/mpris/MediaPlayer2", "org.freedesktop.DBus.Properties",
	                              "PropertiesChanged",
	                              g_variant_new("(sa{sv}as)", "org.mpris.MediaPlayer2.Player", &b, NULL), NULL);
}

/* the Seeked signal (position in microseconds) */
static void
szzl_mpris_emit_seeked(
	gint64 us
){
	if (szzl_mpris_conn == NULL)
		return;
	g_dbus_connection_emit_signal(szzl_mpris_conn, NULL, "/org/mpris/MediaPlayer2", "org.mpris.MediaPlayer2.Player",
	                              "Seeked", g_variant_new("(x)", us), NULL);
}

#endif /* SZZL_MPRIS_H */
