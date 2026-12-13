//go:build linux && !android && ohos

#include <napi/native_api.h>
#include <stdlib.h>
#include <string.h>
#include "_cgo_export.h"

typedef struct {
  napi_async_work work;
  napi_deferred deferred;
  char *action;
  char *payload;
  char *response;
} request;

static void release_request(napi_env env, request *r) {
  if (!r) return;
  if (r->work) napi_delete_async_work(env, r->work);
  free(r->action);
  free(r->payload);
  free(r->response);
  free(r);
}

static char *read_string(napi_env env, napi_value value, size_t limit) {
  size_t len = 0;
  if (napi_get_value_string_utf8(env, value, NULL, 0, &len) != napi_ok || len > limit) return NULL;
  char *buf = malloc(len + 1);
  size_t copied = 0;
  if (!buf || napi_get_value_string_utf8(env, value, buf, len + 1, &copied) != napi_ok ||
      copied != len || memchr(buf, 0, len)) {
    free(buf);
    return NULL;
  }
  return buf;
}

static void execute(napi_env env, void *data) {
  request *r = data;
  r->response = FlowLensInvoke(r->action, r->payload);
}

static void complete(napi_env env, napi_status status, void *data) {
  request *r = data;
  napi_value result;
  if (status == napi_ok && r->response &&
      napi_create_string_utf8(env, r->response, NAPI_AUTO_LENGTH, &result) == napi_ok) {
    napi_resolve_deferred(env, r->deferred, result);
  } else {
    napi_get_undefined(env, &result);
    napi_reject_deferred(env, r->deferred, result);
  }
  release_request(env, r);
}

static napi_value invoke(napi_env env, napi_callback_info info) {
  size_t count = 2;
  napi_value args[2], name, promise;
  request *r = calloc(1, sizeof(request));
  if (!r || napi_get_cb_info(env, info, &count, args, NULL, NULL) != napi_ok || count != 2 ||
      !(r->action = read_string(env, args[0], 32)) ||
      !(r->payload = read_string(env, args[1], 12 << 20)) ||
      napi_create_string_utf8(env, "FlowLens", NAPI_AUTO_LENGTH, &name) != napi_ok ||
      napi_create_promise(env, &r->deferred, &promise) != napi_ok ||
      napi_create_async_work(env, NULL, name, execute, complete, r, &r->work) != napi_ok ||
      napi_queue_async_work(env, r->work) != napi_ok) {
    release_request(env, r);
    napi_throw_error(env, NULL, "无法创建内核任务，请检查参数或配置大小");
    return NULL;
  }
  return promise;
}

static napi_value init(napi_env env, napi_value exports) {
  napi_property_descriptor fn = {"invoke", NULL, invoke, NULL, NULL, NULL, napi_default, NULL};
  if (napi_define_properties(env, exports, 1, &fn) != napi_ok) return NULL;
  return exports;
}

static napi_module module = {
  .nm_version = 1,
  .nm_register_func = init,
  .nm_modname = "flowlens",
};

__attribute__((constructor)) static void register_flowlens(void) {
  napi_module_register(&module);
}
