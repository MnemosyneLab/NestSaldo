#ifndef NESTWORTH_PREFERENCES_H
#define NESTWORTH_PREFERENCES_H
#include "NestworthBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Preferences never include the stored provider credential. Saves accept only
 * the editable fields so concurrent sidebar edits survive a form submission. */
int32_t nw_preferences(uint64_t session, nw_text system_locale, nw_buffer *response);
int32_t nw_preferences_save(uint64_t session, nw_text system_locale, nw_text changes, nw_buffer *response);
int32_t nw_preferences_reset(uint64_t session, nw_text system_locale, nw_buffer *response);
int32_t nw_preferences_set_key(uint64_t session, nw_text key, nw_buffer *response);
int32_t nw_preferences_remove_key(uint64_t session, nw_buffer *response);
#ifdef __cplusplus
}
#endif
#endif
