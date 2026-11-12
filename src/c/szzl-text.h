/* SPDX-License-Identifier: AGPL-3.0-or-later */
/*
 * szzl-text.h - terminal cells and widths of UTF-8 text.
 *
 * The screen needs characters and their width in cells (East Asian wide
 * characters take two, combining marks none). GLib's Unicode tables have
 * the answers and the Tallow prelude has no code-point iteration, so
 * these two functions stay C. They have no effects, so szzl.ui.text
 * declares them `pure extern fn`, and every widget that measures text can
 * be pure (an `inline c` block never can be).
 * docs/development/tallow-gaps.org explains why it exists.
 */
#ifndef SZZL_TEXT_H
#define SZZL_TEXT_H

#include <glib.h>
#include <string.h>

/**
 * szzl_text_cells:
 * @s: UTF-8 text (anything else is read as Latin-1)
 *
 * Split @s into screen cells. A wide character is followed by an empty
 * string (the cell it covers); combining marks join the character before
 * them; control characters become "?".
 *
 * Returns: (transfer full) (element-type utf8): the cells
 */
static GPtrArray *
szzl_text_cells(
	const gchar    *s
){
	GPtrArray *out;
	const gchar *p;
	g_autofree gchar *fixed = NULL;

	out = g_ptr_array_new_with_free_func(g_free);
	p = s;
	/* not UTF-8: show the bytes as Latin-1 so nothing is lost */
	if (!g_utf8_validate(s, -1, NULL)) {
		fixed = g_convert(s, -1, "UTF-8", "ISO-8859-1", NULL, NULL, NULL);
		if (fixed == NULL)
			return out;
		p = fixed;
	}
	while (*p != '\0') {
		gunichar c = g_utf8_get_char(p);
		const gchar *next = g_utf8_next_char(p);

		if (g_unichar_iszerowidth(c) && out->len > 0) {
			/* a combining mark joins the last visible cell */
			guint last = out->len - 1;
			gchar *joined;

			while (last > 0 && ((gchar *)g_ptr_array_index(out, last))[0] == '\0')
				last--;
			joined = g_strdup_printf("%s%.*s", (gchar *)g_ptr_array_index(out, last), (int)(next - p), p);
			g_free(g_ptr_array_index(out, last));
			g_ptr_array_index(out, last) = joined;
		} else if (c < 0x20 || c == 0x7f) {
			g_ptr_array_add(out, g_strdup("?"));
		} else {
			g_ptr_array_add(out, g_strndup(p, next - p));
			if (g_unichar_iswide(c))
				g_ptr_array_add(out, g_strdup(""));
		}
		p = next;
	}
	return out;
}

/**
 * szzl_text_width:
 * @s: UTF-8 text (anything else counts one cell per byte)
 *
 * Returns: the width of @s in terminal cells
 */
static gint64
szzl_text_width(
	const gchar    *s
){
	const gchar *p;
	gint64 w;

	p = s;
	w = 0;
	if (!g_utf8_validate(s, -1, NULL))
		return (gint64)strlen(s);
	while (*p != '\0') {
		gunichar c = g_utf8_get_char(p);

		if (!g_unichar_iszerowidth(c))
			w += g_unichar_iswide(c) ? 2 : 1;
		p = g_utf8_next_char(p);
	}
	return w;
}

#endif /* SZZL_TEXT_H */
