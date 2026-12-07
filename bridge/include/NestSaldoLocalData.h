#ifndef NESTSALDO_LOCAL_DATA_H
#define NESTSALDO_LOCAL_DATA_H

#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

int32_t nestsaldo_local_backup_status(uint64_t session, nestsaldo_buffer *response);
/* First pass confirmed_replace=0. An existing regular file returns cancelled
 * and its filename. Only an explicit replacement confirmation may resubmit
 * the same path with 1. Its identity is checked against that first selection. */
int32_t nestsaldo_local_create_backup(uint64_t session, nestsaldo_text selected_path, uint8_t confirmed_replace, nestsaldo_buffer *response);
int32_t nestsaldo_local_inspect_backup(uint64_t session, nestsaldo_text selected_path, nestsaldo_buffer *response);
int32_t nestsaldo_local_discard_preview(uint64_t session, nestsaldo_text token, nestsaldo_buffer *response);
/* If shutdown became mandatory during installation, the JSON result carries
 * restartRequired even for a failed install, together with its domain error code. */
int32_t nestsaldo_local_confirm_restore(uint64_t session, nestsaldo_text token, nestsaldo_text confirmation,
                                 uint8_t acknowledged, uint8_t chrome, uint8_t format, nestsaldo_buffer *response);
int32_t nestsaldo_local_rebuild(uint64_t session, nestsaldo_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
