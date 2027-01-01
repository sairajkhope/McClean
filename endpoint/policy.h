#ifndef MCCLEAN_EXEC_POLICY_H
#define MCCLEAN_EXEC_POLICY_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { MC_ID_BYTES = 20, MC_MAX_REVIEWED = 64 };
typedef enum { MC_INVALID, MC_OBSERVE, MC_ENFORCE } mc_mode_t;
typedef enum { MC_UNMATCHED, MC_ALLOW, MC_BLOCK } mc_action_t;
typedef struct { mc_action_t action; const char *cdhash; } mc_rule_t;

typedef struct {
    mc_mode_t mode;
    size_t count;
    mc_action_t actions[MC_MAX_REVIEWED];
    uint8_t identities[MC_MAX_REVIEWED][MC_ID_BYTES];
} mc_policy_t;

mc_mode_t mc_mode(int argc, const char *const argv[]);
bool mc_compile(mc_policy_t *result, mc_mode_t mode, const mc_rule_t rules[], size_t count);
mc_action_t mc_match(const mc_policy_t *policy, const uint8_t *cdhash, bool platform,
                     bool endpoint_client);
bool mc_should_deny(mc_mode_t mode, mc_action_t match, uint64_t now, uint64_t deadline,
                    uint64_t reserve);

#endif
