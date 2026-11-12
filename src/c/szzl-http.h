/* SPDX-License-Identifier: AGPL-3.0-or-later */
/*
 * szzl-http.h - one asynchronous HTTP GET with a Tallow callback.
 *
 * Tallow's `await` cannot be matched with ok/err yet (E0417), so a failed
 * request (no network, DNS) would reject a fiber nobody watches and the
 * user would never hear of it. This helper uses libsoup's callback API
 * instead and always calls back, with the HTTP status (or -1 and the
 * error text) and the body. The callback is a Tallow closure
 * `fn(i64, str)`, called through the closure ABI of tlw-closure.h.
 * docs/development/tallow-gaps.org explains why it exists.
 */
#ifndef SZZL_HTTP_H
#define SZZL_HTTP_H

#include <libsoup/soup.h>
#include <tallow-rt.h>

typedef struct {
	TlwClosure *cb;
	SoupMessage *msg;
} SzzlHttpCall;

/* call the Tallow closure fn(i64 status, str text) */
static void
szzl_http_deliver(
	TlwClosure  *cb,
	gint64       status,
	const gchar *text
){
	((void (*)(gpointer, gint64, const gchar *))cb->fn)(cb->env, status, text);
}

/* libsoup finished: hand the status and body (or the error) to Tallow */
static void
szzl_http_done(
	GObject      *source,
	GAsyncResult *res,
	gpointer      data
){
	SzzlHttpCall *call = data;
	GError *error = NULL;
	GBytes *body;

	body = soup_session_send_and_read_finish(SOUP_SESSION(source), res, &error);
	if (body == NULL) {
		szzl_http_deliver(call->cb, -1, error != NULL ? error->message : "request failed");
		g_clear_error(&error);
	} else {
		gsize n = 0;
		const gchar *d = g_bytes_get_data(body, &n);
		gchar *text = g_strndup(d != NULL ? d : "", n);

		szzl_http_deliver(call->cb, (gint64)soup_message_get_status(call->msg), text);
		g_free(text);
		g_bytes_unref(body);
	}
	tlw_closure_unref(call->cb);
	g_object_unref(call->msg);
	g_free(call);
}

/*
 * szzl_http_get:
 * @session: the session (its User-Agent is used)
 * @url: the URL
 * @cb: called once with (status, body) or (-1, error message)
 *
 * Starts a GET; returns FALSE (after calling @cb with -1) for a URL
 * libsoup cannot parse.
 */
static gboolean
szzl_http_get(
	SoupSession *session,
	const gchar *url,
	TlwClosure  *cb
){
	SzzlHttpCall *call;
	SoupMessage *msg = soup_message_new("GET", url);

	if (msg == NULL) {
		szzl_http_deliver(cb, -1, "not a valid URL");
		return FALSE;
	}
	call = g_new0(SzzlHttpCall, 1);
	call->cb = tlw_closure_ref(cb);
	call->msg = msg;
	soup_session_send_and_read_async(session, msg, G_PRIORITY_DEFAULT, NULL, szzl_http_done, call);
	return TRUE;
}

#endif /* SZZL_HTTP_H */
