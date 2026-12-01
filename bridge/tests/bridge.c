#include "NestworthBridge.h"

#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>

static nw_text text(const char *value) {
    return (nw_text){(const uint8_t *)value, strlen(value)};
}

static void release(nw_buffer *buffer) {
    nw_release(buffer);
    assert(buffer->data == NULL && buffer->length == 0);
    nw_release(buffer);
}

static void expect_error(int32_t status, nw_buffer *buffer, const char *code) {
    char expected[120];
    assert(status == NW_ERROR);
    snprintf(expected, sizeof expected, "\"code\":\"%s\"", code);
    assert(buffer->data && buffer->length);
    assert(memmem(buffer->data, buffer->length, expected, strlen(expected)));
    assert(!memmem(buffer->data, buffer->length, "/private/", strlen("/private/")));
    release(buffer);
}

static void print_json(nw_buffer *buffer) {
    assert(buffer->data && buffer->length);
    assert(fwrite(buffer->data, 1, buffer->length, stdout) == buffer->length);
    putchar('\n');
    release(buffer);
}

static void *read_while_closing(void *argument) {
    const uint64_t handle = *(const uint64_t *)argument;
    for (int attempt = 0; attempt < 8; attempt++) {
        nw_buffer response = {0};
        int32_t status = nw_overview(handle, &response);
        if (status == NW_ERROR) {
            expect_error(status, &response, "session_closed");
        } else {
            assert(status == NW_OK && response.length > 0);
            release(&response);
        }
    }
    return NULL;
}

int main(int argc, char **argv) {
    assert(argc == 3);
    assert(nw_abi_version() == NW_ABI_VERSION);
    nw_text database = text(argv[1]);
    nw_text settings = text(argv[2]);
    nw_buffer response = {0};
    uint64_t handle = 17;

    int32_t status = nw_open(NW_ABI_VERSION + 1, database, settings, &handle, &response);
    assert(handle == 0);
    expect_error(status, &response, "unsupported_abi");

    const char *missing = "/dev/null/nestworth-test-missing";
    status = nw_open(NW_ABI_VERSION, text(missing), settings, &handle, &response);
    assert(handle == 0);
    expect_error(status, &response, "ledger_unavailable");
    status = nw_open(NW_ABI_VERSION, database, text(missing), &handle, &response);
    assert(handle == 0);
    expect_error(status, &response, "preferences_unavailable");
    assert(nw_open(NW_ABI_VERSION, database, settings, &handle, NULL) == NW_NO_RESPONSE);
    assert(handle == 0);

    assert(nw_open(NW_ABI_VERSION, database, settings, &handle, &response) == NW_OK);
    assert(handle && response.data == NULL && response.length == 0);
    assert(nw_overview(handle, &response) == NW_OK);
    assert(nw_overview(handle, &response) == NW_NO_RESPONSE);  // caller still owns first result
    print_json(&response);
    assert(nw_net_worth_trend(handle, text("30d"), &response) == NW_OK);
    print_json(&response);
    status = nw_net_worth_trend(handle, text("invalid range"), &response);
    expect_error(status, &response, "validation");

    pthread_t first, second;
    assert(pthread_create(&first, NULL, read_while_closing, &handle) == 0);
    assert(pthread_create(&second, NULL, read_while_closing, &handle) == 0);
    assert(nw_close(handle, &response) == NW_OK);
    assert(pthread_join(first, NULL) == 0);
    assert(pthread_join(second, NULL) == 0);
    assert(nw_close(handle, &response) == NW_OK);
    status = nw_overview(handle, &response);
    expect_error(status, &response, "session_closed");
    return 0;
}
