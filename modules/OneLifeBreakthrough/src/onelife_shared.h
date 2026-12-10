#pragma once

#include <cstddef>
#include <cstdint>

static constexpr uint32_t OL_MAGIC = 0x4F4C4231u; // 'OLB1'
static constexpr uint32_t OL_VERSION = 2u;
static constexpr uint32_t OL_MAX_BOTS = 254u;

enum OneLifeUnitState : uint8_t {
    OL_STATE_WAIT_DEPLOY = 0,
    OL_STATE_ALIVE       = 1,
    OL_STATE_PERMADEAD   = 2,
};

struct alignas(8) OneLifeSharedState {
    uint32_t magic;               // +0x00
    uint32_t version;             // +0x04
    int32_t  enable;              // +0x08 (0/1)
    int32_t  force_reset_req;     // +0x0C (set to 1 to force sector reset)
    volatile long active_calls;   // +0x10 (atomic refcount for safe rollback)
    int32_t  mode_active;         // +0x14 (1 when enable && game_mode == 2)

    int32_t  game_mode;           // +0x18 (bf1bot + 0x7EDFF8, 2 = Breakthrough0)
    int32_t  sector_number;       // +0x1C (starts at 1 per round)
    int32_t  human_team;          // +0x20 (1 or 2)
    int32_t  human_state;         // +0x24 (OneLifeUnitState)

    uint32_t att_alive;           // +0x28
    uint32_t att_wait;            // +0x2C
    uint32_t att_permadead;       // +0x30
    uint32_t def_alive;           // +0x34
    uint32_t def_wait;            // +0x38
    uint32_t def_permadead;       // +0x3C

    int32_t  attacker_tickets;    // +0x40 (from ServerTicketCounterEntity + 0x94)
    uint32_t round_end_triggered; // +0x44
    uint64_t tick_count;          // +0x48
    uint64_t foot_spawns_blocked; // +0x50
    uint64_t veh_spawns_blocked;  // +0x58
    uint64_t sector_resets;       // +0x60
    uint64_t defeat_triggers;     // +0x68

    uint32_t bot_count;           // +0x70
    uint32_t respawn_unlocked;    // +0x74 (1 once alive < opening_players / 2 in current sector)
    uint64_t last_world;          // +0x78
    uint32_t last_gen;            // +0x80
    uint32_t last_cap_hash;       // +0x84
    uint32_t opening_players;     // +0x88 (peak Team1+Team2 roster in current sector)
    uint32_t reserved1;           // +0x8C
};

static_assert(offsetof(OneLifeSharedState, magic) == 0x00, "ABI check");
static_assert(offsetof(OneLifeSharedState, active_calls) == 0x10, "ABI check");
static_assert(offsetof(OneLifeSharedState, game_mode) == 0x18, "ABI check");
static_assert(offsetof(OneLifeSharedState, human_state) == 0x24, "ABI check");
static_assert(offsetof(OneLifeSharedState, attacker_tickets) == 0x40, "ABI check");
static_assert(offsetof(OneLifeSharedState, tick_count) == 0x48, "ABI check");
static_assert(offsetof(OneLifeSharedState, defeat_triggers) == 0x68, "ABI check");
static_assert(offsetof(OneLifeSharedState, respawn_unlocked) == 0x74, "ABI check");
static_assert(offsetof(OneLifeSharedState, last_cap_hash) == 0x84, "ABI check");
static_assert(offsetof(OneLifeSharedState, opening_players) == 0x88, "ABI check");
static_assert(sizeof(OneLifeSharedState) == 0x90, "ABI size check");
