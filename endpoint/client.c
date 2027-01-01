#include "client.h"
#include <mach/mach_time.h>
#include <sched.h>
#include <stdatomic.h>

_Static_assert(sizeof(es_cdhash_t) == MC_ID_BYTES, "Review SDK CDHash representation");
_Static_assert(ATOMIC_INT_LOCK_FREE == 2 && ATOMIC_POINTER_LOCK_FREE == 2
               && ATOMIC_LLONG_LOCK_FREE == 2, "Authorization must never wait on a lock");

static _Atomic(es_client_t *) active;
static atomic_uint responding;
static atomic_ullong events, allow_matches, block_matches, deny_responses, errors;

mc_stats_t mc_stats(void) {
    return (mc_stats_t){ events, allow_matches, block_matches, deny_responses, errors };
}

// Only the control thread ever waits. Keep teardown separate from response calls.
static bool disconnect(es_client_t *client) {
    atomic_store(&active, NULL);
    while (atomic_load(&responding)) sched_yield();
    return es_delete_client(client) == ES_RETURN_SUCCESS;
}

bool mc_endpoint_stop(void) {
    es_client_t *client = atomic_load(&active);
    if (!client) return true;
    bool unsubscribed = es_unsubscribe_all(client) == ES_RETURN_SUCCESS;
    return disconnect(client) && unsubscribed;
}

mc_start_result_t mc_endpoint_start(mc_mode_t mode, const mc_rule_t rules[], size_t count,
                                    es_new_client_result_t *reason) {
    if (atomic_load(&active)) return MC_ALREADY_RUNNING;
    mc_policy_t policy;
    if (!mc_compile(&policy, mode, rules, count)) return MC_INVALID_LIST;

    mach_timebase_info_data_t base;
    if (mach_timebase_info(&base) != KERN_SUCCESS || !base.numer || !base.denom)
        return MC_CLOCK_UNAVAILABLE;
    // Round a five-millisecond response margin up to a whole number of Mach ticks.
    const uint64_t reserve = (5000000ULL * base.denom + base.numer - 1) / base.numer;
    const bool authorize = mode == MC_ENFORCE;
    const es_event_type_t event = authorize ? ES_EVENT_TYPE_AUTH_EXEC : ES_EVENT_TYPE_NOTIFY_EXEC;
    es_client_t *client = NULL;
    // The block copies the immutable policy. No references to caller-owned storage.
    es_new_client_result_t status = es_new_client(&client, ^(es_client_t *sender,
                                                            const es_message_t *message) {
        if (message->event_type != event || message->action_type !=
            (authorize ? ES_ACTION_TYPE_AUTH : ES_ACTION_TYPE_NOTIFY)) return;
        atomic_fetch_add(&responding, 1);
        if (atomic_load(&active) == sender) {
            const es_process_t *target = message->event.exec.target;
            mc_action_t match = mc_match(&policy, target->cdhash, target->is_platform_binary,
                                         target->is_es_client);
            if (authorize) {
                // Check remaining time only after the bounded lookup, just before replying.
                bool deny = mc_should_deny(policy.mode, match, mach_absolute_time(),
                                           message->deadline, reserve);
                es_auth_result_t result = deny ? ES_AUTH_RESULT_DENY : ES_AUTH_RESULT_ALLOW;
                if (es_respond_auth_result(sender, message, result, false) != ES_RESPOND_RESULT_SUCCESS)
                    atomic_fetch_add_explicit(&errors, 1, memory_order_relaxed);
                else if (deny) atomic_fetch_add_explicit(&deny_responses, 1, memory_order_relaxed);
            }
            atomic_fetch_add_explicit(&events, 1, memory_order_relaxed);
            if (match == MC_ALLOW) atomic_fetch_add_explicit(&allow_matches, 1, memory_order_relaxed);
            if (match == MC_BLOCK) atomic_fetch_add_explicit(&block_matches, 1, memory_order_relaxed);
        }
        atomic_fetch_sub(&responding, 1);
    });
    if (status != ES_NEW_CLIENT_RESULT_SUCCESS) {
        if (reason) *reason = status;
        return MC_CREATION_FAILED;
    }
    events = allow_matches = block_matches = deny_responses = errors = 0;
    atomic_store(&active, client);
    if (es_subscribe(client, &event, 1) != ES_RETURN_SUCCESS) {
        disconnect(client);
        return MC_SUBSCRIPTION_FAILED;
    }
    return MC_STARTED;
}
