/* SPDX-License-Identifier: AGPL-3.0-or-later */
/*
 * szzl-term.h - the terminal state szzl.ui.term needs at file scope.
 *
 * Tallow's `inline c` blocks are function bodies, and a signal handler or
 * an atexit hook needs a C function with a fixed address and global state
 * it can reach. This header holds exactly that and nothing else; szzl is
 * rendered to a single C file, so `static` keeps it private to it.
 * docs/development/tallow-gaps.org explains why it exists.
 */
#ifndef SZZL_TERM_H
#define SZZL_TERM_H

#include <errno.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

/* the termios to restore, and whether raw mode is on */
static struct termios szzl_term_saved;
static volatile sig_atomic_t szzl_term_raw = 0;
/* the last quit signal (SIGINT, SIGTERM, SIGHUP) and a pending resize */
static volatile sig_atomic_t szzl_term_signal = 0;
static volatile sig_atomic_t szzl_term_winch = 0;

/*
 * szzl_term_restore:
 *
 * Leave raw mode: show the cursor, end mouse reporting and bracketed paste, leave the
 * alternate screen and restore the saved termios. Async-signal-safe and
 * idempotent, so the atexit hook, the fatal-signal handler and a normal
 * quit can all call it.
 */
static void
szzl_term_restore(
	void
){
	static const char seq[] = "\033[0m\033[?1006l\033[?1000l\033[?2004l\033[?25h\033[?1049l";
	ssize_t n;

	if (!szzl_term_raw)
		return;
	szzl_term_raw = 0;
	n = write(STDOUT_FILENO, seq, sizeof seq - 1);
	(void)n;
	tcsetattr(STDIN_FILENO, TCSAFLUSH, &szzl_term_saved);
}

/* SIGINT, SIGTERM, SIGHUP: remember it for the frame timer */
static void
szzl_term_on_quit(
	int sig
){
	szzl_term_signal = sig;
}

/* SIGWINCH: redraw at the next frame */
static void
szzl_term_on_winch(
	int sig
){
	(void)sig;
	szzl_term_winch = 1;
}

/* SIGSEGV, SIGABRT, ...: put the terminal back, then die as before */
static void
szzl_term_on_fatal(
	int sig
){
	szzl_term_restore();
	signal(sig, SIG_DFL);
	raise(sig);
}

/*
 * szzl_term_install_signals:
 *
 * The quit flags, the resize flag and the fatal handlers. Safe to call
 * more than once.
 */
static void
szzl_term_install_signals(
	void
){
	struct sigaction sa;

	memset(&sa, 0, sizeof sa);
	sigemptyset(&sa.sa_mask);
	sa.sa_handler = szzl_term_on_quit;
	sigaction(SIGINT, &sa, NULL);
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGHUP, &sa, NULL);
	sa.sa_handler = szzl_term_on_winch;
	sa.sa_flags = SA_RESTART;
	sigaction(SIGWINCH, &sa, NULL);
	sa.sa_handler = szzl_term_on_fatal;
	sa.sa_flags = SA_RESETHAND;
	sigaction(SIGSEGV, &sa, NULL);
	sigaction(SIGABRT, &sa, NULL);
	sigaction(SIGBUS, &sa, NULL);
	sigaction(SIGFPE, &sa, NULL);
	/* a closed pipe is an error return, not a death */
	signal(SIGPIPE, SIG_IGN);
}

#endif /* SZZL_TERM_H */
