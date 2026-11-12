/* SPDX-License-Identifier: AGPL-3.0-or-later */
/*
 * szzl-ipc.h - the control socket's plumbing.
 *
 * A GSocketService on a Unix socket; each client sends JSON lines and
 * gets one JSON line back per request (szzl.ipc.server decides what).
 * Clients are numbered; the Tallow side keeps the numbers of clients
 * that subscribed to events and sends them lines with szzl_ipc_send.
 *
 * Reading lines asynchronously needs a C callback per client and state
 * per connection, which Tallow cannot express yet without fibers whose
 * failures it could not catch, so this is C with Tallow closures as the
 * hooks (docs/development/tallow-gaps.org).
 */
#ifndef SZZL_IPC_H
#define SZZL_IPC_H

#include <gio/gio.h>
#include <gio/gunixsocketaddress.h>
#include <glib/gstdio.h>
#include <tallow-rt.h>

typedef struct {
	gint64 id;
	GSocketConnection *conn;
	GDataInputStream *in;
	GOutputStream *out;
} SzzlIpcClient;

/* the service, its clients by id, and the Tallow hooks */
static GSocketService *szzl_ipc_service = NULL;
static GHashTable *szzl_ipc_clients = NULL;
static gint64 szzl_ipc_next_id = 1;
static TlwClosure *szzl_ipc_on_line = NULL;
static TlwClosure *szzl_ipc_on_close = NULL;
static gchar *szzl_ipc_path = NULL;

static void szzl_ipc_read_next(SzzlIpcClient *c);

/* forget a client (the Tallow side drops its subscription) */
static void
szzl_ipc_drop(
	SzzlIpcClient *c
){
	gint64 id = c->id;

	if (szzl_ipc_clients != NULL)
		g_hash_table_remove(szzl_ipc_clients, &id);
	if (szzl_ipc_on_close != NULL)
		((void (*)(gpointer, gint64))szzl_ipc_on_close->fn)(szzl_ipc_on_close->env, id);
}

static void
szzl_ipc_client_free(
	gpointer data
){
	SzzlIpcClient *c = data;

	g_io_stream_close(G_IO_STREAM(c->conn), NULL, NULL);
	g_object_unref(c->in);
	g_object_unref(c->conn);
	g_free(c);
}

/* write one line to a client; FALSE (and the client is dropped) on failure */
static gboolean
szzl_ipc_write(
	SzzlIpcClient *c,
	const gchar   *line
){
	gchar *text = g_strconcat(line, "\n", NULL);
	gboolean ok = g_output_stream_write_all(c->out, text, strlen(text), NULL, NULL, NULL);

	g_free(text);
	return ok;
}

/* a line arrived: ask Tallow for the reply and send it */
static void
szzl_ipc_line_done(
	GObject      *source,
	GAsyncResult *res,
	gpointer      data
){
	SzzlIpcClient *c = data;
	gsize len = 0;
	gchar *line = g_data_input_stream_read_line_finish_utf8(G_DATA_INPUT_STREAM(source), res, &len, NULL);
	gchar *reply;

	if (line == NULL) {
		szzl_ipc_drop(c);
		return;
	}
	reply = ((gchar *(*)(gpointer, gint64, const gchar *))szzl_ipc_on_line->fn)(szzl_ipc_on_line->env, c->id, line);
	g_free(line);
	if (reply != NULL && reply[0] != '\0' && !szzl_ipc_write(c, reply)) {
		g_free(reply);
		szzl_ipc_drop(c);
		return;
	}
	g_free(reply);
	szzl_ipc_read_next(c);
}

static void
szzl_ipc_read_next(
	SzzlIpcClient *c
){
	g_data_input_stream_read_line_async(c->in, G_PRIORITY_DEFAULT, NULL, szzl_ipc_line_done, c);
}

/* a new connection: number it and start reading */
static gboolean
szzl_ipc_incoming(
	GSocketService    *service,
	GSocketConnection *conn,
	GObject           *source,
	gpointer           data
){
	SzzlIpcClient *c = g_new0(SzzlIpcClient, 1);

	(void)service;
	(void)source;
	(void)data;
	c->id = szzl_ipc_next_id++;
	c->conn = g_object_ref(conn);
	c->in = g_data_input_stream_new(g_io_stream_get_input_stream(G_IO_STREAM(conn)));
	c->out = g_io_stream_get_output_stream(G_IO_STREAM(conn));
	g_hash_table_insert(szzl_ipc_clients, g_memdup2(&c->id, sizeof c->id), c);
	szzl_ipc_read_next(c);
	return TRUE;
}

/*
 * szzl_ipc_listen:
 * @path: the socket path (a stale socket there is replaced)
 * @on_line: fn(i64 client, str line) -> own str, the reply ("" for none)
 * @on_close: fn(i64 client), a client went away
 *
 * Returns NULL, or the error text (newly allocated).
 */
static gchar *
szzl_ipc_listen(
	const gchar *path,
	TlwClosure  *on_line,
	TlwClosure  *on_close
){
	GError *error = NULL;
	GSocketAddress *addr;

	if (szzl_ipc_service != NULL)
		return NULL;
	g_unlink(path);
	szzl_ipc_service = g_socket_service_new();
	addr = g_unix_socket_address_new(path);
	if (!g_socket_listener_add_address(G_SOCKET_LISTENER(szzl_ipc_service), addr, G_SOCKET_TYPE_STREAM,
	                                   G_SOCKET_PROTOCOL_DEFAULT, NULL, NULL, &error)) {
		gchar *msg = g_strdup(error->message);

		g_error_free(error);
		g_object_unref(addr);
		g_clear_object(&szzl_ipc_service);
		return msg;
	}
	g_object_unref(addr);
	g_chmod(path, 0600);
	szzl_ipc_path = g_strdup(path);
	szzl_ipc_clients = g_hash_table_new_full(g_int64_hash, g_int64_equal, g_free, szzl_ipc_client_free);
	szzl_ipc_on_line = tlw_closure_ref(on_line);
	szzl_ipc_on_close = tlw_closure_ref(on_close);
	g_signal_connect(szzl_ipc_service, "incoming", G_CALLBACK(szzl_ipc_incoming), NULL);
	g_socket_service_start(szzl_ipc_service);
	return NULL;
}

/* send a line to a client; FALSE when it is gone */
static gboolean
szzl_ipc_send(
	gint64       id,
	const gchar *line
){
	SzzlIpcClient *c;

	if (szzl_ipc_clients == NULL)
		return FALSE;
	c = g_hash_table_lookup(szzl_ipc_clients, &id);
	if (c == NULL)
		return FALSE;
	if (!szzl_ipc_write(c, line)) {
		szzl_ipc_drop(c);
		return FALSE;
	}
	return TRUE;
}

/* stop listening and remove the socket file */
static void
szzl_ipc_stop(
	void
){
	if (szzl_ipc_service == NULL)
		return;
	g_socket_service_stop(szzl_ipc_service);
	g_socket_listener_close(G_SOCKET_LISTENER(szzl_ipc_service));
	g_clear_object(&szzl_ipc_service);
	if (szzl_ipc_path != NULL)
		g_unlink(szzl_ipc_path);
	g_clear_pointer(&szzl_ipc_path, g_free);
}

/*
 * szzl_ipc_request:
 * @path: the socket
 * @line: one JSON request
 * @wait_lines: how many reply lines to print; -1 to keep printing
 *              (subscribe) until the socket closes
 *
 * The client side (`szzl ctl ...`): connect, send, print replies to
 * stdout. Returns NULL or the error text.
 */
static gchar *
szzl_ipc_request(
	const gchar *path,
	const gchar *line,
	gint64       wait_lines
){
	GError *error = NULL;
	GSocketClient *client = g_socket_client_new();
	GSocketAddress *addr = g_unix_socket_address_new(path);
	GSocketConnection *conn;
	GDataInputStream *in;
	gchar *text;
	gint64 got = 0;

	conn = g_socket_client_connect(client, G_SOCKET_CONNECTABLE(addr), NULL, &error);
	g_object_unref(addr);
	g_object_unref(client);
	if (conn == NULL) {
		gchar *msg = g_strdup_printf("cannot reach szzl at %s: %s", path, error->message);

		g_error_free(error);
		return msg;
	}
	text = g_strconcat(line, "\n", NULL);
	g_output_stream_write_all(g_io_stream_get_output_stream(G_IO_STREAM(conn)), text, strlen(text), NULL, NULL, NULL);
	g_free(text);
	in = g_data_input_stream_new(g_io_stream_get_input_stream(G_IO_STREAM(conn)));
	while (wait_lines < 0 || got < wait_lines) {
		gsize len = 0;
		gchar *reply = g_data_input_stream_read_line_utf8(in, &len, NULL, NULL);

		if (reply == NULL)
			break;
		fputs(reply, stdout);
		fputc('\n', stdout);
		fflush(stdout);
		g_free(reply);
		got++;
	}
	g_object_unref(in);
	g_object_unref(conn);
	return NULL;
}

#endif /* SZZL_IPC_H */
