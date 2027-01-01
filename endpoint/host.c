// Foreground-only developer tool. No daemon, installer, IPC or external policy.
#include "client.h"
#include "reviewed.h"
#include <Security/Security.h>
#include <dispatch/dispatch.h>
#include <inttypes.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

// Local preflight only. Apple independently enforces provisioning and TCC at runtime.
static bool approved_host(void) {
    SecCodeRef self = NULL;
    SecRequirementRef requirement = NULL;
    CFDictionaryRef info = NULL;
    bool valid = false;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &self) != errSecSuccess ||
        SecRequirementCreateWithString(CFSTR("anchor apple generic"), kSecCSDefaultFlags,
                                       &requirement) != errSecSuccess ||
        SecCodeCheckValidity(self, kSecCSDefaultFlags, requirement) != errSecSuccess ||
        SecCodeCopySigningInformation(self, kSecCSSigningInformation, &info) != errSecSuccess)
        goto done;

    CFDictionaryRef ent = CFDictionaryGetValue(info, kSecCodeInfoEntitlementsDict);
    CFNumberRef flags = CFDictionaryGetValue(info, kSecCodeInfoFlags);
    int bits = 0;
    valid = ent && flags && CFGetTypeID(ent) == CFDictionaryGetTypeID()
        && CFGetTypeID(flags) == CFNumberGetTypeID()
        && CFNumberGetValue(flags, kCFNumberIntType, &bits) && (bits & kSecCodeSignatureRuntime)
        && CFDictionaryGetValue(ent, CFSTR("com.apple.developer.endpoint-security.client")) == kCFBooleanTrue
        && CFDictionaryGetValue(ent, CFSTR("com.apple.security.get-task-allow")) != kCFBooleanTrue;
done:
    if (info) CFRelease(info);
    if (requirement) CFRelease(requirement);
    if (self) CFRelease(self);
    return valid;
}

static void report(void) {
    mc_stats_t stats = mc_stats();
    fprintf(stderr, "Events %" PRIu64 " | allow matches %" PRIu64 " | block matches %" PRIu64
            " | deny responses %" PRIu64 " | response errors %" PRIu64 "\n",
            stats.events, stats.allow_matches, stats.block_matches, stats.deny_responses, stats.errors);
}

static bool handle_signal(int number) {
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, number, 0,
                                                      dispatch_get_main_queue());
    if (!source || signal(number, SIG_IGN) == SIG_ERR) return false;
    dispatch_source_set_event_handler(source, ^{
        if (number == SIGINFO) {
            report();
            return;
        }
        bool stopped = mc_endpoint_stop();
        report();
        exit(stopped && !mc_stats().errors ? EXIT_SUCCESS : EXIT_FAILURE);
    });
    dispatch_resume(source); // Retained for the lifetime of this foreground process.
    return true;
}

static const char *failure(mc_start_result_t result, es_new_client_result_t reason) {
    if (result == MC_INVALID_LIST) return "Invalid reviewed policy or no block rule for enforcement.";
    if (result == MC_CLOCK_UNAVAILABLE) return "Mach timebase unavailable.";
    if (result == MC_SUBSCRIPTION_FAILED) return "Subscription failed.";
    if (result == MC_CREATION_FAILED) {
        switch (reason) {
            case ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED: return "Full Disk Access approval required.";
            case ES_NEW_CLIENT_RESULT_ERR_NOT_PRIVILEGED: return "Privileged host required.";
            case ES_NEW_CLIENT_RESULT_ERR_NOT_ENTITLED: return "Apple entitlement approval required.";
            case ES_NEW_CLIENT_RESULT_ERR_TOO_MANY_CLIENTS: return "Endpoint Security client limit reached.";
            default: break;
        }
    }
    return "Endpoint Security startup failed.";
}

int main(int argc, const char *argv[]) {
    mc_mode_t mode = mc_mode(argc, argv);
    if (mode == MC_INVALID) {
        fputs("Usage: LightningExecLab [--observe | --enforce]\n", stderr);
        return EXIT_FAILURE;
    }
    if (!isatty(STDIN_FILENO) || tcgetpgrp(STDIN_FILENO) != getpgrp() ||
        getuid() != 0 || geteuid() != 0 || !approved_host()) {
        fputs("Requires a foreground privileged terminal and an approved, hardened release signature.\n",
              stderr);
        return EXIT_FAILURE;
    }
    if (!handle_signal(SIGINT) || !handle_signal(SIGTERM) ||
        !handle_signal(SIGHUP) || !handle_signal(SIGTSTP) || !handle_signal(SIGINFO)) return EXIT_FAILURE;

    es_new_client_result_t reason = ES_NEW_CLIENT_RESULT_ERR_INTERNAL;
    mc_start_result_t result = mc_endpoint_start(mode, MC_REVIEWED, MC_REVIEWED_COUNT, &reason);
    if (result != MC_STARTED) {
        fprintf(stderr, "%s\n", failure(result, reason));
        return EXIT_FAILURE;
    }
    fprintf(stderr, "%s. Control-T reports counters. Control-C stops.\n",
            mode == MC_ENFORCE ? "Enforcing reviewed rules" : "Observing execution notices");
    dispatch_main();
}
