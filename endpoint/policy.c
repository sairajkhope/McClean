#include "policy.h"
#include <string.h>

static int nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static bool parse(uint8_t *dest, const char *text) {
    if (!text) return false;
    unsigned nonzero = 0;
    for (size_t i = 0; i < MC_ID_BYTES; ++i) {
        int upper = nibble(*text++);
        if (upper < 0) return false;
        int lower = nibble(*text++);
        if (lower < 0) return false;
        dest[i] = (uint8_t)((upper << 4) | lower);
        nonzero |= dest[i];
    }
    return nonzero != 0 && *text == '\0';
}

mc_mode_t mc_mode(int argc, const char *const argv[]) {
    if (argc == 1) return MC_OBSERVE;
    if (argc != 2 || !argv || !argv[1]) return MC_INVALID;
    if (!strcmp(argv[1], "--observe")) return MC_OBSERVE;
    if (!strcmp(argv[1], "--enforce")) return MC_ENFORCE;
    return MC_INVALID;
}

// Parse before subscribing. Any invalid or conflicting entry rejects the entire list.
bool mc_compile(mc_policy_t *result, mc_mode_t mode, const mc_rule_t rules[], size_t count) {
    if (!result) return false;
    *result = (mc_policy_t){0};
    if ((mode != MC_OBSERVE && mode != MC_ENFORCE) || (!rules && count)
        || count > MC_MAX_REVIEWED) return false;
    mc_policy_t pending = { .mode = mode, .count = count };
    bool has_block = false;
    for (size_t i = 0; i < count; ++i) {
        if (rules[i].action != MC_ALLOW && rules[i].action != MC_BLOCK) return false;
        if (!parse(pending.identities[i], rules[i].cdhash)) return false;
        for (size_t j = 0; j < i; ++j) {
            if (!memcmp(pending.identities[i], pending.identities[j], MC_ID_BYTES)) return false;
        }
        pending.actions[i] = rules[i].action;
        has_block |= rules[i].action == MC_BLOCK;
    }
    if (mode == MC_ENFORCE && !has_block) return false;
    *result = pending;
    return true;
}

mc_action_t mc_match(const mc_policy_t *policy, const uint8_t *cdhash, bool platform,
                     bool endpoint_client) {
    if (!policy || !cdhash || platform || endpoint_client || policy->count > MC_MAX_REVIEWED)
        return MC_UNMATCHED;
    static const uint8_t absent[MC_ID_BYTES] = {0};
    if (!memcmp(cdhash, absent, MC_ID_BYTES)) return MC_UNMATCHED;
    for (size_t i = 0; i < policy->count; ++i) {
        if (!memcmp(cdhash, policy->identities[i], MC_ID_BYTES)) return policy->actions[i];
    }
    return MC_UNMATCHED;
}

bool mc_should_deny(mc_mode_t mode, mc_action_t match, uint64_t now, uint64_t deadline,
                    uint64_t reserve) {
    return mode == MC_ENFORCE && match == MC_BLOCK && reserve && now < deadline
        && deadline - now > reserve;
}
