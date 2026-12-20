// profile 登记表与查找，接口见 profile.h

#include <string.h>

#include "common.h"
#include "profile.h"
#include "profiles/all.h"

const profile_list_t MEMPIN_PROFILES = ARRAY_VIEW_OF(const profile_t *const,
    &profile_genshin_fps,
    &profile_planet_fps,
);

const profile_t *profile_find(const char *name) {
    if (name == nullptr) return nullptr;
    for (size_t i = 0; i < MEMPIN_PROFILES.count; ++i) {
        const profile_t *profile = MEMPIN_PROFILES.items[i];
        if (strcmp(profile->name, name) == 0) return profile;
    }
    return nullptr;
}

const strategy_t *profile_strategy(const profile_t *profile, const char *id) {
    for (size_t i = 0; i < profile->strategies.count; ++i) {
        const strategy_t *strategy = profile->strategies.items[i];
        if (strcmp(strategy->id, id) == 0) return strategy;
    }
    return nullptr;
}
