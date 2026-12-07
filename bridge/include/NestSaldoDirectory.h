#ifndef NESTSALDO_DIRECTORY_H
#define NESTSALDO_DIRECTORY_H

#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

#define NESTSALDO_DIRECTORY_MEMBER 1
#define NESTSALDO_DIRECTORY_INSTITUTION 2
#define NESTSALDO_DIRECTORY_GROUP 3

/* These calls require a management session. Include-archived and archived
 * accept 0 or 1. All returned buffers follow the nestsaldo_release contract. */
int32_t nestsaldo_directory_list(uint64_t session, uint8_t kind, uint8_t include_archived, nestsaldo_buffer *response);
int32_t nestsaldo_directory_accounts(uint64_t session, nestsaldo_text institution_id, nestsaldo_buffer *response);
int32_t nestsaldo_directory_create(uint64_t session, uint8_t kind, nestsaldo_text name, nestsaldo_text icon_key,
                            nestsaldo_text institution_type, nestsaldo_buffer *response);
int32_t nestsaldo_directory_edit(uint64_t session, uint8_t kind, nestsaldo_text id, nestsaldo_text name, nestsaldo_text icon_key,
                          nestsaldo_buffer *response);
int32_t nestsaldo_directory_set_archived(uint64_t session, uint8_t kind, nestsaldo_text id, uint8_t archived,
                                  nestsaldo_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
