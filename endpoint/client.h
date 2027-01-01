#ifndef MCCLEAN_ENDPOINT_CLIENT_H
#define MCCLEAN_ENDPOINT_CLIENT_H

#include "policy.h"
#include <EndpointSecurity/EndpointSecurity.h>

// One instance per host. Serialize control calls on the main queue.
typedef enum {
    MC_STARTED,
    MC_INVALID_LIST,
    MC_ALREADY_RUNNING,
    MC_CLOCK_UNAVAILABLE,
    MC_CREATION_FAILED,
    MC_SUBSCRIPTION_FAILED
} mc_start_result_t;

typedef struct {
    uint64_t events, allow_matches, block_matches, deny_responses, errors;
} mc_stats_t;

mc_start_result_t mc_endpoint_start(mc_mode_t mode, const mc_rule_t rules[], size_t count,
                                    es_new_client_result_t *reason);
mc_stats_t mc_stats(void);
bool mc_endpoint_stop(void);

#endif
