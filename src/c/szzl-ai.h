/* SPDX-License-Identifier: AGPL-3.0-or-later */
/*
 * szzl-ai.h - local AI music generation through ai-glib's
 * AiAcestepClient (acestep.cpp's ace-server), with Tallow callbacks.
 *
 * Two steps, as szzl.ai.flow drives them: compose (the model's language
 * model writes the song out: caption, lyrics, tempo, key and its notes)
 * and render (the notes become audio, written to a file). Every decision
 * (the caption, retrying a song written without words, the title, the
 * file's name and folder) is Tallow's; this header only carries requests
 * and answers across ai-glib's async API, which Tallow cannot await with
 * an error (E0417, the same gap as szzl-http.h), and writes the audio
 * with its ID3 title, since Tallow has no byte-file write.
 *
 * Callbacks are Tallow closures (TlwClosure ABI, cb->fn(cb->env, ...)),
 * called exactly once. szzl_ai_cancel_all() calls off every job in
 * flight: its callback still runs, with an error, and the Tallow side
 * drops answers that belong to a flow it has left. On quit,
 * szzl_ai_drain() runs the main context until those calls are done (ai-glib
 * tells the server to cancel before it calls back), so szzl does not exit
 * with the model still working for it.
 * docs/development/tallow-gaps.org lists this helper.
 */
#ifndef SZZL_AI_H
#define SZZL_AI_H

#include <errno.h>
#include <string.h>
#include <glib.h>
#include <glib/gstdio.h>
#include <json-glib/json-glib.h>
#include <ai-glib.h>
#include <tallow-rt.h>

/* one compose or render in flight */
typedef struct {
	TlwClosure *cb;
	/* render only: where the audio goes and the title its tag carries */
	gchar *path;
	gchar *title;
} SzzlAiCall;

/*
 * szzl_ai_inflight:
 * @delta: +1 when a call starts, -1 when it ends, 0 to ask
 *
 * How many compose and render calls have not called back yet. A
 * function-local static, as szzl_ai_cancellable().
 *
 * Returns: the count after @delta
 */
static gint
szzl_ai_inflight(
	gint delta
){
	static gint count = 0;

	count += delta;
	return count;
}

/*
 * szzl_ai_cancellable:
 * @renew: replace the current cancellable with a fresh one (after a cancel)
 *
 * The cancellable every new job uses. A function-local static, since
 * szzl renders to one C file and Tallow has no module state.
 *
 * Returns: (transfer none): the cancellable
 */
static GCancellable *
szzl_ai_cancellable(
	gboolean renew
){
	static GCancellable *current = NULL;

	if (renew && current != NULL) {
		g_object_unref(current);
		current = NULL;
	}
	if (current == NULL)
		current = g_cancellable_new();
	return current;
}

/* the call's closure, references and strings are released */
static void
szzl_ai_call_free(
	SzzlAiCall *call
){
	tlw_closure_unref(call->cb);
	g_free(call->path);
	g_free(call->title);
	g_free(call);
	szzl_ai_inflight(-1);
}

/*
 * szzl_ai_client:
 * @url: the ace-server's base URL
 * @key_file: a file holding the bearer key, or "" for none
 *
 * A client for one job; a key file that cannot be read means no key
 * (the server's 401 says the rest).
 *
 * Returns: (transfer full): the client
 */
static AiAcestepClient *
szzl_ai_client(
	const gchar *url,
	const gchar *key_file
){
	AiAcestepClient *client;
	gchar *key = NULL;

	client = ai_acestep_client_new_with_url(url);
	if (key_file != NULL && key_file[0] != '\0' && g_file_get_contents(key_file, &key, NULL, NULL)) {
		g_strstrip(key);
		if (key[0] != '\0')
			ai_acestep_client_set_api_key(client, key);
		/* the key leaves memory with the string */
		memset(key, 0, strlen(key));
		g_free(key);
	}
	return client;
}

/*
 * szzl_ai_request_of:
 * @body: a JSON object: every member becomes a parameter
 * @error: where a body that is not a JSON object is reported
 *
 * Returns: (transfer full) (nullable): the request, or %NULL
 */
static AiMediaRequest *
szzl_ai_request_of(
	const gchar  *body,
	GError      **error
){
	JsonParser *parser;
	JsonObject *obj;
	GList *members;
	GList *it;
	AiMediaRequest *req;

	parser = json_parser_new();
	if (!json_parser_load_from_data(parser, body, -1, error)) {
		g_object_unref(parser);
		return NULL;
	}
	if (json_parser_get_root(parser) == NULL || !JSON_NODE_HOLDS_OBJECT(json_parser_get_root(parser))) {
		g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_INVALID_DATA, "the request is not a JSON object");
		g_object_unref(parser);
		return NULL;
	}
	obj = json_node_get_object(json_parser_get_root(parser));
	req = ai_media_request_new(NULL, NULL);
	members = json_object_get_members(obj);
	for (it = members; it != NULL; it = it->next) {
		const gchar *name = (const gchar *)it->data;

		ai_media_request_set_param_json(req, name, json_node_copy(json_object_get_member(obj, name)));
	}
	g_list_free(members);
	g_object_unref(parser);
	return req;
}

/* call the Tallow closure fn(str error, str plan) */
static void
szzl_ai_deliver2(
	TlwClosure  *cb,
	const gchar *error,
	const gchar *text
){
	((void (*)(gpointer, const gchar *, const gchar *))cb->fn)(cb->env, error, text);
}

/* call the Tallow closure fn(str error) */
static void
szzl_ai_deliver1(
	TlwClosure  *cb,
	const gchar *error
){
	((void (*)(gpointer, const gchar *))cb->fn)(cb->env, error);
}

/* the language model wrote the song: hand its plan (a JSON object) to Tallow */
static void
szzl_ai_composed(
	GObject      *source,
	GAsyncResult *res,
	gpointer      data
){
	SzzlAiCall *call = data;
	GError *error = NULL;
	AiMediaRequest *plan;

	plan = ai_acestep_client_compose_finish(AI_ACESTEP_CLIENT(source), res, &error);
	if (plan == NULL) {
		szzl_ai_deliver2(call->cb, error != NULL ? error->message : "the song could not be written", "");
		g_clear_error(&error);
	} else {
		gchar *text = ai_media_request_to_json(plan);

		szzl_ai_deliver2(call->cb, "", text);
		g_free(text);
		g_object_unref(plan);
	}
	szzl_ai_call_free(call);
	g_object_unref(source);
}

/*
 * szzl_ai_compose:
 * @url: the ace-server's base URL
 * @key_file: the bearer key's file, or ""
 * @body: the /lm request as a JSON object (caption, lyrics, duration, vocal_language)
 * @cb: called once with ("", plan JSON) or (error, "")
 *
 * Asks the model to write a song out.
 */
static void
szzl_ai_compose(
	const gchar *url,
	const gchar *key_file,
	const gchar *body,
	TlwClosure  *cb
){
	GError *error = NULL;
	AiMediaRequest *req;
	SzzlAiCall *call;

	req = szzl_ai_request_of(body, &error);
	if (req == NULL) {
		szzl_ai_deliver2(cb, error->message, "");
		g_clear_error(&error);
		return;
	}
	call = g_new0(SzzlAiCall, 1);
	call->cb = tlw_closure_ref(cb);
	szzl_ai_inflight(1);
	ai_acestep_client_compose_async(szzl_ai_client(url, key_file), req, szzl_ai_cancellable(FALSE),
		szzl_ai_composed, call);
	g_object_unref(req);
}

/*
 * szzl_ai_sound_start:
 * @data: an MP3
 * @n: its length
 *
 * Where the sound starts: after an ID3v2 tag the audio may already carry
 * (its 28-bit "syncsafe" size, plus a footer when flagged), so szzl's
 * own tag replaces it rather than stacking on it.
 *
 * Returns: the offset of the first audio byte
 */
static gsize
szzl_ai_sound_start(
	const guint8 *data,
	gsize         n
){
	gsize size;

	if (n < 10 || memcmp(data, "ID3", 3) != 0)
		return 0;
	size = ((gsize)(data[6] & 0x7f) << 21) | ((gsize)(data[7] & 0x7f) << 14)
		| ((gsize)(data[8] & 0x7f) << 7) | (gsize)(data[9] & 0x7f);
	size += 10 + ((data[5] & 0x10) ? 10 : 0);
	return size <= n ? size : n;
}

/* a 28-bit syncsafe size, seven bits to a byte, into out[0..3] */
static void
szzl_ai_syncsafe(
	guint8 *out,
	gsize   size
){
	out[0] = (guint8)((size >> 21) & 0x7f);
	out[1] = (guint8)((size >> 14) & 0x7f);
	out[2] = (guint8)((size >> 7) & 0x7f);
	out[3] = (guint8)(size & 0x7f);
}

/*
 * szzl_ai_write_titled:
 * @path: the file to write (atomically: a temporary beside it, renamed)
 * @audio: the MP3 the model rendered
 * @title: the name its ID3v2.4 TIT2 frame carries (UTF-8), or "" for no tag
 * @error: where a failed write is reported
 *
 * Returns: %TRUE when the file is whole on disk
 */
static gboolean
szzl_ai_write_titled(
	const gchar  *path,
	GBytes       *audio,
	const gchar  *title,
	GError      **error
){
	gsize n = 0;
	const guint8 *data = g_bytes_get_data(audio, &n);
	gsize start = szzl_ai_sound_start(data, n);
	gsize tlen = strlen(title);
	GByteArray *out = g_byte_array_new();
	gboolean ok;

	if (tlen > 0) {
		guint8 head[10] = { 'I', 'D', '3', 4, 0, 0, 0, 0, 0, 0 };
		guint8 frame[10] = { 'T', 'I', 'T', '2', 0, 0, 0, 0, 0, 0 };
		guint8 enc = 3; /* UTF-8 */

		szzl_ai_syncsafe(head + 6, 10 + 1 + tlen);
		szzl_ai_syncsafe(frame + 4, 1 + tlen);
		g_byte_array_append(out, head, 10);
		g_byte_array_append(out, frame, 10);
		g_byte_array_append(out, &enc, 1);
		g_byte_array_append(out, (const guint8 *)title, (guint)tlen);
	}
	g_byte_array_append(out, data + start, (guint)(n - start));
	ok = g_file_set_contents(path, (const gchar *)out->data, (gssize)out->len, error);
	g_byte_array_unref(out);
	return ok;
}

/* the audio is rendered: write it with its title and tell Tallow */
static void
szzl_ai_rendered(
	GObject      *source,
	GAsyncResult *res,
	gpointer      data
){
	SzzlAiCall *call = data;
	GError *error = NULL;
	GBytes *audio;
	gchar *dir;

	audio = ai_acestep_client_render_finish(AI_ACESTEP_CLIENT(source), res, NULL, &error);
	if (audio == NULL || g_bytes_get_size(audio) == 0) {
		szzl_ai_deliver1(call->cb, error != NULL ? error->message : "the model rendered no sound");
	} else {
		dir = g_path_get_dirname(call->path);
		if (g_mkdir_with_parents(dir, 0755) != 0) {
			gchar *msg = g_strdup_printf("cannot make %s: %s", dir, g_strerror(errno));

			szzl_ai_deliver1(call->cb, msg);
			g_free(msg);
		} else if (!szzl_ai_write_titled(call->path, audio, call->title, &error)) {
			szzl_ai_deliver1(call->cb, error->message);
		} else {
			szzl_ai_deliver1(call->cb, "");
		}
		g_free(dir);
	}
	g_clear_error(&error);
	if (audio != NULL)
		g_bytes_unref(audio);
	szzl_ai_call_free(call);
	g_object_unref(source);
}

/*
 * szzl_ai_render:
 * @url: the ace-server's base URL
 * @key_file: the bearer key's file, or ""
 * @plan: the /synth request as a JSON object (a plan from compose, or caption and duration)
 * @path: the file the audio is written to (its folder is made)
 * @title: the title its ID3 tag carries, or ""
 * @cb: called once with "" when the file is written, or the error
 *
 * Asks the model to render a song and writes it.
 */
static void
szzl_ai_render(
	const gchar *url,
	const gchar *key_file,
	const gchar *plan,
	const gchar *path,
	const gchar *title,
	TlwClosure  *cb
){
	GError *error = NULL;
	AiMediaRequest *req;
	SzzlAiCall *call;

	req = szzl_ai_request_of(plan, &error);
	if (req == NULL) {
		szzl_ai_deliver1(cb, error->message);
		g_clear_error(&error);
		return;
	}
	call = g_new0(SzzlAiCall, 1);
	call->cb = tlw_closure_ref(cb);
	call->path = g_strdup(path);
	call->title = g_strdup(title);
	szzl_ai_inflight(1);
	ai_acestep_client_render_async(szzl_ai_client(url, key_file), req, szzl_ai_cancellable(FALSE),
		szzl_ai_rendered, call);
	g_object_unref(req);
}

/*
 * szzl_ai_cancel_all:
 *
 * Calls off every compose and render in flight (the server's jobs are
 * cancelled too); later jobs use a fresh cancellable.
 */
static void
szzl_ai_cancel_all(void)
{
	g_cancellable_cancel(szzl_ai_cancellable(FALSE));
	szzl_ai_cancellable(TRUE);
}

/* a timeout that only wakes the main context */
static gboolean
szzl_ai_wake(
	gpointer data
){
	(void)data;
	return G_SOURCE_REMOVE;
}

/*
 * szzl_ai_drain:
 * @timeout_ms: the longest to wait
 *
 * Runs the default main context until every compose and render has called
 * back (after szzl_ai_cancel_all(), once the server heard the cancel), or
 * until @timeout_ms passed. Called after the main loop has ended.
 *
 * Returns: %TRUE when none is left in flight
 */
static gboolean
szzl_ai_drain(
	guint timeout_ms
){
	GMainContext *ctx = g_main_context_default();
	gint64 deadline = g_get_monotonic_time() + (gint64)timeout_ms * 1000;

	while (szzl_ai_inflight(0) > 0 && g_get_monotonic_time() < deadline) {
		/* wake at least every 50 ms to look at the deadline */
		GSource *wake = g_timeout_source_new(50);

		g_source_set_callback(wake, szzl_ai_wake, NULL, NULL);
		g_source_attach(wake, ctx);
		g_main_context_iteration(ctx, TRUE);
		g_source_destroy(wake);
		g_source_unref(wake);
	}
	return szzl_ai_inflight(0) == 0;
}

#endif /* SZZL_AI_H */
