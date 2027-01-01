// Completely synthetic identifiers and clock ticks. No Endpoint Security dependency.
#include "reviewed.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static const char sample[] = "0102030405060708090A0B0C0D0E0F1011121314";
static const uint8_t identifier[MC_ID_BYTES] = {
    1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20
};

static bool matches(const mc_policy_t *policy, const uint8_t *cdhash) {
    return mc_match(policy, cdhash, false, false) == MC_BLOCK;
}

static void test_exact_match(void) {
    char mutable[sizeof(sample)];
    memcpy(mutable, sample, sizeof(sample));
    const mc_rule_t list[] = { {MC_BLOCK, mutable} };
    mc_policy_t policy;
    assert(mc_compile(&policy, MC_ENFORCE, list, 1));
    memset(mutable, 0, sizeof(mutable));
    assert(matches(&policy, identifier));
    for (size_t i = 0; i < MC_ID_BYTES; ++i) {
        uint8_t different[MC_ID_BYTES];
        memcpy(different, identifier, sizeof(different));
        different[i] ^= 1;
        assert(!matches(&policy, different));
    }

    assert(!matches(NULL, identifier));
    assert(!matches(&policy, NULL));
    assert(mc_match(&policy, identifier, true, false) == MC_UNMATCHED);
    assert(mc_match(&policy, identifier, false, true) == MC_UNMATCHED);
    policy.count = MC_MAX_REVIEWED + 1;
    assert(!matches(&policy, identifier));
    policy = (mc_policy_t){ .count = 1, .actions = { MC_BLOCK } };
    assert(!matches(&policy, (uint8_t[MC_ID_BYTES]){0}));
}

static void test_bad_list(void) {
    const char *bad[] = {
        NULL, "", "*", "0000000000000000000000000000000000000000",
        "0102030405060708090a0b0c0d0e0f1011121314", // equivalent to sample
        "0102030405060708090a0b0c0d0e0f101112131",
        "0102030405060708090a0b0c0d0e0f10111213142",
        "0102030405060708090a0b0c0d0e0f101112131*",
        " 102030405060708090a0b0c0d0e0f1011121314",
        "0102030405060708090a0b0c0d0e0f101112131g"
    };
    mc_policy_t policy;
    mc_rule_t list[] = { {MC_BLOCK, sample}, {MC_BLOCK, NULL} };
    assert(!mc_compile(NULL, MC_ENFORCE, list, 1));
    assert(!mc_compile(&policy, MC_ENFORCE, NULL, 1));
    assert(!mc_compile(&policy, MC_ENFORCE, list, 0));
    assert(!mc_compile(&policy, MC_ENFORCE, list, MC_MAX_REVIEWED + 1));
    for (size_t i = 0; i < sizeof(bad) / sizeof(*bad); ++i) {
        assert(mc_compile(&policy, MC_ENFORCE, list, 1));
        list[1].cdhash = bad[i];
        assert(!mc_compile(&policy, MC_ENFORCE, list, 2));
        assert(policy.count == 0);
        assert(!matches(&policy, identifier));
    }
}

static void test_full_list(void) {
    char text[MC_MAX_REVIEWED][2 * MC_ID_BYTES + 1];
    mc_rule_t list[MC_MAX_REVIEWED];
    for (unsigned i = 0; i < MC_MAX_REVIEWED; ++i) {
        snprintf(text[i], sizeof(text[i]), "%040x", i + 1);
        list[i] = (mc_rule_t){ MC_BLOCK, text[i] };
    }
    mc_policy_t policy;
    assert(mc_compile(&policy, MC_ENFORCE, list, MC_MAX_REVIEWED));
    uint8_t last[MC_ID_BYTES] = { [MC_ID_BYTES - 1] = MC_MAX_REVIEWED };
    assert(matches(&policy, last));
    assert(!matches(&policy, identifier));
}

static void test_modes(void) {
    mc_policy_t policy;
    assert(mc_mode(1, NULL) == MC_OBSERVE);
    const char *args[] = { "test", "--observe", "--enforce" };
    assert(mc_mode(2, args) == MC_OBSERVE);
    assert(mc_mode(3, args) == MC_INVALID);
    args[1] = "--enforce";
    assert(mc_mode(2, args) == MC_ENFORCE);
    args[1] = "--enforce-all";
    assert(mc_mode(2, args) == MC_INVALID);
    assert(mc_compile(&policy, MC_OBSERVE, NULL, 0));
    assert(!mc_compile(&policy, MC_ENFORCE, NULL, 0));
    assert(!mc_compile(&policy, MC_INVALID, NULL, 0));
    mc_rule_t mixed[] = {
        { MC_ALLOW, sample },
        { MC_BLOCK, "0403020105060708090a0b0c0d0e0f1011121314" }
    };
    assert(!mc_compile(&policy, MC_ENFORCE, mixed, 1));
    assert(mc_compile(&policy, MC_ENFORCE, mixed, 2));
    assert(mc_match(&policy, identifier, false, false) == MC_ALLOW);
    assert(!matches(&policy, identifier));
    assert(matches(&policy, policy.identities[1]));
    assert(mc_compile(&policy, MC_OBSERVE, mixed, 2));
    mc_action_t hit = mc_match(&policy, policy.identities[1], false, false);
    assert(hit == MC_BLOCK);
    assert(!mc_should_deny(policy.mode, hit, 10, 100, 5));
    mixed[1].cdhash = sample;
    assert(!mc_compile(&policy, MC_ENFORCE, mixed, 2));
    mixed[0].action = MC_UNMATCHED;
    assert(!mc_compile(&policy, MC_OBSERVE, mixed, 1));
}

static void test_authorization(void) {
    assert(!mc_should_deny(MC_INVALID, MC_BLOCK, 10, 100, 5));
    assert(!mc_should_deny(MC_ENFORCE, MC_UNMATCHED, 10, 100, 5));
    assert(!mc_should_deny(MC_ENFORCE, MC_ALLOW, 10, 100, 5));
    assert(!mc_should_deny(MC_ENFORCE, MC_BLOCK, 10, 100, 0));
    assert(!mc_should_deny(MC_ENFORCE, MC_BLOCK, 95, 100, 5));
    assert(!mc_should_deny(MC_ENFORCE, MC_BLOCK, 96, 100, 5));
    assert(!mc_should_deny(MC_ENFORCE, MC_BLOCK, 100, 100, 5));
    assert(!mc_should_deny(MC_ENFORCE, MC_BLOCK, UINT64_MAX, 100, 5));
    assert(mc_should_deny(MC_ENFORCE, MC_BLOCK, 94, 100, 5));
}

int main(void) {
    mc_policy_t reviewed_policy;
    assert(mc_compile(&reviewed_policy, MC_OBSERVE, MC_REVIEWED, MC_REVIEWED_COUNT));
    test_modes();
    test_authorization();
    test_exact_match();
    test_bad_list();
    test_full_list();
    puts("Synthetic execution policy tests passed.");
    return 0;
}
