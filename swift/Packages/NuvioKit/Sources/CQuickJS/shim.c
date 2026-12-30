#include "bqjs.h"
#include "quickjs.h"
#include <stdlib.h>
#include <string.h>

struct bq_engine {
    JSRuntime *rt;
    JSContext *ctx;
    void *opaque;
    bq_host_fn host;
    bq_interrupt_fn interrupt;
};

static JSValue host_call(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv) {
    bq_engine *e = JS_GetContextOpaque(ctx);
    if (argc < 2) return JS_UNDEFINED;
    const char *name = JS_ToCString(ctx, argv[0]);
    if (!name) return JS_EXCEPTION;
    const char *args = JS_ToCString(ctx, argv[1]);
    if (!args) {
        JS_FreeCString(ctx, name);
        return JS_EXCEPTION;
    }
    char *out = e->host(e->opaque, name, args);
    JS_FreeCString(ctx, name);
    JS_FreeCString(ctx, args);
    if (!out) return JS_UNDEFINED;
    JSValue value = JS_NewStringLen(ctx, out, strlen(out));
    free(out);
    return value;
}

static int on_interrupt(JSContext *ctx, void *opaque) {
    bq_engine *e = opaque;
    return e->interrupt(e->opaque);
}

bq_engine *bq_new(void *opaque, bq_host_fn host, bq_interrupt_fn interrupt, size_t memory_limit, size_t stack_limit) {
    bq_engine *e = calloc(1, sizeof(*e));
    if (!e) return NULL;
    e->opaque = opaque;
    e->host = host;
    e->interrupt = interrupt;
    e->rt = JS_NewRuntime();
    if (!e->rt) {
        free(e);
        return NULL;
    }
    JS_SetMemoryLimit(e->rt, memory_limit);
    JS_SetMaxStackSize(e->rt, stack_limit);
    JS_SetInterruptHandler(e->rt, on_interrupt, e);
    e->ctx = JS_NewContext(e->rt);
    if (!e->ctx) {
        JS_FreeRuntime(e->rt);
        free(e);
        return NULL;
    }
    JS_SetContextOpaque(e->ctx, e);
    JSValue global = JS_GetGlobalObject(e->ctx);
    JS_SetPropertyStr(e->ctx, global, "__host", JS_NewCFunction(e->ctx, host_call, "__host", 2));
    JS_FreeValue(e->ctx, global);
    return e;
}

static char *copy_text(const char *text) {
    if (!text) text = "Unknown script error";
    size_t n = strlen(text) + 1;
    char *out = malloc(n);
    if (out) memcpy(out, text, n);
    return out;
}

static char *take_error(JSContext *ctx) {
    JSValue error = JS_GetException(ctx);
    const char *text = JS_ToCString(ctx, error);
    char *out = copy_text(text);
    if (text) JS_FreeCString(ctx, text);
    else JS_FreeValue(ctx, JS_GetException(ctx));
    JS_FreeValue(ctx, error);
    return out;
}

static char *finish(bq_engine *e, JSValue value) {
    if (JS_IsException(value)) return take_error(e->ctx);
    JS_FreeValue(e->ctx, value);
    JSContext *job;
    int state;
    while ((state = JS_ExecutePendingJob(e->rt, &job)) > 0) {}
    return state < 0 ? take_error(job) : NULL;
}

char *bq_eval(bq_engine *e, const char *source, size_t length, const char *name) {
    JS_UpdateStackTop(e->rt);
    return finish(e, JS_Eval(e->ctx, source, length, name, JS_EVAL_TYPE_GLOBAL));
}

char *bq_call(bq_engine *e, const char *name, int number, const char *text, size_t length) {
    JS_UpdateStackTop(e->rt);
    JSValue global = JS_GetGlobalObject(e->ctx);
    JSValue function = JS_GetPropertyStr(e->ctx, global, name);
    JSValue argv[2] = { JS_NewInt32(e->ctx, number), JS_NewStringLen(e->ctx, text, length) };
    JSValue result = JS_Call(e->ctx, function, global, 2, argv);
    JS_FreeValue(e->ctx, argv[0]);
    JS_FreeValue(e->ctx, argv[1]);
    JS_FreeValue(e->ctx, function);
    JS_FreeValue(e->ctx, global);
    return finish(e, result);
}

void bq_free(bq_engine *e) {
    if (!e) return;
    JS_UpdateStackTop(e->rt);
    JS_FreeContext(e->ctx);
    JS_FreeRuntime(e->rt);
    free(e);
}
