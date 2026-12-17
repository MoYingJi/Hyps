// profile 登记表与查找，接口见 profile.h

#include <string.h>

#include "profile.h"
#include "profiles/all.h"

const profile_t *const MEMPIN_PROFILES[] = {  // NOLINT(cppcoreguidelines-interfaces-global-init)
    &profile_genshin_fps,
    &profile_planet_fps,
    nullptr,
};

const profile_t *profile_find(const char *name) {
    if (name == nullptr) return nullptr;
    for (size_t i = 0; MEMPIN_PROFILES[i] != nullptr; ++i) {
        if (strcmp(MEMPIN_PROFILES[i]->name, name) == 0) return MEMPIN_PROFILES[i];
    }
    return nullptr;
}

const strategy_t *profile_strategy(const profile_t *profile, const char *id) {
    for (size_t i = 0; i < profile->strategy_count; ++i) {
        if (strcmp(profile->strategies[i].id, id) == 0) return &profile->strategies[i];
    }
    return nullptr;
}
