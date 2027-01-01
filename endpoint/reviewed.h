#ifndef MCCLEAN_REVIEWED_H
#define MCCLEAN_REVIEWED_H

#include "policy.h"

// The sentinel keeps the default empty policy valid C. Add reviewed rows below it.
// Any change requires rebuilding, testing and re-signing the host.
static const mc_rule_t reviewed[] = {
    { MC_UNMATCHED, NULL },
};

#define MC_REVIEWED (reviewed + 1)
#define MC_REVIEWED_COUNT (sizeof(reviewed) / sizeof(reviewed[0]) - 1)

#endif
