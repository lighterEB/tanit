#include "quickjs.h"
#include <string.h>
#include <time.h>

typedef struct {
    const char *path;
    size_t path_len;
    const uint8_t *data;
    size_t len;
    bool text;
} Snapshot;

typedef struct {
    const Snapshot *files;
    size_t count;
    char *data;
    size_t used, capacity;
    clock_t start;
    bool overflow;
} State;

static int interrupt(JSContext *ctx, void *opaque) {
    State *s = opaque;
    return s->overflow || clock() - s->start >= 5 * CLOCKS_PER_SEC;
}

static bool append(State *s, const char *data, size_t len) {
    if (len > s->capacity - s->used) {
        s->overflow = true;
        return false;
    }
    memcpy(s->data + s->used, data, len);
    s->used += len;
    return true;
}

static bool print_value(JSContext *ctx, JSValueConst value) {
    size_t len;
    const char *text = JS_ToCStringLen(ctx, &len, value);
    if (!text) return false;
    bool ok = append(JS_GetContextOpaque(ctx), text, len);
    JS_FreeCString(ctx, text);
    return ok;
}

static JSValue log_values(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv) {
    State *s = JS_GetContextOpaque(ctx);
    for (int i = 0; i < argc; i++) {
        if (i) append(s, " ", 1);
        if (!print_value(ctx, argv[i])) {
            if (s->overflow) return JS_ThrowRangeError(ctx, "Output limit exceeded");
            return JS_EXCEPTION;
        }
    }
    append(s, "\n", 1);
    return JS_UNDEFINED;
}

static JSValue read_snapshot(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv, int binary) {
    State *s = JS_GetContextOpaque(ctx);
    if (argc != 1 || !JS_IsString(argv[0])) return JS_ThrowTypeError(ctx, "Expected a snapshot path");
    size_t len;
    const char *path = JS_ToCStringLen(ctx, &len, argv[0]);
    if (!path) return JS_EXCEPTION;
    const Snapshot *found = NULL;
    for (size_t i = 0; i < s->count; i++) {
        const Snapshot *f = &s->files[i];
        if (len == f->path_len && !memcmp(f->path, path, len)) {
            found = f;
            break;
        }
    }
    JS_FreeCString(ctx, path);
    if (!found) return JS_ThrowReferenceError(ctx, "Path not in read_files");
    if (binary) return JS_NewUint8ArrayCopy(ctx, found->data, found->len);
    if (!found->text) return JS_ThrowTypeError(ctx, "Invalid UTF-8, use readBytes");
    return JS_NewStringLen(ctx, (const char *)found->data, found->len);
}

int tanit_eval(const Snapshot *files, size_t count, const char *code, size_t len, char *output, size_t *size) {
    State state = {.files = files, .count = count, .data = output, .capacity = *size, .start = clock()};
    *size = 0;
    JSRuntime *rt = JS_NewRuntime();
    if (!rt) return 2;
    JS_SetMemoryLimit(rt, 64 * 1024 * 1024);
    JS_SetMaxStackSize(rt, 1024 * 1024);
    JS_SetInterruptHandler(rt, interrupt, &state);
    JSContext *ctx = JS_NewContext(rt);
    if (!ctx) { JS_FreeRuntime(rt); return 2; }
    JS_SetContextOpaque(ctx, &state);
    JSValue global = JS_GetGlobalObject(ctx);
    JSValue console = JS_NewObject(ctx);
    JS_SetPropertyStr(ctx, console, "log", JS_NewCFunction(ctx, log_values, "log", 1));
    JS_SetPropertyStr(ctx, global, "console", console);
    JSValue api = JS_NewObject(ctx);
    JS_SetPropertyStr(ctx, api, "readText", JS_NewCFunctionMagic(ctx, read_snapshot, "readText", 1, JS_CFUNC_generic_magic, 0));
    JS_SetPropertyStr(ctx, api, "readBytes", JS_NewCFunctionMagic(ctx, read_snapshot, "readBytes", 1, JS_CFUNC_generic_magic, 1));
    JS_SetPropertyStr(ctx, global, "tanit", api);
    JS_FreeValue(ctx, global);
    JSValue result = JS_Eval(ctx, code, len, "<run_js>", JS_EVAL_TYPE_GLOBAL);
    bool failed = JS_IsException(result);
    if (!failed && !JS_IsUndefined(result)) {
        if (JS_IsObject(result)) {
            JSValue json = JS_JSONStringify(ctx, result, JS_UNDEFINED, JS_UNDEFINED);
            JS_FreeValue(ctx, result);
            result = json;
        }
        failed = JS_IsException(result) || !print_value(ctx, result);
    }
    if (failed && !state.overflow) {
        JSValue error = JS_GetException(ctx);
        print_value(ctx, error);
        JS_FreeValue(ctx, error);
    }
    JS_FreeValue(ctx, result);
    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    if (state.overflow) return 3;
    *size = state.used;
    return failed ? 1 : 0;
}
