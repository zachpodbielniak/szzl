;;; Directory Local Variables -*- no-byte-compile: t -*-
;;; Editor setup for szzl's Tallow sources: the module search path and the
;;; generated YamlGlib GIR the build uses (make renders with -I src
;;; -I build/release/gen and TALLOW_GIR_PATH=build/gir).  Read by tallow-mode
;;; (tallow lsp through eglot, and the tallow CLI commands); paths are
;;; relative to the project root.  Run `make' once so build/ exists.

((tallow-mode . ((tallow-include-dirs . ("src" "build/release/gen"))
                 (tallow-gir-dirs . ("build/gir")))))
