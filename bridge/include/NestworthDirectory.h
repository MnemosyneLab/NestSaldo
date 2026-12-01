#ifndef NESTWORTH_DIRECTORY_H
#define NESTWORTH_DIRECTORY_H

#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

#define NW_DIRECTORY_MEMBER 1
#define NW_DIRECTORY_INSTITUTION 2
#define NW_DIRECTORY_GROUP 3

/* These calls require a management session. Include-archived and archived
 * accept 0 or 1. All returned buffers follow the nw_release contract. */
int32_t nw_directory_list(uint64_t session, uint8_t kind, uint8_t include_archived, nw_buffer *response);
int32_t nw_directory_accounts(uint64_t session, nw_text institution_id, nw_buffer *response);
int32_t nw_directory_create(uint64_t session, uint8_t kind, nw_text name, nw_text icon_key,
                            nw_text institution_type, nw_buffer *response);
int32_t nw_directory_edit(uint64_t session, uint8_t kind, nw_text id, nw_text name, nw_text icon_key,
                          nw_buffer *response);
int32_t nw_directory_set_archived(uint64_t session, uint8_t kind, nw_text id, uint8_t archived,
                                  nw_buffer *response);

#ifdef __cplusplus
}
#endif
#endif
