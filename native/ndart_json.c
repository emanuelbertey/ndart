/*
 * ndart_json.c — EVENT message extraction with yyjson.
 *
 * This file is compiled ONLY in CI, together with
 * libsecp256k1 and yyjson, into the prebuilt native binary
 * that hook/build.dart downloads and sha256-verifies (see
 * native_binaries.yaml). It is never compiled on a user's
 * machine.
 *
 * ndart_parse_event_message(json, len, out, out_cap, out_len)
 * parses a Nostr client message and, when it is a clean
 * ["EVENT", { ... }] with exactly the NIP-01 field types,
 * writes the event fields packed little-endian into out:
 *
 *   str id, str pubkey, i64 created_at, i64 kind,
 *   u32 tag_count, per tag: u32 item_count, str items...,
 *   str content, str sig
 *   (str = u32 length + UTF-8 bytes, no terminator)
 *
 * Returns 1 on success, 0 when the message is anything
 * else (not EVENT, malformed, duplicate known keys, wrong
 * types, non-integer numbers, invalid UTF-8/escapes): the
 * Dart side then runs its original parse path, so every
 * rejection keeps its exact current reason. Returns -1
 * when out is too small; out_len holds the needed size.
 */
#include <stdint.h>
#include <string.h>

#include "yyjson.h"

#if defined(_WIN32)
#define NDART_EXPORT __declspec(dllexport)
#else
#define NDART_EXPORT __attribute__((visibility("default")))
#endif

typedef struct {
  uint8_t *buf;
  size_t cap;
  size_t len;
  int overflow;
} writer;

static void w_bytes(writer *w, const void *data, size_t n) {
  if (w->len + n > w->cap) {
    w->overflow = 1;
  } else if (!w->overflow) {
    memcpy(w->buf + w->len, data, n);
  }
  w->len += n;
}

static void w_u32(writer *w, uint32_t v) {
  uint8_t b[4] = {(uint8_t)v, (uint8_t)(v >> 8), (uint8_t)(v >> 16),
                  (uint8_t)(v >> 24)};
  w_bytes(w, b, 4);
}

static void w_i64(writer *w, int64_t v) {
  uint64_t u = (uint64_t)v;
  uint8_t b[8];
  for (int i = 0; i < 8; i++) b[i] = (uint8_t)(u >> (8 * i));
  w_bytes(w, b, 8);
}

static void w_str(writer *w, yyjson_val *val) {
  size_t n = yyjson_get_len(val);
  w_u32(w, (uint32_t)n);
  w_bytes(w, yyjson_get_str(val), n);
}

static int key_is(yyjson_val *key, const char *name) {
  size_t n = strlen(name);
  return yyjson_get_len(key) == n &&
         memcmp(yyjson_get_str(key), name, n) == 0;
}

NDART_EXPORT int ndart_parse_event_message(const char *json, size_t len,
                                           uint8_t *out, size_t out_cap,
                                           size_t *out_len) {
  yyjson_doc *doc = yyjson_read(json, len, 0);
  if (!doc) return 0;
  int ret = 0;
  yyjson_val *root = yyjson_doc_get_root(doc);
  yyjson_val *id = NULL, *pubkey = NULL, *created = NULL, *kind = NULL;
  yyjson_val *tags = NULL, *content = NULL, *sig = NULL;

  if (!yyjson_is_arr(root) || yyjson_arr_size(root) < 2) goto done;
  yyjson_val *type = yyjson_arr_get(root, 0);
  if (!yyjson_is_str(type) || !key_is(type, "EVENT")) goto done;
  yyjson_val *event = yyjson_arr_get(root, 1);
  if (!yyjson_is_obj(event)) goto done;

  size_t idx, max;
  yyjson_val *key, *val;
  yyjson_obj_foreach(event, idx, max, key, val) {
    yyjson_val **slot = NULL;
    if (key_is(key, "id")) slot = &id;
    else if (key_is(key, "pubkey")) slot = &pubkey;
    else if (key_is(key, "created_at")) slot = &created;
    else if (key_is(key, "kind")) slot = &kind;
    else if (key_is(key, "tags")) slot = &tags;
    else if (key_is(key, "content")) slot = &content;
    else if (key_is(key, "sig")) slot = &sig;
    if (slot) {
      if (*slot) goto done; /* duplicate known key: Dart decides */
      *slot = val;
    }
  }
  if (!id || !pubkey || !created || !kind || !tags || !content || !sig)
    goto done;
  if (!yyjson_is_str(id) || !yyjson_is_str(pubkey) ||
      !yyjson_is_str(content) || !yyjson_is_str(sig))
    goto done;
  if (!yyjson_is_int(created) || !yyjson_is_int(kind)) goto done;
  if ((yyjson_is_uint(created) &&
       yyjson_get_uint(created) > (uint64_t)INT64_MAX) ||
      (yyjson_is_uint(kind) &&
       yyjson_get_uint(kind) > (uint64_t)INT64_MAX))
    goto done;
  if (!yyjson_is_arr(tags)) goto done;
  size_t t, tmax;
  yyjson_val *tag;
  yyjson_arr_foreach(tags, t, tmax, tag) {
    if (!yyjson_is_arr(tag)) goto done;
    size_t i, imax;
    yyjson_val *item;
    yyjson_arr_foreach(tag, i, imax, item) {
      if (!yyjson_is_str(item)) goto done;
    }
  }

  writer w = {out, out_cap, 0, 0};
  w_str(&w, id);
  w_str(&w, pubkey);
  w_i64(&w, yyjson_get_sint(created));
  w_i64(&w, yyjson_get_sint(kind));
  w_u32(&w, (uint32_t)yyjson_arr_size(tags));
  yyjson_arr_foreach(tags, t, tmax, tag) {
    w_u32(&w, (uint32_t)yyjson_arr_size(tag));
    size_t i, imax;
    yyjson_val *item;
    yyjson_arr_foreach(tag, i, imax, item) w_str(&w, item);
  }
  w_str(&w, content);
  w_str(&w, sig);
  *out_len = w.len;
  ret = w.overflow ? -1 : 1;

done:
  yyjson_doc_free(doc);
  return ret;
}
