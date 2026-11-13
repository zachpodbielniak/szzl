/* SPDX-License-Identifier: AGPL-3.0-or-later */
/*
 * szzl-suet.h - one Tallow plugin on libtallow-suet (tallow 0.23, 0.25.1).
 *
 * A SzzlSuet is a plugin's virtual machine (a TallowSuet with the
 * plugin's program loaded), the state szzl keeps for it between calls
 * (a GValue holding a TallowSuetValue: the state never leaves the VM,
 * a command's (State, str) result is taken apart with
 * tallow_suet_value_get_child, tallow 0.25.1) and two Tallow closures:
 *
 *   host    fn(str symbol, str args_json) -> own str
 *           every host function of the `szzl` module lands here; the
 *           arguments are a JSON array (each GValue made a GVariant, the
 *           tuple serialized by json-glib); the reply is "" or "u" for
 *           no result, "v" and a GVariant in text form, or "e" and an
 *           error message
 *   output  fn(str text, bool is_error) -> ()
 *           the program's print/printerr (the TallowSuet `output` signal)
 *
 * The C here only moves values: GValue and GVariant to JSON on the way
 * out, GVariant text (written by pure Tallow, szzl.plugin.suet.codec) to
 * GValues on the way in. Which functions to call, with what, and what
 * the results mean is decided in Tallow (szzl.plugin.suet.*).
 *
 * Why C: a host function is a C function pointer taking a GValue array,
 * and tallow_suet_call() takes and fills GValues; Tallow has no GValue
 * and cannot make a C function pointer from a closure
 * (docs/development/tallow-gaps.org).
 */
#ifndef SZZL_SUET_H
#define SZZL_SUET_H

#include <string.h>
#include <json-glib/json-glib.h>
#include <tallow-rt.h>
#include <tallow-suet.h>

typedef struct _SzzlSuet SzzlSuet;
struct _SzzlSuet {
	TallowSuet *vm;
	gchar      *name;
	/* the plugin's state between calls (unset until init ran) */
	GValue      state;
	gboolean    stateful;
	/* a call is running: the VM cannot be entered again (BUSY) */
	gint        busy;
	/* the next http_get id */
	gint64      next_id;
	/* encoded events that arrived while busy, delivered after the call */
	GPtrArray  *pending;
	TlwClosure *host;
	TlwClosure *output;
};

/* one bound host function: whose, and which symbol */
typedef struct {
	SzzlSuet *owner;
	gchar    *symbol;
} SzzlSuetBinding;

/* call modes of szzl_suet_call */
#define SZZL_SUET_STATE (0)
#define SZZL_SUET_JSON  (1)
#define SZZL_SUET_SPLIT (2)

/* free a binding (the TallowSuet's destroy notify) */
static void
szzl_suet_binding_free(
	gpointer data
){
	SzzlSuetBinding *b = data;

	g_free(b->symbol);
	g_free(b);
}

/* a GValue the VM handed a host function, as a GVariant: floating when new, the GValue's own (borrowed) otherwise */
static GVariant *
szzl_suet_value_variant_new(
	const GValue *v
){
	GType t = G_VALUE_TYPE(v);

	if (t == G_TYPE_STRING) {
		const gchar *s = g_value_get_string(v);

		return g_variant_new_string(s != NULL ? s : "");
	}
	if (t == G_TYPE_INT64)
		return g_variant_new_int64(g_value_get_int64(v));
	if (t == G_TYPE_UINT64)
		return g_variant_new_uint64(g_value_get_uint64(v));
	if (t == G_TYPE_DOUBLE)
		return g_variant_new_double(g_value_get_double(v));
	if (t == G_TYPE_BOOLEAN)
		return g_variant_new_boolean(g_value_get_boolean(v));
	if (t == G_TYPE_STRV) {
		const gchar * const *sv = g_value_get_boxed(v);

		return g_variant_new_strv(sv, sv != NULL ? -1 : 0);
	}
	if (t == G_TYPE_VARIANT && g_value_get_variant(v) != NULL)
		return g_value_get_variant(v);
	/* unset (none) or something with no form: null in the JSON */
	return g_variant_new_maybe(G_VARIANT_TYPE_STRING, NULL);
}

/* the arguments of a host call as a JSON array */
static gchar *
szzl_suet_args_json(
	const GValue *args,
	guint         n_args
){
	GVariant **kids;
	GVariant *tuple;
	gchar *json;
	guint i;

	if (n_args == 0)
		return g_strdup("[]");
	kids = g_new0(GVariant *, n_args);
	/* each child as a reference of ours (sinking the new ones); the tuple takes its own */
	for (i = 0; i < n_args; i++)
		kids[i] = g_variant_ref_sink(szzl_suet_value_variant_new(&args[i]));
	tuple = g_variant_ref_sink(g_variant_new_tuple(kids, n_args));
	json = json_gvariant_serialize_data(tuple, NULL);
	g_variant_unref(tuple);
	for (i = 0; i < n_args; i++)
		g_variant_unref(kids[i]);
	g_free(kids);
	return json;
}

/* the trampoline every host function of a plugin goes through */
static gboolean
szzl_suet_host_call(
	TallowSuet    *vm,
	const GValue  *args,
	guint          n_args,
	GValue        *result,
	gpointer       user_data,
	GError       **error
){
	SzzlSuetBinding *b = user_data;
	g_autofree gchar *json = NULL;
	g_autofree gchar *reply = NULL;
	GVariant *v;
	GError *perr = NULL;

	(void)vm;
	json = szzl_suet_args_json(args, n_args);
	reply = ((gchar *(*)(gpointer, const gchar *, const gchar *))b->owner->host->fn)(b->owner->host->env, b->symbol,
		json);
	if (reply == NULL || reply[0] == '\0' || reply[0] == 'u')
		return TRUE;
	if (reply[0] == 'e') {
		g_set_error(error, G_IO_ERROR, G_IO_ERROR_FAILED, "%s", reply + 1);
		return FALSE;
	}
	v = g_variant_parse(NULL, reply + 1, NULL, NULL, &perr);
	if (v == NULL) {
		g_set_error(error, G_IO_ERROR, G_IO_ERROR_INVALID_DATA, "szzl: %s gave an unreadable reply: %s",
			b->symbol, perr->message);
		g_error_free(perr);
		return FALSE;
	}
	/* g_variant_parse returns a full (non-floating) reference: the GValue takes it */
	g_value_init(result, G_TYPE_VARIANT);
	g_value_take_variant(result, v);
	return TRUE;
}

/* the program printed: hand it to the Tallow side, without the trailing newline */
static void
szzl_suet_on_output(
	TallowSuet  *vm,
	const gchar *text,
	gboolean     is_error,
	gpointer     data
){
	SzzlSuet *s = data;
	g_autofree gchar *line = g_strdup(text != NULL ? text : "");
	gsize n = strlen(line);

	(void)vm;
	while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r'))
		line[--n] = '\0';
	((void (*)(gpointer, const gchar *, gboolean))s->output->fn)(s->output->env, line, is_error);
}

/*
 * szzl_suet_new:
 * @name: the plugin's name
 * @host: fn(str, str) -> own str, the host functions' handler
 * @output: fn(str, bool) -> (), the program's output
 *
 * Returns: (transfer full): a sandboxed VM with nothing allowed, no
 * program loaded
 */
static SzzlSuet *
szzl_suet_new(
	const gchar *name,
	TlwClosure  *host,
	TlwClosure  *output
){
	SzzlSuet *s = g_new0(SzzlSuet, 1);

	s->vm = tallow_suet_new();
	s->name = g_strdup(name);
	s->pending = g_ptr_array_new_with_free_func(g_free);
	s->host = tlw_closure_ref(host);
	s->output = tlw_closure_ref(output);
	s->next_id = 1;
	tallow_suet_set_sandbox(s->vm, TRUE);
	/* no GIR calls but those plugins.tallow.gir lists (tallow 0.25.1) */
	tallow_suet_set_restrict_gir(s->vm, TRUE);
	g_signal_connect(s->vm, "output", G_CALLBACK(szzl_suet_on_output), s);
	return s;
}

/* szzl_suet_free: the VM, its program and the state go */
static void
szzl_suet_free(
	SzzlSuet *s
){
	if (s == NULL)
		return;
	if (G_IS_VALUE(&s->state))
		g_value_unset(&s->state);
	g_signal_handlers_disconnect_by_data(s->vm, s);
	g_object_unref(s->vm);
	tlw_closure_unref(s->host);
	tlw_closure_unref(s->output);
	g_ptr_array_unref(s->pending);
	g_free(s->name);
	g_free(s);
}

/* szzl_suet_bind: route the extern symbol @symbol to the host closure */
static void
szzl_suet_bind(
	SzzlSuet    *s,
	const gchar *symbol
){
	SzzlSuetBinding *b = g_new0(SzzlSuetBinding, 1);

	b->owner = s;
	b->symbol = g_strdup(symbol);
	tallow_suet_add_host_function(s->vm, symbol, szzl_suet_host_call, b, szzl_suet_binding_free);
}

/* szzl_suet_load: check and compile the plugin; NULL, or the error (transfer full) */
static gchar *
szzl_suet_load(
	SzzlSuet    *s,
	const gchar *path
){
	GError *error = NULL;

	if (!tallow_suet_load_file(s->vm, path, &error)) {
		gchar *msg = g_strdup(error->message);

		g_error_free(error);
		return msg;
	}
	return NULL;
}

/* a parsed GVariant as a call argument */
static void
szzl_suet_arg_from(
	GValue   *arg,
	GVariant *v
){
	g_value_init(arg, G_TYPE_VARIANT);
	g_value_set_variant(arg, v);
}

/*
 * szzl_suet_call:
 * @s: the plugin
 * @fn: a function of the plugin
 * @args_text: its arguments as a GVariant tuple in text form, without
 *   the state ("()" for none)
 * @mode: SZZL_SUET_STATE (the result replaces the state; "" back),
 *   SZZL_SUET_JSON (the result as JSON), SZZL_SUET_SPLIT (a (State, str)
 *   result: the first half replaces the state without leaving the VM,
 *   the second comes back as JSON)
 *
 * The state goes first when the plugin is stateful.
 *
 * Returns: (transfer full): "+" and the result, or "-" and the error
 */
static gchar *
szzl_suet_call(
	SzzlSuet    *s,
	const gchar *fn,
	const gchar *args_text,
	gint64       mode,
	gboolean     with_state
){
	GError *error = NULL;
	GVariant *tuple;
	GValue *args;
	GValue result = G_VALUE_INIT;
	guint n, extra, i;
	gboolean ok;
	gchar *out = NULL;

	tuple = g_variant_parse(NULL, args_text, NULL, NULL, &error);
	if (tuple == NULL) {
		out = g_strdup_printf("-szzl: the arguments of %s do not parse: %s", fn, error->message);
		g_error_free(error);
		return out;
	}
	/* a full reference already (g_variant_parse never returns a floating one) */
	if (!g_variant_is_container(tuple) || !g_variant_type_is_tuple(g_variant_get_type(tuple))) {
		g_variant_unref(tuple);
		return g_strdup_printf("-szzl: the arguments of %s are not a tuple", fn);
	}
	/* the arguments: the state, then the tuple's children */
	extra = with_state ? 1 : 0;
	n = (guint)g_variant_n_children(tuple);
	args = g_new0(GValue, n + extra);
	if (with_state) {
		if (G_IS_VALUE(&s->state)) {
			g_value_init(&args[0], G_VALUE_TYPE(&s->state));
			g_value_copy(&s->state, &args[0]);
		}
	}
	for (i = 0; i < n; i++) {
		GVariant *c = g_variant_get_child_value(tuple, i);

		szzl_suet_arg_from(&args[i + extra], c);
		g_variant_unref(c);
	}
	g_variant_unref(tuple);

	/* the result's form: a TallowSuetValue to keep, or a GVariant to read */
	if (mode == SZZL_SUET_JSON)
		g_value_init(&result, G_TYPE_VARIANT);
	else
		g_value_init(&result, TALLOW_TYPE_SUET_VALUE);
	s->busy++;
	ok = tallow_suet_call(s->vm, fn, args, n + extra, &result, &error);
	s->busy--;
	for (i = 0; i < n + extra; i++)
		if (G_IS_VALUE(&args[i]))
			g_value_unset(&args[i]);
	g_free(args);
	if (!ok) {
		out = g_strdup_printf("-%s", error->message);
		g_error_free(error);
		if (G_IS_VALUE(&result))
			g_value_unset(&result);
		return out;
	}

	if (mode == SZZL_SUET_STATE) {
		/* the new state replaces the old; a () or none result leaves it unset */
		if (G_IS_VALUE(&s->state))
			g_value_unset(&s->state);
		if (G_IS_VALUE(&result) && g_value_get_boxed(&result) != NULL)
			s->state = result;
		else if (G_IS_VALUE(&result))
			g_value_unset(&result);
		s->stateful = TRUE;
		return g_strdup("+");
	}
	if (mode == SZZL_SUET_JSON) {
		GVariant *v = G_IS_VALUE(&result) ? g_value_get_variant(&result) : NULL;
		gchar *json = v != NULL ? json_gvariant_serialize_data(v, NULL) : g_strdup("null");

		out = g_strconcat("+", json, NULL);
		g_free(json);
		if (G_IS_VALUE(&result))
			g_value_unset(&result);
		return out;
	}
	/* SPLIT: a (State, str) pair taken apart in the VM (tallow 0.25.1):
	 * the state's half stays a TallowSuetValue, only the text crosses */
	{
		TallowSuetValue *tv = G_IS_VALUE(&result) ? g_value_get_boxed(&result) : NULL;
		TallowSuetValue *st = NULL;
		TallowSuetValue *rest = NULL;
		GVariant *v = NULL;

		if (tv == NULL)
			out = g_strdup_printf("-szzl: %s returned nothing, not a (State, str) pair", fn);
		else if (tallow_suet_value_get_length(tv, NULL) != 2
			|| (st = tallow_suet_value_get_child(tv, "0", &error)) == NULL
			|| (rest = tallow_suet_value_get_child(tv, "1", &error)) == NULL
			|| (v = tallow_suet_value_to_variant(rest, &error)) == NULL)
			out = g_strdup_printf("-szzl: %s must return a (State, str) pair%s%s", fn,
				error != NULL ? ": " : "", error != NULL ? error->message : "");
		else {
			gchar *json = json_gvariant_serialize_data(v, NULL);

			if (G_IS_VALUE(&s->state))
				g_value_unset(&s->state);
			g_value_init(&s->state, TALLOW_TYPE_SUET_VALUE);
			g_value_take_boxed(&s->state, st);
			st = NULL;
			out = g_strconcat("+", json, NULL);
			g_free(json);
		}
		g_clear_error(&error);
		if (v != NULL)
			g_variant_unref(v);
		if (st != NULL)
			tallow_suet_value_unref(st);
		if (rest != NULL)
			tallow_suet_value_unref(rest);
		if (G_IS_VALUE(&result))
			g_value_unset(&result);
		return out;
	}
}

/*
 * szzl_suet_signature:
 * @s: the plugin
 * @fn: a function of the loaded program
 *
 * The function's signature as tallow_suet_get_function_signature() gives
 * it (tallow 0.25.1): its result type first, then its parameter types,
 * spelled as tallow_suet_value_get_type_name() spells them ("State",
 * "[str]", "(State, str)", "()" for no result). Whether it fits is
 * decided in Tallow (szzl.plugin.suet.sandbox.signature_problem).
 *
 * Returns: (transfer full): the types, NULL-terminated; empty when the
 *   program has no such function
 */
static gchar **
szzl_suet_signature(
	SzzlSuet    *s,
	const gchar *fn
){
	g_auto(GStrv) types = NULL;
	g_autofree gchar *result = NULL;
	GPtrArray *out = g_ptr_array_new();
	guint i;

	if (tallow_suet_get_function_signature(s->vm, fn, NULL, &types, &result, NULL, NULL)) {
		g_ptr_array_add(out, g_steal_pointer(&result));
		for (i = 0; types[i] != NULL; i++)
			g_ptr_array_add(out, g_strdup(types[i]));
	}
	g_ptr_array_add(out, NULL);
	return (gchar **)g_ptr_array_free(out, FALSE);
}

/* szzl_suet_has: does the loaded plugin define @fn */
static gboolean
szzl_suet_has(
	SzzlSuet    *s,
	const gchar *fn
){
	return tallow_suet_has_function(s->vm, fn);
}

/* szzl_suet_push_pending: keep an encoded event for when the running call returns */
static void
szzl_suet_push_pending(
	SzzlSuet    *s,
	const gchar *event
){
	g_ptr_array_add(s->pending, g_strdup(event));
}

/* szzl_suet_take_pending: the events queued while busy (transfer full, NULL-terminated) */
static gchar **
szzl_suet_take_pending(
	SzzlSuet *s
){
	gchar **out;

	g_ptr_array_add(s->pending, NULL);
	out = (gchar **)g_ptr_array_free(s->pending, FALSE);
	s->pending = g_ptr_array_new_with_free_func(g_free);
	return out;
}

#endif /* SZZL_SUET_H */
