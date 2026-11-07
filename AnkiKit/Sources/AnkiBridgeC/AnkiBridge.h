// Copyright: Ankitects Pty Ltd and contributors; AnkiDroid contributors
// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// C interface to Anki's Rust backend. See rslib-bridge/src/lib.rs.
// All messages are protobuf-encoded; see anki/proto/anki/*.proto.

#ifndef ANKI_BRIDGE_H
#define ANKI_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ANKI_OK 0
#define ANKI_ERR 1

typedef struct AnkiBackendHandle AnkiBackendHandle;

/// Create a backend from an encoded anki.backend.BackendInit message.
/// On ANKI_ERR, *out holds an encoded anki.backend.BackendError.
int32_t anki_open_backend(const uint8_t *init, size_t init_len,
                          AnkiBackendHandle **backend_out,
                          uint8_t **out, size_t *out_len);

void anki_close_backend(AnkiBackendHandle *backend);

/// Run a backend RPC. On ANKI_OK *out holds the encoded response; on ANKI_ERR
/// it holds an encoded anki.backend.BackendError. Free *out with
/// anki_free_buffer. Thread-safe.
int32_t anki_run_method(const AnkiBackendHandle *backend, uint32_t service,
                        uint32_t method, const uint8_t *input,
                        size_t input_len, uint8_t **out, size_t *out_len);

void anki_free_buffer(uint8_t *buf, size_t len);

#ifdef __cplusplus
}
#endif

#endif
