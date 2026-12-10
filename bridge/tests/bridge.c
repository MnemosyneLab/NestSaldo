#include "NestSaldoBridge.h"

#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static nestsaldo_text text(const char *value) {
    return (nestsaldo_text){(const uint8_t *)value, strlen(value)};
}

static void release(nestsaldo_buffer *buffer) {
    nestsaldo_release(buffer);
    assert(buffer->data == NULL && buffer->length == 0);
    nestsaldo_release(buffer);
}

static void expect_error(int32_t status, nestsaldo_buffer *buffer, const char *code) {
    char expected[120];
    assert(status == NESTSALDO_ERROR);
    snprintf(expected, sizeof expected, "\"code\":\"%s\"", code);
    assert(buffer->data && buffer->length);
    assert(memmem(buffer->data, buffer->length, expected, strlen(expected)));
    assert(!memmem(buffer->data, buffer->length, "/private/", strlen("/private/")));
    release(buffer);
}

static void print_json(nestsaldo_buffer *buffer) {
    assert(buffer->data && buffer->length);
    assert(fwrite(buffer->data, 1, buffer->length, stdout) == buffer->length);
    putchar('\n');
    release(buffer);
}

static void *read_while_closing(void *argument) {
    const uint64_t handle = *(const uint64_t *)argument;
    for (int attempt = 0; attempt < 8; attempt++) {
        nestsaldo_buffer response = {0};
        int32_t status = nestsaldo_overview(handle, &response);
        if (status == NESTSALDO_ERROR) {
            expect_error(status, &response, "session_closed");
        } else {
            assert(status == NESTSALDO_OK && response.length > 0);
            release(&response);
        }
    }
    return NULL;
}

static int check_asset_charts(char **argv) {
    uint64_t handle = 0;
    nestsaldo_buffer response = {0};
    assert(nestsaldo_open_management(NESTSALDO_ABI_VERSION, text(argv[1]), text(argv[2]), &handle, &response) == NESTSALDO_OK);
    release(&response);

    assert(nestsaldo_account_detail(handle, text(argv[3]), &response) == NESTSALDO_OK);
    print_json(&response);

    char day_request[100];
    int day_size = snprintf(day_request, sizeof day_request, "{\"date\":\"%s\",\"compareTo\":\"%s\"}", argv[4], argv[5]);
    assert(day_size > 0 && (size_t)day_size < sizeof day_request);
    assert(nestsaldo_wealth_history_overview(handle, text(day_request), &response) == NESTSALDO_OK);
    print_json(&response);

    char range_request[160];
    int range_size = snprintf(range_request, sizeof range_request,
        "{\"query\":{\"from\":\"%s\",\"to\":\"%s\",\"includeCash\":true},\"granularity\":\"day\"}", argv[5], argv[4]);
    assert(range_size > 0 && (size_t)range_size < sizeof range_request);
    assert(nestsaldo_asset_changes_structure(handle, text(range_request), &response) == NESTSALDO_OK);
    print_json(&response);
    int32_t status = nestsaldo_asset_changes_structure(handle, text("{\"granularity\":\"quarter\"}"), &response);
    expect_error(status, &response, "validation");

    assert(nestsaldo_close(handle, &response) == NESTSALDO_OK);
    release(&response);
    return 0;
}

static int check_onboarding(char **argv) {
    const nestsaldo_text database = text(argv[2]);
    const nestsaldo_text preferences = text(argv[3]);
    uint64_t handle = 0;
    nestsaldo_buffer response = {0};
    assert(nestsaldo_open_startup(NESTSALDO_ABI_VERSION, database, preferences, text("UTC"), &handle, &response) == NESTSALDO_OK);
    print_json(&response);

    const char *valid = strcmp(argv[1], "--onboarding-dated") == 0
        ? "{\"householdName\":\"Synthetic Household\",\"baseCurrency\":\"CNY\",\"memberNames\":[\"Owner\"],\"historyStartDate\":\"2020-01-02\"}"
        : "{\"householdName\":\"Synthetic Household\",\"baseCurrency\":\"CNY\",\"memberNames\":[\"Owner\"]}";
    const char *typo = "{\"householdName\":\"Synthetic Household\",\"baseCurrency\":\"CNY\",\"memberNames\":[\"Owner\"],\"historyStartDat\":\"2020-01-02\"}";
    expect_error(nestsaldo_overview(handle, &response), &response, "onboarding_required");
    expect_error(nestsaldo_account_options(handle, &response), &response, "onboarding_required");
    expect_error(nestsaldo_complete_onboarding(handle, text(typo), &response), &response, "validation");
    assert(nestsaldo_complete_onboarding(handle, text(valid), &response) == NESTSALDO_OK);
    release(&response);
    expect_error(nestsaldo_overview(handle, &response), &response, "restart_required");
    expect_error(nestsaldo_account_options(handle, &response), &response, "restart_required");
    expect_error(nestsaldo_complete_onboarding(handle, text(valid), &response), &response, "restart_required");
    assert(nestsaldo_close(handle, &response) == NESTSALDO_OK);
    release(&response);
    expect_error(nestsaldo_overview(handle, &response), &response, "session_closed");
    expect_error(nestsaldo_account_options(handle, &response), &response, "session_closed");
    expect_error(nestsaldo_complete_onboarding(handle, text(valid), &response), &response, "session_closed");
    assert(nestsaldo_open_startup(NESTSALDO_ABI_VERSION, database, preferences, text("UTC"), &handle, &response) == NESTSALDO_OK);
    release(&response);
    assert(nestsaldo_overview(handle, &response) == NESTSALDO_OK);
    release(&response);
    assert(nestsaldo_close(handle, &response) == NESTSALDO_OK);
    release(&response);
    return 0;
}

static int check_grouped_accounts(char **argv) {
    uint64_t handle = 0;
    nestsaldo_buffer response = {0};
    assert(nestsaldo_open_management(NESTSALDO_ABI_VERSION, text(argv[2]), text(argv[3]), &handle, &response) == NESTSALDO_OK);
    release(&response);
    const size_t limit = 1 << 20;
    uint8_t *request = malloc(limit);
    assert(request);
    const size_t length = fread(request, 1, limit, stdin);
    assert(feof(stdin) && !ferror(stdin));
    assert(nestsaldo_accounts_grouped(handle, (nestsaldo_text){request, length}, &response) == NESTSALDO_OK);
    free(request);
    print_json(&response);
    assert(nestsaldo_close(handle, &response) == NESTSALDO_OK);
    release(&response);
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 6) return check_asset_charts(argv);
    if (argc == 4 && strcmp(argv[1], "--grouped-accounts") == 0) return check_grouped_accounts(argv);
    if (argc == 4 && (strcmp(argv[1], "--onboarding-default") == 0 || strcmp(argv[1], "--onboarding-dated") == 0)) {
        return check_onboarding(argv);
    }
    if (argc == 4 && (strcmp(argv[1], "--readonly-overview") == 0 || strcmp(argv[1], "--management-overview") == 0)) {
        uint64_t handle = 0;
        nestsaldo_buffer response = {0};
        int32_t (*open_session)(uint32_t, nestsaldo_text, nestsaldo_text, uint64_t *, nestsaldo_buffer *) =
            strcmp(argv[1], "--readonly-overview") == 0 ? nestsaldo_open : nestsaldo_open_management;
        assert(open_session(NESTSALDO_ABI_VERSION, text(argv[2]), text(argv[3]), &handle, &response) == NESTSALDO_OK);
        release(&response);
        assert(nestsaldo_overview(handle, &response) == NESTSALDO_OK);
        print_json(&response);
        assert(nestsaldo_close(handle, &response) == NESTSALDO_OK);
        release(&response);
        return 0;
    }
    assert(argc == 3);
    assert(nestsaldo_abi_version() == NESTSALDO_ABI_VERSION);
    nestsaldo_text database = text(argv[1]);
    nestsaldo_text settings = text(argv[2]);
    nestsaldo_buffer response = {0};
    uint64_t handle = 17;

    int32_t status = nestsaldo_open(NESTSALDO_ABI_VERSION + 1, database, settings, &handle, &response);
    assert(handle == 0);
    expect_error(status, &response, "unsupported_abi");

    const char *missing = "/dev/null/nestsaldo-test-missing";
    status = nestsaldo_open(NESTSALDO_ABI_VERSION, text(missing), settings, &handle, &response);
    assert(handle == 0);
    expect_error(status, &response, "ledger_unavailable");
    status = nestsaldo_open(NESTSALDO_ABI_VERSION, database, text(missing), &handle, &response);
    assert(handle == 0);
    expect_error(status, &response, "preferences_unavailable");
    assert(nestsaldo_open(NESTSALDO_ABI_VERSION, database, settings, &handle, NULL) == NESTSALDO_NO_RESPONSE);
    assert(handle == 0);

    assert(nestsaldo_open(NESTSALDO_ABI_VERSION, database, settings, &handle, &response) == NESTSALDO_OK);
    assert(handle && response.data == NULL && response.length == 0);
    assert(nestsaldo_overview(handle, &response) == NESTSALDO_OK);
    assert(nestsaldo_overview(handle, &response) == NESTSALDO_NO_RESPONSE);  // caller still owns first result
    print_json(&response);
    assert(nestsaldo_net_worth_trend(handle, text("30d"), &response) == NESTSALDO_OK);
    print_json(&response);
    status = nestsaldo_net_worth_trend(handle, text("invalid range"), &response);
    expect_error(status, &response, "validation");

    pthread_t first, second;
    assert(pthread_create(&first, NULL, read_while_closing, &handle) == 0);
    assert(pthread_create(&second, NULL, read_while_closing, &handle) == 0);
    assert(nestsaldo_close(handle, &response) == NESTSALDO_OK);
    assert(pthread_join(first, NULL) == 0);
    assert(pthread_join(second, NULL) == 0);
    assert(nestsaldo_close(handle, &response) == NESTSALDO_OK);
    status = nestsaldo_overview(handle, &response);
    expect_error(status, &response, "session_closed");
    return 0;
}
