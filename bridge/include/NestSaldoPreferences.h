#ifndef NESTSALDO_PREFERENCES_H
#define NESTSALDO_PREFERENCES_H
#include "NestSaldoBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Preferences never include the stored provider credential. Saves accept only
 * the editable fields so concurrent sidebar edits survive a form submission. */
int32_t nestsaldo_preferences(uint64_t session, nestsaldo_text system_locale, nestsaldo_buffer *response);
int32_t nestsaldo_preferences_save(uint64_t session, nestsaldo_text system_locale, nestsaldo_text changes, nestsaldo_buffer *response);
int32_t nestsaldo_preferences_reset(uint64_t session, nestsaldo_text system_locale, nestsaldo_buffer *response);
int32_t nestsaldo_preferences_set_key(uint64_t session, nestsaldo_text key, nestsaldo_buffer *response);
int32_t nestsaldo_preferences_remove_key(uint64_t session, nestsaldo_buffer *response);
#ifdef __cplusplus
}
#endif
#endif
