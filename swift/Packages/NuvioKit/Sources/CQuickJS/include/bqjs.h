#ifndef BQJS_H
#define BQJS_H

#include <stddef.h>

/// One JavaScript engine for one plugin run. Not thread safe: call it from
/// one place at a time. It may move between threads between calls.
typedef struct bq_engine bq_engine;

/// Answers `__host(name, argsJSON)`. Returns JSON text from malloc, or NULL
/// for undefined. The engine frees it.
typedef char *(*bq_host_fn)(void *opaque, const char *name, const char *args_json);
/// Asked regularly while a script runs. Nonzero stops it.
typedef int (*bq_interrupt_fn)(void *opaque);

bq_engine *bq_new(void *opaque, bq_host_fn host, bq_interrupt_fn interrupt, size_t memory_limit, size_t stack_limit);
/// Runs `source`. Returns NULL, or the error's text from malloc.
char *bq_eval(bq_engine *engine, const char *source, size_t length, const char *name);
/// Calls the global function `name` with one number and one string.
char *bq_call(bq_engine *engine, const char *name, int number, const char *text, size_t length);
void bq_free(bq_engine *engine);

#endif
