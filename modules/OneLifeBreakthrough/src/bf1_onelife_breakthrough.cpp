#define WIN32_LEAN_AND_MEAN
#include <windows.h>

#include <algorithm>
#include <cstdarg>
#include <cstdio>
#include <cstring>

#include "onelife_shared.h"

extern "C" {
__declspec(dllexport) alignas(64) OneLifeSharedState g_ol_shared = {};
}

namespace {

// Verified bf1bot.dll offsets (image base resolved dynamically via GetModuleHandleW)
constexpr uintptr_t RVA_BF1_BASE_PTR       = 0xECA360;
constexpr uintptr_t RVA_BOT_COUNT          = 0xBADC18;
constexpr uintptr_t RVA_GAME_MODE          = 0x7EDFF8;
constexpr uintptr_t RVA_TICKET_ENTITY      = 0x7EDFB8;
constexpr uintptr_t RVA_OPS_MIN_TICKETS    = 0x305F60;
constexpr uintptr_t RVA_SERVER_PLAYERS     = 0xBB1C00;
constexpr uintptr_t RVA_GOAL_COUNT         = 0x7F3898;
constexpr uintptr_t RVA_GOAL_ARRAY         = 0x3145A0; // stride 0x38
constexpr uintptr_t RVA_NOW_TICK           = 0xCB08F8;
constexpr uintptr_t RVA_GEN_COUNTER        = 0xCB0908;
constexpr uintptr_t RVA_NEXT_SPAWN_TICKS   = 0xEBDC30; // uint64[254]
constexpr uintptr_t RVA_VEH_SPAWN_TICKS    = 0xEBE420; // uint64[254]

// Verified BF1OFFLINE.exe offsets
constexpr uintptr_t BF1_RVA_CTX            = 0x39C92E0; // ServerGameContext*
constexpr uintptr_t BF1_RVA_WORLD          = 0x39C92E8; // ServerLevel/World*
constexpr uintptr_t BF1_RVA_OPS_MGR_PTR    = 0x3A07590; // ServerOperationsManager**
constexpr uintptr_t BF1_RVA_OPS_MGR_VT     = 0x2CB5D58; // ServerOperationsManager vtable
constexpr uintptr_t BF1_RVA_DEC_TICKETS    = 0x16505E0; // ServerTicketCounterEntity::decreaseTickets(this, amount)
constexpr uintptr_t BF1_RVA_SET_TICKETS    = 0x1657A10; // ServerTicketCounterEntity::setTicketCount(this, count)
constexpr uintptr_t BF1_RVA_SOLDIER_KILL   = 0x13B5C10; // ServerSoldierEntity::kill(this, 0)
constexpr uintptr_t BF1_RVA_SOLDIER_VT     = 0x2C6F538;
constexpr uintptr_t BF1_RVA_HEALTH_VT      = 0x2CC9230;
constexpr uintptr_t BF1_RVA_TICKET_VT      = 0x2CF01F0;
constexpr uintptr_t BF1_RVA_PLAYER_EXT_OFF = 0x34AA138; // uint32 offset (0x2AC0) to BFServerPlayer extent
constexpr uintptr_t BF1_RVA_IS_WAITING_REV = 0x157F190; // uint8 __fastcall (void* sp_ext): true while ManDown/revivable
constexpr uintptr_t BF1_RVA_CP_VT          = 0x2CC0578; // ServerCapturePointEntity vtable
constexpr uintptr_t BF1_RVA_CP_SET_OWNER   = 0x7A141F0; // void __fastcall (cp*, int32 team): sets owner, prog=100, rate=0, fires sync
constexpr uintptr_t BF1_RVA_CP_TYPEINFO    = 0x3EA6370; // ServerCapturePointEntity TypeInfo
constexpr uintptr_t BF1_RVA_GET_ENTITY_LIST = 0x5BEAA70; // void* __fastcall (void* typeInfo, void* world)
constexpr uintptr_t BF1_RVA_ENTITY_ITER_NEXT = 0xD325B0; // uintptr_t __fastcall (void* iter)

constexpr uint64_t BOT_PERSONA_PREFIX_MASK = 0xFFFFFFFFFFFFFF00ULL;
constexpr uint64_t BOT_PERSONA_PREFIX_VAL  = 0x4246314400000000ULL;
constexpr uint32_t DEAD_CLEAR_TICKS_THRESH = 5;  // ~0.5s confirmation AFTER ManDown ends
constexpr uint32_t HUMAN_DEAD_CLEAR_THRESH = 8;  // ~0.8s confirmation ONLY after ManDown ends (deploy screen)
constexpr int32_t  RESET_TICKET_COUNT      = 100;

OneLifeSharedState& g_shared = g_ol_shared;
uint8_t   g_bot_state[OL_MAX_BOTS]        = {};
uint32_t  g_bot_dead_ticks[OL_MAX_BOTS]   = {};
uint8_t   g_permadead[OL_MAX_BOTS]        = {};
uintptr_t g_bot_last_soldier[OL_MAX_BOTS] = {};
uintptr_t g_human_last_soldier            = 0;
uint8_t   g_human_was_mandown             = 0;
uint32_t  g_defeat_enforce_count          = 0;
uint64_t  g_sector_ticks                  = 0;
uint32_t  g_human_dead_ticks              = 0;
uint8_t   g_sector_deployed_ready         = 0;
uint32_t  g_low_pop_ticks                 = 0;
HANDLE   g_self_proc                   = nullptr;
HMODULE  g_self_mod                    = nullptr;
volatile LONG g_sector_advance_flag    = 0;
int32_t  g_defeat_losing_team          = 0;
uint64_t g_last_defeat_scan            = 0;
int32_t  g_prev_tickets                = -1;

template <typename T>
bool SafeRead(uintptr_t addr, T& out) {
    if (addr < 0x10000ULL) return false;
    SIZE_T got = 0;
    if (!ReadProcessMemory(g_self_proc ? g_self_proc : GetCurrentProcess(),
                           reinterpret_cast<LPCVOID>(addr),
                           &out, sizeof(T), &got)) {
        return false;
    }
    return got == sizeof(T);
}

template <typename T>
bool SafeWrite(uintptr_t addr, const T& val) {
    if (addr < 0x10000ULL) return false;
    SIZE_T written = 0;
    if (!WriteProcessMemory(g_self_proc ? g_self_proc : GetCurrentProcess(),
                            reinterpret_cast<LPVOID>(addr),
                            &val, sizeof(T), &written)) {
        return false;
    }
    return written == sizeof(T);
}

void LogEvent(const char* fmt, ...) {
    char dirBuf[MAX_PATH] = {};
    if (g_self_mod && GetModuleFileNameA(g_self_mod, dirBuf, MAX_PATH) > 0) {
        char* slash = std::strrchr(dirBuf, '\\');
        if (slash) *(slash + 1) = '\0';
    } else {
        std::strcpy(dirBuf, "Q:\\BF1Launcher\\OneLifeBreakthrough\\");
    }
    char pathBuf[MAX_PATH] = {};
    std::snprintf(pathBuf, sizeof(pathBuf), "%sonelife.log", dirBuf);

    FILE* fp = std::fopen(pathBuf, "a");
    if (!fp) return;

    SYSTEMTIME st;
    GetLocalTime(&st);
    std::fprintf(fp, "[%04u-%02u-%02u %02u:%02u:%02u.%03u] ",
                 st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond, st.wMilliseconds);

    va_list args;
    va_start(args, fmt);
    std::vfprintf(fp, fmt, args);
    va_end(args);
    std::fputc('\n', fp);
    std::fclose(fp);
}

uintptr_t GetBf1BotBase() {
    static uintptr_t cached = 0;
    if (!cached) {
        HMODULE h = GetModuleHandleW(L"bf1bot.dll");
        if (h) cached = reinterpret_cast<uintptr_t>(h);
    }
    return cached;
}

bool IsSoldierAlive(uintptr_t soldier, uintptr_t bf1_base) {
    if (soldier < 0x10000ULL) return false;
    uintptr_t vt = 0;
    if (!SafeRead(soldier, vt) || vt != bf1_base + BF1_RVA_SOLDIER_VT) return false;
    uintptr_t hc = 0;
    if (!SafeRead(soldier + 0x210, hc) || hc < 0x10000ULL) return false;
    uintptr_t hcvt = 0;
    if (!SafeRead(hc, hcvt) || hcvt != bf1_base + BF1_RVA_HEALTH_VT) return false;
    float hp = 0.0f;
    if (!SafeRead(hc + 0x20, hp)) return false;
    return hp > 0.0f;
}

bool IsPlayerInManDownRevivable(uintptr_t sp, uintptr_t last_soldier, uintptr_t bf1_base) {
    if (sp < 0x10000ULL || last_soldier < 0x10000ULL) return false;

    // Step A: Player-side ManDown/revivable check (bf1bot 0x1800A8BE9..0x1800A8C81)
    uint32_t ext_off = 0;
    if (!SafeRead(bf1_base + BF1_RVA_PLAYER_EXT_OFF, ext_off) || ext_off < 0x1DE0u || ext_off > 0x4000u) {
        return false;
    }
    using IsWaitingRevFn = uint8_t(__fastcall*)(void*);
    auto fnWait = reinterpret_cast<IsWaitingRevFn>(bf1_base + BF1_RVA_IS_WAITING_REV);
    if (fnWait(reinterpret_cast<void*>(sp + ext_off)) == 0) {
        return false;
    }

    // Step B: Downed ServerSoldierEntity body check (bf1bot 0x1800A8880)
    uintptr_t vt = 0;
    if (!SafeRead(last_soldier, vt) || vt != bf1_base + BF1_RVA_SOLDIER_VT) return false;
    uintptr_t hc = 0;
    if (!SafeRead(last_soldier + 0x210, hc) || hc < 0x10000ULL) return false;
    uintptr_t hcvt = 0;
    if (!SafeRead(hc, hcvt) || hcvt != bf1_base + BF1_RVA_HEALTH_VT) return false;
    float hp = 1.0f;
    if (!SafeRead(hc + 0x20, hp) || hp > 0.0f) return false;

    uintptr_t cur_sol = 0;
    SafeRead(sp + 0x1D18, cur_sol);
    if (cur_sol != 0 && cur_sol != last_soldier) return false;

    uintptr_t owner_ref = 0, owner_ptr = 0;
    if (!SafeRead(last_soldier + 0x290, owner_ref) || owner_ref < 0x10000ULL) return false;
    if (!SafeRead(owner_ref, owner_ptr) || owner_ptr != sp + 0x08) return false;

    // Step C: Virtual isManDown (vt + 0x358) OR Soldier+0x4C0::isRevivable (sub_vt + 0x08)
    bool is_md = false, is_rev = false;
    uintptr_t fn_md = 0;
    if (SafeRead(vt + 0x358, fn_md) && fn_md > 0x10000ULL) {
        using BoolFn = uint8_t(__fastcall*)(void*);
        is_md = (reinterpret_cast<BoolFn>(fn_md)(reinterpret_cast<void*>(last_soldier)) != 0);
    }
    uintptr_t sub_vt = 0, fn_rev = 0;
    if (SafeRead(last_soldier + 0x4C0, sub_vt) && sub_vt > 0x10000ULL &&
        SafeRead(sub_vt + 0x08, fn_rev) && fn_rev > 0x10000ULL) {
        using BoolFn = uint8_t(__fastcall*)(void*);
        is_rev = (reinterpret_cast<BoolFn>(fn_rev)(reinterpret_cast<void*>(last_soldier + 0x4C0)) != 0);
    }
    return (is_md || is_rev);
}

int CleanAllCapturePointsForWinner(uintptr_t bf1bot_base, uintptr_t bf1_base, int32_t winning_team) {
    constexpr size_t MAX_CPS = 96;
    uintptr_t cps[MAX_CPS] = {};
    size_t cp_cnt = 0;

    auto add_cp = [&](uintptr_t cp) {
        if (cp < 0x10000ULL || cp_cnt >= MAX_CPS) return;
        uintptr_t vt = 0;
        if (!SafeRead(cp, vt) || vt != bf1_base + BF1_RVA_CP_VT) return;
        for (size_t k = 0; k < cp_cnt; ++k) {
            if (cps[k] == cp) return;
        }
        cps[cp_cnt++] = cp;
    };

    // Source 1: Frostbite live world ServerCapturePointEntity iterator (catches locked Retreat-Phase flags!)
    uintptr_t world = 0;
    if (SafeRead(bf1_base + BF1_RVA_WORLD, world) && world > 0x10000ULL) {
        uint32_t world_state = 99;
        if (SafeRead(world + 0x28, world_state) && world_state <= 3u) {
            using GetEntityListFn = void*(__fastcall*)(void*, void*);
            using EntityIterNextFn = uintptr_t(__fastcall*)(void*);
            auto fnGetList = reinterpret_cast<GetEntityListFn>(bf1_base + BF1_RVA_GET_ENTITY_LIST);
            auto fnIterNext = reinterpret_cast<EntityIterNextFn>(bf1_base + BF1_RVA_ENTITY_ITER_NEXT);
            void* head_ptr = fnGetList(reinterpret_cast<void*>(bf1_base + BF1_RVA_CP_TYPEINFO),
                                       reinterpret_cast<void*>(world));
            if (head_ptr) {
                struct EntityIter {
                    uintptr_t world;
                    uintptr_t cur;
                    uintptr_t end;
                    uintptr_t idx;
                };
                uintptr_t h0 = 0, h1 = 0;
                if (SafeRead(reinterpret_cast<uintptr_t>(head_ptr), h0) &&
                    SafeRead(reinterpret_cast<uintptr_t>(head_ptr) + 8, h1)) {
                    EntityIter it{ world, h0, h1, 0 };
                    for (uint32_t guard = 0; guard < 128; ++guard) {
                        uintptr_t ent = fnIterNext(&it);
                        if (ent < 0x10000ULL) break;
                        add_cp(ent - 0x88);
                    }
                }
            }
        }
    }

    // Source 2: bf1bot RVA_GOAL_ARRAY
    uint32_t gcnt = 0;
    if (SafeRead(bf1bot_base + RVA_GOAL_COUNT, gcnt) && gcnt > 0) {
        if (gcnt > 64) gcnt = 64;
        for (uint32_t i = 0; i < gcnt; ++i) {
            uintptr_t entry = bf1bot_base + RVA_GOAL_ARRAY + static_cast<uintptr_t>(i) * 0x38;
            uintptr_t cp = 0;
            if (SafeRead(entry + 0x00, cp)) {
                add_cp(cp);
            }
        }
    }

    using SetOwnerFn = void(__fastcall*)(void*, int32_t);
    auto fnSetOwner = reinterpret_cast<SetOwnerFn>(bf1_base + BF1_RVA_CP_SET_OWNER);
    int cleaned = 0;
    for (size_t i = 0; i < cp_cnt; ++i) {
        uintptr_t cp = cps[i];
        uint8_t flags = 0;
        int32_t owner = 0;
        float prog = 0.0f;
        SafeRead(cp + 0x2FC, flags);
        SafeRead(cp + 0x180, owner);
        SafeRead(cp + 0x2EC, prog);
        bool locked_att_flag = (owner == 1 && winning_team == 2);
        bool active_unclean  = ((flags & 0x12u) == 0x12u) && (owner != winning_team || prog < 99.5f);
        if (locked_att_flag || active_unclean) {
            fnSetOwner(reinterpret_cast<void*>(cp), winning_team);
            cleaned++;
        }
    }
    return cleaned;
}

uint32_t ComputeCaptureStateHash(uintptr_t bf1bot_base) {
    uint32_t count = 0;
    if (!SafeRead(bf1bot_base + RVA_GOAL_COUNT, count) || count == 0 || count > 64) {
        return 0;
    }
    uint32_t h = 2166136261u;
    for (uint32_t i = 0; i < count; ++i) {
        uintptr_t entry = bf1bot_base + RVA_GOAL_ARRAY + static_cast<uintptr_t>(i) * 0x38;
        uint64_t ptr = 0;
        uint8_t active = 0;
        SafeRead(entry + 0x00, ptr);
        SafeRead(entry + 0x34, active);
        h ^= static_cast<uint32_t>(ptr & 0xFFFFFFFFu) ^ (static_cast<uint32_t>(active) << (i & 7));
        h *= 16777619u;
    }
    return h;
}

void NativeSetTickets(uintptr_t bf1bot_base, uintptr_t bf1_base, int32_t count) {
    uintptr_t tktEnt = 0;
    if (SafeRead(bf1bot_base + RVA_TICKET_ENTITY, tktEnt) && tktEnt > 0x10000ULL) {
        uintptr_t vt = 0;
        if (SafeRead(tktEnt, vt) && vt == bf1_base + BF1_RVA_TICKET_VT) {
            using SetTktFn = void(__fastcall*)(void*, int32_t);
            auto fn = reinterpret_cast<SetTktFn>(bf1_base + BF1_RVA_SET_TICKETS);
            fn(reinterpret_cast<void*>(tktEnt), count);
        }
    }
}

void NativeDecreaseTickets(uintptr_t bf1bot_base, uintptr_t bf1_base, int32_t amount) {
    if (amount <= 0) return;
    uintptr_t tktEnt = 0;
    if (SafeRead(bf1bot_base + RVA_TICKET_ENTITY, tktEnt) && tktEnt > 0x10000ULL) {
        uintptr_t vt = 0;
        if (SafeRead(tktEnt, vt) && vt == bf1_base + BF1_RVA_TICKET_VT) {
            using DecTktFn = void(__fastcall*)(void*, int32_t);
            auto fn = reinterpret_cast<DecTktFn>(bf1_base + BF1_RVA_DEC_TICKETS);
            fn(reinterpret_cast<void*>(tktEnt), amount);
        }
    }
}

void EnforceSingleBattalion(uintptr_t bf1_base) {
    uintptr_t opsMgr = 0;
    if (!SafeRead(bf1_base + BF1_RVA_OPS_MGR_PTR, opsMgr) || opsMgr < 0x10000ULL) return;
    uintptr_t vt = 0;
    if (!SafeRead(opsMgr, vt) || vt != bf1_base + BF1_RVA_OPS_MGR_VT) return;
    int32_t bats = 0;
    if (SafeRead(opsMgr + 0x148, bats) && bats > 1) {
        int32_t one = 1;
        if (SafeWrite(opsMgr + 0x148, one)) {
            LogEvent("OPS_SINGLE_BATTALION old=%d -> 1", bats);
        }
    }
}

void RefillTickets(uintptr_t bf1bot_base, uintptr_t bf1_base) {
    int32_t target = RESET_TICKET_COUNT;
    SafeWrite(bf1bot_base + RVA_OPS_MIN_TICKETS, target);

    uintptr_t tktEnt = 0;
    if (SafeRead(bf1bot_base + RVA_TICKET_ENTITY, tktEnt) && tktEnt > 0x10000ULL) {
        uintptr_t vt = 0;
        if (SafeRead(tktEnt, vt) && vt == bf1_base + BF1_RVA_TICKET_VT) {
            SafeWrite(tktEnt + 0x90, target);
            SafeWrite(tktEnt + 0xA4, target);
            NativeSetTickets(bf1bot_base, bf1_base, target);
        }
    }
}

void ResetAllRoundData(uint64_t world, uint32_t gen) {
    std::memset(g_bot_state, 0, sizeof(g_bot_state));
    std::memset(g_bot_dead_ticks, 0, sizeof(g_bot_dead_ticks));
    std::memset(g_permadead, 0, sizeof(g_permadead));
    std::memset(g_bot_last_soldier, 0, sizeof(g_bot_last_soldier));
    g_human_last_soldier = 0;
    g_human_was_mandown = 0;
    g_defeat_enforce_count = 0;
    g_sector_ticks = 0;
    g_human_dead_ticks = 0;
    g_sector_deployed_ready = 0;
    g_low_pop_ticks = 0;
    g_defeat_losing_team = 0;
    g_last_defeat_scan = 0;
    g_prev_tickets = -1;
    InterlockedExchange(&g_sector_advance_flag, 0);

    g_shared.last_world = world;
    g_shared.last_gen = gen;
    g_shared.last_cap_hash = 0;
    g_shared.sector_number = 1;
    g_shared.human_team = 0;
    g_shared.human_state = OL_STATE_WAIT_DEPLOY;
    g_shared.round_end_triggered = 0;
    g_shared.respawn_unlocked = 0;
    g_shared.opening_players = 0;
}

void ResetForcesForNewSector(uintptr_t bf1bot_base, uintptr_t bf1_base, const char* reason) {
    uint64_t now_tick = 0;
    SafeRead(bf1bot_base + RVA_NOW_TICK, now_tick);

    for (uint32_t i = 0; i < OL_MAX_BOTS; ++i) {
        SafeWrite(bf1bot_base + RVA_NEXT_SPAWN_TICKS + static_cast<uintptr_t>(i) * 8, now_tick);
        SafeWrite(bf1bot_base + RVA_VEH_SPAWN_TICKS + static_cast<uintptr_t>(i) * 8, now_tick);
        g_bot_state[i] = OL_STATE_WAIT_DEPLOY;
        g_bot_dead_ticks[i] = 0;
        g_permadead[i] = 0;
        g_bot_last_soldier[i] = 0;
    }

    if (g_shared.human_state != OL_STATE_ALIVE) {
        g_shared.human_state = OL_STATE_WAIT_DEPLOY;
        g_human_last_soldier = 0;
    }
    g_human_was_mandown = 0;
    g_human_dead_ticks = 0;
    g_sector_ticks = 0;
    g_sector_deployed_ready = 0;
    g_low_pop_ticks = 0;
    g_shared.respawn_unlocked = 0;
    g_shared.opening_players = 0;
    g_shared.sector_number += 1;
    g_shared.sector_resets += 1;

    RefillTickets(bf1bot_base, bf1_base);
    LogEvent("SECTOR_RESET reason=%s sector=%d tick=%llu resets=%llu",
             reason, g_shared.sector_number,
             static_cast<unsigned long long>(now_tick),
             static_cast<unsigned long long>(g_shared.sector_resets));
}

void UnlockHalfStrengthRespawn(
    uintptr_t bf1bot_base, uint32_t alive_total, uint32_t dead_total,
    uint32_t att_alive, uint32_t def_alive, int32_t cur_tickets)
{
    if (g_shared.respawn_unlocked || g_shared.round_end_triggered) return;
    g_shared.respawn_unlocked = 1;
    g_low_pop_ticks = 0;

    uint64_t now_tick = 0;
    SafeRead(bf1bot_base + RVA_NOW_TICK, now_tick);

    uint32_t released = 0;
    for (uint32_t i = 0; i < OL_MAX_BOTS; ++i) {
        if (g_permadead[i] || g_bot_state[i] == OL_STATE_PERMADEAD) {
            g_permadead[i] = 0;
            g_bot_state[i] = OL_STATE_WAIT_DEPLOY;
            g_bot_dead_ticks[i] = 0;
            g_bot_last_soldier[i] = 0;
            SafeWrite(bf1bot_base + RVA_NEXT_SPAWN_TICKS + static_cast<uintptr_t>(i) * 8, now_tick);
            SafeWrite(bf1bot_base + RVA_VEH_SPAWN_TICKS + static_cast<uintptr_t>(i) * 8, now_tick);
            released++;
        }
    }
    LogEvent("HALF_POP_RESPAWN_UNLOCKED sector=%d alive=%u opening=%u permadead=%u released=%u att_alive=%u def_alive=%u tickets=%d",
             g_shared.sector_number, alive_total, g_shared.opening_players,
             dead_total, released, att_alive, def_alive, cur_tickets);
}

bool KillSoldierIfAlive(uintptr_t soldier, uintptr_t bf1_base) {
    if (!IsSoldierAlive(soldier, bf1_base)) return false;
    uintptr_t vt = 0;
    if (!SafeRead(soldier, vt) || vt != bf1_base + BF1_RVA_SOLDIER_VT) return false;
    uintptr_t killFn = 0;
    if (!SafeRead(vt + 0x2C8, killFn) || killFn != bf1_base + BF1_RVA_SOLDIER_KILL) return false;
    using KillFn = void(__fastcall*)(void*, int32_t);
    reinterpret_cast<KillFn>(killFn)(reinterpret_cast<void*>(soldier), 0);
    return true;
}

int KillTeamSoldiers(uintptr_t bf1bot_base, uintptr_t bf1_base, int32_t losing_team, bool prime_one_ticket) {
    uint32_t bot_count = 0;
    SafeRead(bf1bot_base + RVA_BOT_COUNT, bot_count);
    if (bot_count > OL_MAX_BOTS) bot_count = OL_MAX_BOTS;

    uintptr_t alive_soldiers[OL_MAX_BOTS] = {};
    int alive_cnt = 0;
    for (uint32_t i = 0; i < bot_count; ++i) {
        uintptr_t sp = 0;
        if (!SafeRead(bf1bot_base + RVA_SERVER_PLAYERS + static_cast<uintptr_t>(i) * 8, sp) || sp < 0x10000ULL) {
            continue;
        }
        int32_t team = 0;
        SafeRead(sp + 0x1C34, team);
        if (team != losing_team) continue;
        g_permadead[i] = 1;
        g_bot_state[i] = OL_STATE_PERMADEAD;

        uintptr_t soldier = 0;
        SafeRead(sp + 0x1D18, soldier);
        if (IsSoldierAlive(soldier, bf1_base)) {
            alive_soldiers[alive_cnt++] = soldier;
        }
    }

    if (prime_one_ticket && losing_team == 1 && alive_cnt > 0) {
        NativeSetTickets(bf1bot_base, bf1_base, 1);
    }

    int killed = 0;
    for (int k = 0; k < alive_cnt; ++k) {
        if (KillSoldierIfAlive(alive_soldiers[k], bf1_base)) {
            killed++;
        }
    }
    return killed;
}

int ClearRetreatingDefenders(uintptr_t bf1bot_base, uintptr_t bf1_base) {
    uint32_t bot_count = 0;
    SafeRead(bf1bot_base + RVA_BOT_COUNT, bot_count);
    if (bot_count > OL_MAX_BOTS) bot_count = OL_MAX_BOTS;

    int cleared = 0;
    for (uint32_t i = 0; i < bot_count; ++i) {
        uintptr_t sp = 0;
        if (!SafeRead(bf1bot_base + RVA_SERVER_PLAYERS + static_cast<uintptr_t>(i) * 8, sp) || sp < 0x10000ULL) {
            continue;
        }
        int32_t team = 0;
        SafeRead(sp + 0x1C34, team);
        if (team != 2) continue;
        uintptr_t soldier = 0;
        SafeRead(sp + 0x1D18, soldier);
        if (KillSoldierIfAlive(soldier, bf1_base)) {
            cleared++;
        }
    }
    return cleared;
}

void TriggerRoundDefeat(uintptr_t bf1bot_base, uintptr_t bf1_base, int32_t losing_team, const char* reason) {
    if (g_shared.round_end_triggered) return;
    g_shared.round_end_triggered = 1;
    g_shared.respawn_unlocked = 0;
    g_low_pop_ticks = 0;
    g_defeat_losing_team = losing_team;
    g_defeat_enforce_count = 0;
    g_last_defeat_scan = g_sector_ticks;
    g_shared.defeat_triggers += 1;

    EnforceSingleBattalion(bf1_base);

    // 1. Remove losing-team soldiers first so nobody re-contests capture zones
    int killed = KillTeamSoldiers(bf1bot_base, bf1_base, losing_team, false);

    // 2. Force-clean all active sector capture points to Defenders (Team 2) to skip Operations Overtime!
    int cleaned = (losing_team == 1) ? CleanAllCapturePointsForWinner(bf1bot_base, bf1_base, 2) : 0;

    // 3. Cross attacker tickets -> 0 into a 100% clean sector -> instant Frostbite Defeat!
    int32_t dec_from = 0;
    if (losing_team == 1) {
        uintptr_t tktEnt = 0;
        int32_t cur_t = 0;
        if (SafeRead(bf1bot_base + RVA_TICKET_ENTITY, tktEnt) && tktEnt > 0x10000ULL) {
            uintptr_t vt = 0;
            if (SafeRead(tktEnt, vt) && vt == bf1_base + BF1_RVA_TICKET_VT) {
                SafeRead(tktEnt + 0x94, cur_t);
            }
        }
        if (cur_t <= 0) {
            NativeSetTickets(bf1bot_base, bf1_base, 1);
            cur_t = 1;
        }
        dec_from = cur_t;
        NativeDecreaseTickets(bf1bot_base, bf1_base, cur_t);
    }

    LogEvent("ROUND_DEFEAT_NATIVE reason=%s losing_team=%d cleaned_cps=%d dec_from=%d killed=%d triggers=%llu",
             reason, losing_team, cleaned, dec_from, killed,
             static_cast<unsigned long long>(g_shared.defeat_triggers));
}

struct ActiveCallGuard {
    ActiveCallGuard() { InterlockedIncrement(&g_shared.active_calls); }
    ~ActiveCallGuard() { InterlockedDecrement(&g_shared.active_calls); }
};

} // namespace

extern "C" {

__declspec(dllexport) OneLifeSharedState* __stdcall OL_GetSharedState() {
    return &g_shared;
}

__declspec(dllexport) int32_t __fastcall OL_ShouldAllowBotSpawn(uint32_t bot_idx, uintptr_t /*server_player*/) {
    ActiveCallGuard guard;
    if (!g_shared.enable || !g_shared.mode_active) {
        return 1;
    }
    if (!g_shared.round_end_triggered && g_shared.respawn_unlocked) {
        return 1;
    }
    if (bot_idx < OL_MAX_BOTS && g_permadead[bot_idx]) {
        InterlockedIncrement64(reinterpret_cast<volatile LONGLONG*>(&g_shared.foot_spawns_blocked));
        return 0;
    }
    return 1;
}

__declspec(dllexport) int32_t __fastcall OL_ShouldAllowVehSpawn(uint32_t bot_idx, uintptr_t /*server_player*/) {
    ActiveCallGuard guard;
    if (!g_shared.enable || !g_shared.mode_active) {
        return 1;
    }
    if (!g_shared.round_end_triggered && g_shared.respawn_unlocked) {
        return 1;
    }
    if (bot_idx < OL_MAX_BOTS && g_permadead[bot_idx]) {
        InterlockedIncrement64(reinterpret_cast<volatile LONGLONG*>(&g_shared.veh_spawns_blocked));
        return 0;
    }
    return 1;
}

__declspec(dllexport) void __stdcall OL_OnSectorAdvance() {
    ActiveCallGuard guard;
    if (g_shared.enable && g_shared.mode_active) {
        InterlockedExchange(&g_sector_advance_flag, 1);
    }
}

__declspec(dllexport) void __stdcall OL_OnServerTick() {
    ActiveCallGuard guard;
    g_shared.tick_count += 1;
    if (!g_shared.enable) {
        g_shared.mode_active = 0;
        return;
    }
    if ((g_shared.tick_count % 3) != 0 && !g_shared.force_reset_req && !g_sector_advance_flag) {
        return;
    }

    uintptr_t bf1bot_base = GetBf1BotBase();
    if (!bf1bot_base) {
        g_shared.mode_active = 0;
        return;
    }

    uintptr_t bf1_base = 0;
    if (!SafeRead(bf1bot_base + RVA_BF1_BASE_PTR, bf1_base) || bf1_base < 0x10000ULL) {
        g_shared.mode_active = 0;
        return;
    }

    int32_t mode = 0;
    SafeRead(bf1bot_base + RVA_GAME_MODE, mode);
    g_shared.game_mode = mode;
    if (mode != 2) { // Only active in Breakthrough0 / Operations (mode == 2)
        g_shared.mode_active = 0;
        return;
    }
    g_shared.mode_active = 1;

    uintptr_t world = 0;
    uint32_t gen = 0;
    SafeRead(bf1_base + BF1_RVA_WORLD, world);
    SafeRead(bf1bot_base + RVA_GEN_COUNTER, gen);
    if (world < 0x10000ULL) {
        if (g_shared.last_world != 0) {
            ResetAllRoundData(0, gen);
        }
        return;
    }
    if (world != g_shared.last_world || gen != g_shared.last_gen) {
        ResetAllRoundData(world, gen);
        EnforceSingleBattalion(bf1_base);
        RefillTickets(bf1bot_base, bf1_base);
        LogEvent("ROUND_START world=0x%llX gen=%u mode=%d",
                 static_cast<unsigned long long>(world), gen, mode);
    } else {
        EnforceSingleBattalion(bf1_base);
    }

    // Track current attacker tickets
    int32_t cur_tickets = -1;
    uintptr_t tktEnt = 0;
    if (SafeRead(bf1bot_base + RVA_TICKET_ENTITY, tktEnt) && tktEnt > 0x10000ULL) {
        uintptr_t vt = 0;
        if (SafeRead(tktEnt, vt) && vt == bf1_base + BF1_RVA_TICKET_VT) {
            SafeRead(tktEnt + 0x94, cur_tickets);
        }
    }
    g_shared.attacker_tickets = cur_tickets;

    // Sector advance check (Hook OL3 signal with cooldown, manual request, ticket refill failsafe, or capture-point signature transition)
    if (g_shared.force_reset_req) {
        g_shared.force_reset_req = 0;
        ResetForcesForNewSector(bf1bot_base, bf1_base, "manual_cli");
    } else if (InterlockedExchange(&g_sector_advance_flag, 0) != 0) {
        if (g_sector_ticks >= 45 && !g_shared.round_end_triggered) {
            ResetForcesForNewSector(bf1bot_base, bf1_base, "hook_ol3_retreat");
        }
    } else if (!g_shared.round_end_triggered && g_prev_tickets >= 0 && cur_tickets >= g_prev_tickets + 15 && g_sector_ticks >= 30) {
        ResetForcesForNewSector(bf1bot_base, bf1_base, "ticket_refill_wave");
    } else if (!g_shared.round_end_triggered) {
        uint32_t cap_hash = ComputeCaptureStateHash(bf1bot_base);
        if (cap_hash != 0) {
            if (g_shared.last_cap_hash == 0) {
                g_shared.last_cap_hash = cap_hash;
            } else if (cap_hash != g_shared.last_cap_hash && g_sector_ticks > 20) {
                g_shared.last_cap_hash = cap_hash;
                ResetForcesForNewSector(bf1bot_base, bf1_base, "capture_array_hash");
            }
        }
    }
    g_prev_tickets = cur_tickets;

    g_sector_ticks += 1;

    uint32_t bot_count = 0;
    SafeRead(bf1bot_base + RVA_BOT_COUNT, bot_count);
    if (bot_count > OL_MAX_BOTS) bot_count = OL_MAX_BOTS;
    g_shared.bot_count = bot_count;

    uint32_t att_alive = 0, att_wait = 0, att_dead = 0;
    uint32_t def_alive = 0, def_wait = 0, def_dead = 0;

    for (uint32_t i = 0; i < bot_count; ++i) {
        uintptr_t sp = 0;
        if (!SafeRead(bf1bot_base + RVA_SERVER_PLAYERS + static_cast<uintptr_t>(i) * 8, sp) || sp < 0x10000ULL) {
            continue;
        }
        int32_t team = 0;
        SafeRead(sp + 0x1C34, team);
        if (team != 1 && team != 2) continue;

        uintptr_t soldier = 0, vehicle = 0, controlled = 0;
        SafeRead(sp + 0x1D18, soldier);
        SafeRead(sp + 0x1D38, vehicle);
        SafeRead(sp + 0x1D58, controlled);

        bool has_body = (soldier != 0 || vehicle != 0 || controlled != 0);
        bool is_alive = (vehicle != 0) || IsSoldierAlive(soldier, bf1_base);
        if (is_alive && soldier != 0) {
            g_bot_last_soldier[i] = soldier;
        }

        if (g_bot_state[i] == OL_STATE_WAIT_DEPLOY) {
            if (is_alive) {
                g_bot_state[i] = OL_STATE_ALIVE;
                g_bot_dead_ticks[i] = 0;
            }
        } else if (g_bot_state[i] == OL_STATE_ALIVE) {
            bool revivable = !has_body && IsPlayerInManDownRevivable(sp, g_bot_last_soldier[i], bf1_base);
            if (has_body || revivable) {
                // Alive OR downed (ManDown) and still eligible for medic revive
                g_bot_dead_ticks[i] = 0;
            } else {
                g_bot_dead_ticks[i] += 1;
                if (g_bot_dead_ticks[i] >= DEAD_CLEAR_TICKS_THRESH) {
                    if (g_shared.respawn_unlocked && !g_shared.round_end_triggered) {
                        g_bot_state[i] = OL_STATE_WAIT_DEPLOY;
                        g_bot_dead_ticks[i] = 0;
                        g_permadead[i] = 0;
                    } else {
                        g_bot_state[i] = OL_STATE_PERMADEAD;
                        g_permadead[i] = 1;
                    }
                }
            }
        }

        if (team == 1) {
            if (g_bot_state[i] == OL_STATE_ALIVE) att_alive++;
            else if (g_bot_state[i] == OL_STATE_PERMADEAD) att_dead++;
            else att_wait++;
        } else {
            if (g_bot_state[i] == OL_STATE_ALIVE) def_alive++;
            else if (g_bot_state[i] == OL_STATE_PERMADEAD) def_dead++;
            else def_wait++;
        }
    }

    // Enforce immediate full-match defeat natively without ribbon spam
    bool human_is_alive = false;
    uintptr_t human_soldier = 0;
    // Scan ServerPlayerManager for local human player
    uintptr_t ctx = 0, pm = 0;
    if (SafeRead(bf1_base + BF1_RVA_CTX, ctx) && ctx > 0x10000ULL &&
        SafeRead(ctx + 0x68, pm) && pm > 0x10000ULL) {
        uint32_t pcount = 0;
        uintptr_t parr = 0;
        SafeRead(pm + 0x10, pcount);
        SafeRead(pm + 0x2C0, parr);
        if (pcount > 256) pcount = 256;
        if (parr > 0x10000ULL) {
            for (uint32_t p = 0; p < pcount; ++p) {
                uintptr_t sp = 0;
                if (!SafeRead(parr + static_cast<uintptr_t>(p) * 8, sp) || sp < 0x10000ULL) continue;
                uint64_t persona_id = 0;
                SafeRead(sp + 0x38, persona_id);
                if ((persona_id & BOT_PERSONA_PREFIX_MASK) == BOT_PERSONA_PREFIX_VAL) continue;

                int32_t team = 0;
                SafeRead(sp + 0x1C34, team);
                if (team != 1 && team != 2) continue;

                g_shared.human_team = team;
                uintptr_t soldier = 0, vehicle = 0, controlled = 0;
                SafeRead(sp + 0x1D18, soldier);
                SafeRead(sp + 0x1D38, vehicle);
                SafeRead(sp + 0x1D58, controlled);
                bool has_body = (soldier != 0 || vehicle != 0 || controlled != 0);
                bool is_alive = (vehicle != 0) || IsSoldierAlive(soldier, bf1_base);
                human_is_alive = is_alive;
                human_soldier = soldier;
                if (is_alive && soldier != 0) {
                    g_human_last_soldier = soldier;
                }

                if (!g_shared.round_end_triggered) {
                    if (g_shared.human_state == OL_STATE_WAIT_DEPLOY) {
                        if (is_alive) {
                            g_shared.human_state = OL_STATE_ALIVE;
                            g_human_dead_ticks = 0;
                            g_human_was_mandown = 0;
                            LogEvent("HUMAN_DEPLOYED team=%d sp=0x%llX", team, static_cast<unsigned long long>(sp));
                        }
                    } else if (g_shared.human_state == OL_STATE_ALIVE) {
                        if (has_body) {
                            g_human_dead_ticks = 0;
                            if (g_human_was_mandown && is_alive) {
                                g_human_was_mandown = 0;
                                LogEvent("HUMAN_REVIVED team=%d sp=0x%llX", team, static_cast<unsigned long long>(sp));
                            }
                        } else if (IsPlayerInManDownRevivable(sp, g_human_last_soldier, bf1_base)) {
                            // Player is downed (ManDown) and still revivable — keep teammates alive so medics can save!
                            g_human_dead_ticks = 0;
                            if (!g_human_was_mandown) {
                                g_human_was_mandown = 1;
                                LogEvent("HUMAN_MANDOWN_WAIT_REVIVE team=%d sp=0x%llX", team, static_cast<unsigned long long>(sp));
                            }
                        } else {
                            // Player skipped revive or bled out to Deploy Screen (or unrevivable death)
                            g_human_dead_ticks += 1;
                            if (g_human_dead_ticks >= HUMAN_DEAD_CLEAR_THRESH) {
                                g_shared.human_state = OL_STATE_PERMADEAD;
                                g_human_was_mandown = 0;
                                TriggerRoundDefeat(bf1bot_base, bf1_base, team, "human_permadeath");
                            }
                        }
                    }
                }
                if (team == 1) {
                    if (g_shared.human_state == OL_STATE_ALIVE) att_alive++;
                    else if (g_shared.human_state == OL_STATE_PERMADEAD) att_dead++;
                    else att_wait++;
                } else {
                    if (g_shared.human_state == OL_STATE_ALIVE) def_alive++;
                    else if (g_shared.human_state == OL_STATE_PERMADEAD) def_dead++;
                    else def_wait++;
                }
                break;
            }
        }
    }

    if (g_shared.round_end_triggered && g_defeat_losing_team != 0) {
        EnforceSingleBattalion(bf1_base);
        if (human_is_alive && g_shared.human_team == g_defeat_losing_team) {
            KillSoldierIfAlive(human_soldier, bf1_base);
        }
        if (g_sector_ticks >= g_last_defeat_scan + 10 && g_defeat_enforce_count < 120) {
            g_last_defeat_scan = g_sector_ticks;
            g_defeat_enforce_count += 1;
            KillTeamSoldiers(bf1bot_base, bf1_base, g_defeat_losing_team, false);
            if (g_defeat_losing_team == 1) {
                int cleaned = CleanAllCapturePointsForWinner(bf1bot_base, bf1_base, 2);
                int cleared_retreat = 0;
                if (g_defeat_enforce_count == 3 || g_defeat_enforce_count == 8) {
                    cleared_retreat = ClearRetreatingDefenders(bf1bot_base, bf1_base);
                }
                int32_t pulse = (cur_tickets > 0) ? cur_tickets : 1;
                if (cur_tickets <= 0) {
                    NativeSetTickets(bf1bot_base, bf1_base, 1);
                }
                NativeDecreaseTickets(bf1bot_base, bf1_base, pulse);
                LogEvent("DEFEAT_ENFORCE count=%u cleaned_cps=%d cleared_retreat=%d cur_tickets=%d",
                         g_defeat_enforce_count, cleaned, cleared_retreat, cur_tickets);
            }
        }
    }

    g_shared.att_alive     = att_alive;
    g_shared.att_wait      = att_wait;
    g_shared.att_permadead = att_dead;
    g_shared.def_alive     = def_alive;
    g_shared.def_wait      = def_wait;
    g_shared.def_permadead = def_dead;

    // Half-strength dual-side bot respawn rule: once living count < opening / 2, unlock both teams' bots for this sector
    uint32_t alive_total   = att_alive + def_alive;
    uint32_t dead_total    = att_dead + def_dead;
    uint32_t total_players = att_alive + att_wait + att_dead + def_alive + def_wait + def_dead;
    if (total_players > g_shared.opening_players) {
        g_shared.opening_players = total_players;
        if (dead_total == 0 && alive_total * 2 < g_shared.opening_players) {
            g_sector_deployed_ready = 0;
        }
    }
    if (!g_sector_deployed_ready && g_shared.opening_players >= 10 &&
        alive_total * 2 >= g_shared.opening_players) {
        g_sector_deployed_ready = 1;
    }
    if (!g_shared.round_end_triggered && !g_shared.respawn_unlocked) {
        bool below_half = (g_shared.opening_players >= 10) &&
                          (g_sector_deployed_ready != 0) &&
                          (g_sector_ticks >= 60) &&
                          (alive_total * 2 < g_shared.opening_players) &&
                          (dead_total >= (g_shared.opening_players / 4));
        if (below_half) {
            g_low_pop_ticks += 1;
            if (g_low_pop_ticks >= 10) {
                UnlockHalfStrengthRespawn(bf1bot_base, alive_total, dead_total, att_alive, def_alive, cur_tickets);
            }
        } else {
            g_low_pop_ticks = 0;
        }
    }

    if (!g_shared.round_end_triggered && !g_shared.respawn_unlocked && g_sector_ticks >= 100) {
        if (att_alive == 0 && att_wait == 0 && att_dead >= 10) {
            TriggerRoundDefeat(bf1bot_base, bf1_base, 1, "attacker_wipeout");
        }
    }
}

} // extern "C"

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID /*reserved*/) {
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hinst);
        g_self_mod = hinst;
        g_self_proc = GetCurrentProcess();
        g_shared.magic = OL_MAGIC;
        g_shared.version = OL_VERSION;
        g_shared.enable = 1;
        g_shared.sector_number = 1;
        LogEvent("DLL_PROCESS_ATTACH base=0x%llX", static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(hinst)));
    }
    return TRUE;
}
