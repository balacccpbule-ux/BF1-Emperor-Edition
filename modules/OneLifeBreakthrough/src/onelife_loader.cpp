#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <tlhelp32.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <sstream>
#include <string>
#include <vector>

#include "onelife_shared.h"

namespace {

constexpr uintptr_t BF1BOT_DEFAULT_BASE = 0x180000000ULL;
constexpr uintptr_t BF1BOT_TEXT_BASE    = 0x180001000ULL;

constexpr uintptr_t RVA_GLOBAL_NOW_TICK = 0xCB08F8;

// 4 verified hook specs (isolated .rdata slots 0x18028BC00..0x18028BC18)
constexpr uintptr_t HOOK_OL1_RVA = 0x135FE0;
constexpr size_t    SIZE_OL1     = 16;
constexpr uintptr_t SLOT_OL1_RVA = 0x28BC00;
constexpr uintptr_t RET_OL1_CONT_RVA  = 0x135FF0;
constexpr uintptr_t RET_OL1_BLOCK_RVA = 0x13682F;
const uint8_t ORIG_OL1[SIZE_OL1] = {0x48,0x8B,0x05,0x11,0xA9,0xB7,0x00,0x48,0x3B,0x01,0x0F,0x82,0x3F,0x08,0x00,0x00};

constexpr uintptr_t HOOK_OL2_RVA = 0x0EFDC0;
constexpr size_t    SIZE_OL2     = 9;
constexpr uintptr_t SLOT_OL2_RVA = 0x28BC08;
constexpr uintptr_t RET_OL2_CONT_RVA = 0x0EFDC9;
const uint8_t ORIG_OL2[SIZE_OL2] = {0x48,0x89,0x5C,0x24,0x20,0x89,0x54,0x24,0x10};

constexpr uintptr_t HOOK_OL3_RVA = 0x080F2C;
constexpr size_t    SIZE_OL3     = 9;
constexpr uintptr_t SLOT_OL3_RVA = 0x28BC10;
constexpr uintptr_t RET_OL3_CONT_RVA = 0x080F35;
const uint8_t ORIG_OL3[SIZE_OL3] = {0x48,0x8D,0x7E,0x30,0x48,0x89,0x7C,0x24,0x20};

constexpr uintptr_t HOOK_OL4_RVA = 0x13F120;
constexpr size_t    SIZE_OL4     = 12;
constexpr uintptr_t SLOT_OL4_RVA = 0x28BC18;
constexpr uintptr_t RET_OL4_CONT_RVA = 0x13F12C;
const uint8_t ORIG_OL4[SIZE_OL4] = {0x48,0x8B,0xC4,0xF3,0x0F,0x11,0x48,0x10,0x48,0x89,0x48,0x08};

constexpr size_t TRAMP_PAGE_SIZE = 0x2000;
constexpr size_t TRAMP_OFF_OL1   = 0x0000;
constexpr size_t TRAMP_OFF_OL2   = 0x0200;
constexpr size_t TRAMP_OFF_OL3   = 0x0400;
constexpr size_t TRAMP_OFF_OL4   = 0x0600;
constexpr size_t PTR_TABLE_OFF   = 0x1000;

enum PtrSlotIndex : size_t {
    PTR_FN_FOOT_SPAWN  = 0,
    PTR_FN_VEH_SPAWN   = 1,
    PTR_FN_SECTOR_ADV  = 2,
    PTR_FN_TICK        = 3,
    PTR_GLOBAL_NOW     = 4,
    PTR_RET_OL1_CONT   = 5,
    PTR_RET_OL1_BLOCK  = 6,
    PTR_RET_OL2_CONT   = 7,
    PTR_RET_OL3_CONT   = 8,
    PTR_RET_OL4_CONT   = 9,
};

struct TrampBuilder {
    std::vector<uint8_t> buf;
    uint64_t page_base = 0;
    uint64_t start_va = 0;

    explicit TrampBuilder(uint64_t pb, size_t off) : page_base(pb), start_va(pb + off) {}
    uint64_t CurVa() const { return start_va + buf.size(); }

    void Emit(std::initializer_list<uint8_t> bytes) { buf.insert(buf.end(), bytes); }
    void EmitBytes(const uint8_t* p, size_t n) { buf.insert(buf.end(), p, p + n); }

    void EmitI32(int32_t v) {
        const uint8_t* p = reinterpret_cast<const uint8_t*>(&v);
        buf.insert(buf.end(), p, p + 4);
    }

    uint64_t SlotVa(size_t idx) const { return page_base + PTR_TABLE_OFF + idx * 8; }

    void EmitRipCallSlot(size_t idx) {
        // FF 15 disp32
        int32_t disp = static_cast<int32_t>(SlotVa(idx) - (CurVa() + 6));
        Emit({0xFF, 0x15});
        EmitI32(disp);
    }
    void EmitRipJmpSlot(size_t idx) {
        // FF 25 disp32
        int32_t disp = static_cast<int32_t>(SlotVa(idx) - (CurVa() + 6));
        Emit({0xFF, 0x25});
        EmitI32(disp);
    }
    void EmitMovRaxMemSlot(size_t idx) {
        // 48 8B 05 disp32
        int32_t disp = static_cast<int32_t>(SlotVa(idx) - (CurVa() + 7));
        Emit({0x48, 0x8B, 0x05});
        EmitI32(disp);
    }

    void EmitSaveRegsAndXmm() {
        Emit({0x9C});                               // pushfq
        Emit({0x50, 0x51, 0x52, 0x41, 0x50, 0x41, 0x51, 0x41, 0x52, 0x41, 0x53}); // push rax..r11
        Emit({0x55});                               // push rbp
        Emit({0x48, 0x89, 0xE5});                   // mov rbp, rsp
        Emit({0x48, 0x83, 0xE4, 0xF0});             // and rsp, -16
        Emit({0x48, 0x81, 0xEC, 0x80, 0x00, 0x00, 0x00}); // sub rsp, 0x80
        Emit({0x0F, 0x29, 0x44, 0x24, 0x20});       // movaps [rsp+0x20], xmm0
        Emit({0x0F, 0x29, 0x4C, 0x24, 0x30});       // movaps [rsp+0x30], xmm1
        Emit({0x0F, 0x29, 0x54, 0x24, 0x40});       // movaps [rsp+0x40], xmm2
        Emit({0x0F, 0x29, 0x5C, 0x24, 0x50});       // movaps [rsp+0x50], xmm3
        Emit({0x0F, 0x29, 0x64, 0x24, 0x60});       // movaps [rsp+0x60], xmm4
        Emit({0x0F, 0x29, 0x6C, 0x24, 0x70});       // movaps [rsp+0x70], xmm5
    }

    void EmitRestoreXmmAndVolExceptRax() {
        Emit({0x0F, 0x28, 0x44, 0x24, 0x20});       // movaps xmm0, [rsp+0x20]
        Emit({0x0F, 0x28, 0x4C, 0x24, 0x30});       // movaps xmm1, [rsp+0x30]
        Emit({0x0F, 0x28, 0x54, 0x24, 0x40});       // movaps xmm2, [rsp+0x40]
        Emit({0x0F, 0x28, 0x5C, 0x24, 0x50});       // movaps xmm3, [rsp+0x50]
        Emit({0x0F, 0x28, 0x64, 0x24, 0x60});       // movaps xmm4, [rsp+0x60]
        Emit({0x0F, 0x28, 0x6C, 0x24, 0x70});       // movaps xmm5, [rsp+0x70]
        Emit({0x48, 0x89, 0xEC});                   // mov rsp, rbp
        Emit({0x5D});                               // pop rbp
        Emit({0x41, 0x5B, 0x41, 0x5A, 0x41, 0x59, 0x41, 0x58, 0x5A, 0x59}); // pop r11..rcx
    }
};

std::vector<uint8_t> BuildTrampolineOL1(uint64_t page_base) {
    TrampBuilder b(page_base, TRAMP_OFF_OL1);
    b.EmitSaveRegsAndXmm();
    b.Emit({0x89, 0xF9});                           // mov ecx, edi (bot_idx)
    b.Emit({0x4C, 0x89, 0xEA});                     // mov rdx, r13 (ServerPlayer*)
    b.EmitRipCallSlot(PTR_FN_FOOT_SPAWN);
    b.EmitRestoreXmmAndVolExceptRax();
    b.Emit({0x85, 0xC0});                           // test eax, eax
    size_t jz_pos = b.buf.size();
    b.Emit({0x74, 0x00});                           // jz ol1_block
    // ol1_allow:
    b.Emit({0x58, 0x9D});                           // pop rax; popfq
    b.EmitMovRaxMemSlot(PTR_GLOBAL_NOW);            // mov rax, [PTR_GLOBAL_NOW]
    b.Emit({0x48, 0x8B, 0x00});                     // mov rax, [rax]
    b.Emit({0x48, 0x3B, 0x01});                     // cmp rax, [rcx]
    size_t jb_pos = b.buf.size();
    b.Emit({0x72, 0x00});                           // jb ol1_block_raw
    b.EmitRipJmpSlot(PTR_RET_OL1_CONT);
    // ol1_block:
    size_t block_pos = b.buf.size();
    b.buf[jz_pos + 1] = static_cast<uint8_t>(block_pos - (jz_pos + 2));
    b.Emit({0x58, 0x9D});                           // pop rax; popfq
    // ol1_block_raw:
    size_t block_raw_pos = b.buf.size();
    b.buf[jb_pos + 1] = static_cast<uint8_t>(block_raw_pos - (jb_pos + 2));
    b.EmitRipJmpSlot(PTR_RET_OL1_BLOCK);
    return b.buf;
}

std::vector<uint8_t> BuildTrampolineOL2(uint64_t page_base) {
    TrampBuilder b(page_base, TRAMP_OFF_OL2);
    b.EmitSaveRegsAndXmm();
    b.Emit({0x49, 0x89, 0xC8});                     // mov r8, rcx (ServerPlayer*)
    b.Emit({0x89, 0xD1});                           // mov ecx, edx (bot_idx)
    b.Emit({0x4C, 0x89, 0xC2});                     // mov rdx, r8
    b.EmitRipCallSlot(PTR_FN_VEH_SPAWN);
    b.EmitRestoreXmmAndVolExceptRax();
    b.Emit({0x85, 0xC0});                           // test eax, eax
    size_t jz_pos = b.buf.size();
    b.Emit({0x74, 0x00});                           // jz ol2_block
    b.Emit({0x58, 0x9D});                           // pop rax; popfq
    b.EmitBytes(ORIG_OL2, SIZE_OL2);
    b.EmitRipJmpSlot(PTR_RET_OL2_CONT);
    size_t block_pos = b.buf.size();
    b.buf[jz_pos + 1] = static_cast<uint8_t>(block_pos - (jz_pos + 2));
    b.Emit({0x58, 0x9D});                           // pop rax; popfq
    b.Emit({0x31, 0xC0, 0xC3});                     // xor eax, eax; ret
    return b.buf;
}

std::vector<uint8_t> BuildTrampolineOL3(uint64_t page_base) {
    TrampBuilder b(page_base, TRAMP_OFF_OL3);
    b.EmitSaveRegsAndXmm();
    b.EmitRipCallSlot(PTR_FN_SECTOR_ADV);
    b.EmitRestoreXmmAndVolExceptRax();
    b.Emit({0x58, 0x9D});                           // pop rax; popfq
    b.EmitBytes(ORIG_OL3, SIZE_OL3);
    b.EmitRipJmpSlot(PTR_RET_OL3_CONT);
    return b.buf;
}

std::vector<uint8_t> BuildTrampolineOL4(uint64_t page_base) {
    TrampBuilder b(page_base, TRAMP_OFF_OL4);
    b.EmitSaveRegsAndXmm();
    b.EmitRipCallSlot(PTR_FN_TICK);
    b.EmitRestoreXmmAndVolExceptRax();
    b.Emit({0x58, 0x9D});                           // pop rax; popfq
    b.EmitBytes(ORIG_OL4, SIZE_OL4);                // IMPORTANT: mov rax, rsp sees original rsp!
    b.EmitRipJmpSlot(PTR_RET_OL4_CONT);
    return b.buf;
}

std::string SelfDir() {
    char buf[MAX_PATH] = {};
    GetModuleFileNameA(nullptr, buf, MAX_PATH);
    char* slash = std::strrchr(buf, '\\');
    if (slash) *(slash + 1) = '\0';
    return std::string(buf);
}

std::string StateFilePath(DWORD pid) {
    std::ostringstream os;
    os << SelfDir() << "state_" << pid << ".json";
    return os.str();
}

uint64_t FindRemoteModuleBase(DWORD pid, const wchar_t* modName) {
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPMODULE | TH32CS_SNAPMODULE32, pid);
    if (snap == INVALID_HANDLE_VALUE) return 0;
    MODULEENTRY32W me = {};
    me.dwSize = sizeof(me);
    uint64_t base = 0;
    if (Module32FirstW(snap, &me)) {
        do {
            if (_wcsicmp(me.szModule, modName) == 0) {
                base = reinterpret_cast<uint64_t>(me.modBaseAddr);
                break;
            }
        } while (Module32NextW(snap, &me));
    }
    CloseHandle(snap);
    return base;
}

bool ReadMem(HANDLE hp, uint64_t va, void* dst, size_t n) {
    SIZE_T got = 0;
    return ReadProcessMemory(hp, reinterpret_cast<LPCVOID>(va), dst, n, &got) && got == n;
}

bool WriteMem(HANDLE hp, uint64_t va, const void* src, size_t n, bool rwx_protect = false) {
    DWORD oldProt = 0;
    if (rwx_protect) {
        if (!VirtualProtectEx(hp, reinterpret_cast<LPVOID>(va), n, PAGE_EXECUTE_READWRITE, &oldProt)) {
            return false;
        }
    }
    SIZE_T written = 0;
    BOOL ok = WriteProcessMemory(hp, reinterpret_cast<LPVOID>(va), src, n, &written);
    if (rwx_protect) {
        DWORD dummy = 0;
        VirtualProtectEx(hp, reinterpret_cast<LPVOID>(va), n, oldProt, &dummy);
    }
    FlushInstructionCache(hp, reinterpret_cast<LPCVOID>(va), n);
    return ok && written == n;
}

std::vector<uint8_t> MakeHookJumpPatch(uint64_t hook_va, uint64_t slot_va, size_t hook_size) {
    std::vector<uint8_t> p(hook_size, 0x90);
    int32_t disp = static_cast<int32_t>(slot_va - (hook_va + 6));
    p[0] = 0xFF;
    p[1] = 0x25;
    std::memcpy(&p[2], &disp, 4);
    return p;
}

// Resolve remote exports by reading local DLL's EAT offsets + remote base (identical DLL binary)
uint64_t GetRemoteExportOffset(const std::string& dllPath, const char* exportName) {
    HMODULE hMod = LoadLibraryExA(dllPath.c_str(), nullptr, DONT_RESOLVE_DLL_REFERENCES);
    if (!hMod) return 0;
    FARPROC proc = GetProcAddress(hMod, exportName);
    uint64_t off = proc ? (reinterpret_cast<uint64_t>(proc) - reinterpret_cast<uint64_t>(hMod)) : 0;
    FreeLibrary(hMod);
    return off;
}

bool InjectDllRemote(HANDLE hp, const std::string& dllPath) {
    void* remPath = VirtualAllocEx(hp, nullptr, dllPath.size() + 1, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if (!remPath) return false;
    SIZE_T w = 0;
    if (!WriteProcessMemory(hp, remPath, dllPath.c_str(), dllPath.size() + 1, &w)) {
        VirtualFreeEx(hp, remPath, 0, MEM_RELEASE);
        return false;
    }
    HMODULE k32 = GetModuleHandleW(L"kernel32.dll");
    auto loadLib = reinterpret_cast<LPTHREAD_START_ROUTINE>(reinterpret_cast<void*>(GetProcAddress(k32, "LoadLibraryA")));
    HANDLE ht = CreateRemoteThread(hp, nullptr, 0, loadLib, remPath, 0, nullptr);
    if (!ht) {
        VirtualFreeEx(hp, remPath, 0, MEM_RELEASE);
        return false;
    }
    WaitForSingleObject(ht, 15000);
    DWORD exitCode = 0;
    GetExitCodeThread(ht, &exitCode);
    CloseHandle(ht);
    VirtualFreeEx(hp, remPath, 0, MEM_RELEASE);
    return exitCode != 0;
}

bool ParseJsonU64(const std::string& json, const char* key, uint64_t& out) {
    std::string pat = std::string("\"") + key + "\":";
    size_t pos = json.find(pat);
    if (pos == std::string::npos) return false;
    pos += pat.size();
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\"')) pos++;
    out = std::strtoull(json.c_str() + pos, nullptr, 0);
    return out != 0;
}

bool ReadStateFile(DWORD pid, uint64_t& dllBase, uint64_t& trampBase, uint64_t& sharedVa) {
    std::ifstream ifs(StateFilePath(pid));
    if (!ifs) return false;
    std::ostringstream ss;
    ss << ifs.rdbuf();
    std::string s = ss.str();
    return ParseJsonU64(s, "dll_base", dllBase) &&
           ParseJsonU64(s, "tramp_base", trampBase) &&
           ParseJsonU64(s, "shared_va", sharedVa);
}

int CmdVerifyOffline(const char* textBinPath, const char* trampOutPath) {
    std::ifstream ifs(textBinPath, std::ios::binary);
    if (!ifs) {
        std::printf("[FAIL] Cannot open %s\n", textBinPath);
        return 1;
    }
    std::vector<uint8_t> text((std::istreambuf_iterator<char>(ifs)), std::istreambuf_iterator<char>());
    struct Check { const char* name; uintptr_t rva; const uint8_t* exp; size_t sz; };
    Check checks[] = {
        {"OL1_FootSpawn", HOOK_OL1_RVA, ORIG_OL1, SIZE_OL1},
        {"OL2_VehSpawn",  HOOK_OL2_RVA, ORIG_OL2, SIZE_OL2},
        {"OL3_SectorAdv", HOOK_OL3_RVA, ORIG_OL3, SIZE_OL3},
        {"OL4_FrameTick", HOOK_OL4_RVA, ORIG_OL4, SIZE_OL4},
    };
    for (const auto& c : checks) {
        size_t off = (BF1BOT_DEFAULT_BASE + c.rva) - BF1BOT_TEXT_BASE;
        if (off + c.sz > text.size()) {
            std::printf("[FAIL] %s offset out of range\n", c.name);
            return 1;
        }
        if (std::memcmp(&text[off], c.exp, c.sz) != 0) {
            std::printf("[FAIL] %s signature mismatch at 0x%llX\n", c.name, static_cast<unsigned long long>(BF1BOT_DEFAULT_BASE + c.rva));
            return 1;
        }
        std::printf("[PASS] %s verified (%zu bytes @ 0x%llX)\n", c.name, c.sz, static_cast<unsigned long long>(BF1BOT_DEFAULT_BASE + c.rva));
    }

    uint64_t dummy_page = 0x1215140000ULL;
    std::vector<uint8_t> page(TRAMP_PAGE_SIZE, 0xCC);
    auto t1 = BuildTrampolineOL1(dummy_page);
    auto t2 = BuildTrampolineOL2(dummy_page);
    auto t3 = BuildTrampolineOL3(dummy_page);
    auto t4 = BuildTrampolineOL4(dummy_page);
    std::memcpy(&page[TRAMP_OFF_OL1], t1.data(), t1.size());
    std::memcpy(&page[TRAMP_OFF_OL2], t2.data(), t2.size());
    std::memcpy(&page[TRAMP_OFF_OL3], t3.data(), t3.size());
    std::memcpy(&page[TRAMP_OFF_OL4], t4.data(), t4.size());
    std::printf("[PASS] Trampolines encoded: OL1=%zuB OL2=%zuB OL3=%zuB OL4=%zuB\n", t1.size(), t2.size(), t3.size(), t4.size());
    if (trampOutPath) {
        std::ofstream ofs(trampOutPath, std::ios::binary);
        ofs.write(reinterpret_cast<const char*>(page.data()), static_cast<std::streamsize>(page.size()));
        std::printf("[PASS] Wrote %s\n", trampOutPath);
    }
    return 0;
}

int CmdInject(DWORD pid, int enableVal) {
    std::string dllPath = SelfDir() + "bf1_onelife_breakthrough.dll";
    HANDLE hp = OpenProcess(PROCESS_ALL_ACCESS, FALSE, pid);
    if (!hp) {
        std::printf("[FAIL] OpenProcess(%lu) error=%lu\n", pid, GetLastError());
        return 1;
    }

    uint64_t botBase = FindRemoteModuleBase(pid, L"bf1bot.dll");
    if (!botBase) {
        std::printf("[FAIL] bf1bot.dll not loaded in PID %lu\n", pid);
        CloseHandle(hp);
        return 1;
    }

    // Verify slots & orig bytes before modifying anything
    struct HookSite { const char* name; uintptr_t rva; uintptr_t slot_rva; const uint8_t* orig; size_t sz; };
    HookSite sites[] = {
        {"OL1_FootSpawn", HOOK_OL1_RVA, SLOT_OL1_RVA, ORIG_OL1, SIZE_OL1},
        {"OL2_VehSpawn",  HOOK_OL2_RVA, SLOT_OL2_RVA, ORIG_OL2, SIZE_OL2},
        {"OL3_SectorAdv", HOOK_OL3_RVA, SLOT_OL3_RVA, ORIG_OL3, SIZE_OL3},
        {"OL4_FrameTick", HOOK_OL4_RVA, SLOT_OL4_RVA, ORIG_OL4, SIZE_OL4},
    };
    for (const auto& s : sites) {
        uint8_t cur[32] = {};
        uint64_t slotVal = 0;
        if (!ReadMem(hp, botBase + s.rva, cur, s.sz) || std::memcmp(cur, s.orig, s.sz) != 0) {
            std::printf("[FAIL] Hook %s orig bytes mismatch at 0x%llX\n", s.name, static_cast<unsigned long long>(botBase + s.rva));
            CloseHandle(hp);
            return 1;
        }
        if (!ReadMem(hp, botBase + s.slot_rva, &slotVal, 8) || slotVal != 0) {
            std::printf("[FAIL] Slot 0x%llX is non-zero (0x%llX)\n", static_cast<unsigned long long>(botBase + s.slot_rva), static_cast<unsigned long long>(slotVal));
            CloseHandle(hp);
            return 1;
        }
    }

    uint64_t dllBase = FindRemoteModuleBase(pid, L"bf1_onelife_breakthrough.dll");
    if (!dllBase) {
        if (!InjectDllRemote(hp, dllPath)) {
            std::printf("[FAIL] LoadLibraryA failed for %s\n", dllPath.c_str());
            CloseHandle(hp);
            return 1;
        }
        dllBase = FindRemoteModuleBase(pid, L"bf1_onelife_breakthrough.dll");
        if (!dllBase) {
            std::printf("[FAIL] DLL loaded check failed\n");
            CloseHandle(hp);
            return 1;
        }
    }

    uint64_t offShared    = GetRemoteExportOffset(dllPath, "g_ol_shared");
    uint64_t offFoot      = GetRemoteExportOffset(dllPath, "OL_ShouldAllowBotSpawn");
    uint64_t offVeh       = GetRemoteExportOffset(dllPath, "OL_ShouldAllowVehSpawn");
    uint64_t offSector    = GetRemoteExportOffset(dllPath, "OL_OnSectorAdvance");
    uint64_t offTick      = GetRemoteExportOffset(dllPath, "OL_OnServerTick");
    if (!offShared || !offFoot || !offVeh || !offSector || !offTick) {
        std::printf("[FAIL] Missing DLL exports\n");
        CloseHandle(hp);
        return 1;
    }

    uint64_t sharedVa = dllBase + offShared;

    OneLifeSharedState st = {};
    if (!sharedVa || !ReadMem(hp, sharedVa, &st, sizeof(st)) || st.magic != OL_MAGIC) {
        std::printf("[FAIL] Invalid OneLifeSharedState @ 0x%llX\n", static_cast<unsigned long long>(sharedVa));
        CloseHandle(hp);
        return 1;
    }

    void* trampMem = VirtualAllocEx(hp, nullptr, TRAMP_PAGE_SIZE, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    if (!trampMem) {
        std::printf("[FAIL] VirtualAllocEx trampoline failed\n");
        CloseHandle(hp);
        return 1;
    }
    uint64_t tb = reinterpret_cast<uint64_t>(trampMem);

    uint64_t ptrs[10] = {
        dllBase + offFoot,
        dllBase + offVeh,
        dllBase + offSector,
        dllBase + offTick,
        botBase + RVA_GLOBAL_NOW_TICK,
        botBase + RET_OL1_CONT_RVA,
        botBase + RET_OL1_BLOCK_RVA,
        botBase + RET_OL2_CONT_RVA,
        botBase + RET_OL3_CONT_RVA,
        botBase + RET_OL4_CONT_RVA,
    };
    WriteMem(hp, tb + PTR_TABLE_OFF, ptrs, sizeof(ptrs));

    auto t1 = BuildTrampolineOL1(tb);
    auto t2 = BuildTrampolineOL2(tb);
    auto t3 = BuildTrampolineOL3(tb);
    auto t4 = BuildTrampolineOL4(tb);
    WriteMem(hp, tb + TRAMP_OFF_OL1, t1.data(), t1.size());
    WriteMem(hp, tb + TRAMP_OFF_OL2, t2.data(), t2.size());
    WriteMem(hp, tb + TRAMP_OFF_OL3, t3.data(), t3.size());
    WriteMem(hp, tb + TRAMP_OFF_OL4, t4.data(), t4.size());

    // Write .rdata pointer slots first
    uint64_t targets[4] = {
        tb + TRAMP_OFF_OL1,
        tb + TRAMP_OFF_OL2,
        tb + TRAMP_OFF_OL3,
        tb + TRAMP_OFF_OL4,
    };
    for (int i = 0; i < 4; ++i) {
        if (!WriteMem(hp, botBase + sites[i].slot_rva, &targets[i], 8, true)) {
            std::printf("[FAIL] Failed writing slot %d\n", i);
            CloseHandle(hp);
            return 1;
        }
    }

    // Set initial enable state before activating hooks
    WriteMem(hp, sharedVa + offsetof(OneLifeSharedState, enable), &enableVal, sizeof(enableVal));

    // Patch all 4 hooks
    for (int i = 0; i < 4; ++i) {
        auto jp = MakeHookJumpPatch(botBase + sites[i].rva, botBase + sites[i].slot_rva, sites[i].sz);
        if (!WriteMem(hp, botBase + sites[i].rva, jp.data(), jp.size(), true)) {
            std::printf("[FAIL] Failed patching hook %s\n", sites[i].name);
            CloseHandle(hp);
            return 1;
        }
    }

    // Save state JSON
    std::ofstream ofs(StateFilePath(pid));
    ofs << "{\n"
        << "  \"pid\": " << pid << ",\n"
        << "  \"bf1bot_base\": \"0x" << std::hex << botBase << "\",\n"
        << "  \"dll_base\": \"0x" << std::hex << dllBase << "\",\n"
        << "  \"tramp_base\": \"0x" << std::hex << tb << "\",\n"
        << "  \"shared_va\": \"0x" << std::hex << sharedVa << "\"\n"
        << "}\n";

    std::printf("[OK] PID %lu: Injected bf1_onelife_breakthrough.dll @ 0x%llX, shared=0x%llX, hooks=4/4, enable=%d\n",
                pid, static_cast<unsigned long long>(dllBase),
                static_cast<unsigned long long>(sharedVa), enableVal);
    CloseHandle(hp);
    return 0;
}

int CmdStatus(DWORD pid) {
    uint64_t dllBase = 0, trampBase = 0, sharedVa = 0;
    if (!ReadStateFile(pid, dllBase, trampBase, sharedVa)) {
        std::printf("[FAIL] No state file for PID %lu\n", pid);
        return 1;
    }
    HANDLE hp = OpenProcess(PROCESS_VM_READ | PROCESS_QUERY_INFORMATION, FALSE, pid);
    if (!hp) {
        std::printf("[FAIL] OpenProcess(%lu) error=%lu\n", pid, GetLastError());
        return 1;
    }
    uint64_t botBase = FindRemoteModuleBase(pid, L"bf1bot.dll");
    OneLifeSharedState st = {};
    if (!botBase || !ReadMem(hp, sharedVa, &st, sizeof(st))) {
        std::printf("[FAIL] Cannot read remote OneLifeSharedState\n");
        CloseHandle(hp);
        return 1;
    }

    const uintptr_t rvas[4] = {HOOK_OL1_RVA, HOOK_OL2_RVA, HOOK_OL3_RVA, HOOK_OL4_RVA};
    int hooked = 0;
    for (int i = 0; i < 4; ++i) {
        uint8_t b2[2] = {};
        if (ReadMem(hp, botBase + rvas[i], b2, 2) && b2[0] == 0xFF && b2[1] == 0x25) hooked++;
    }

    const char* hnames[] = {"WAIT_DEPLOY", "ALIVE", "PERMADEAD"};
    const char* hs = (st.human_state >= 0 && st.human_state <= 2) ? hnames[st.human_state] : "UNKNOWN";

    std::printf("=== OneLife Breakthrough Status (PID=%lu) ===\n", pid);
    std::printf("  magic=0x%08X (%s) ver=%u hooks=%d/4 enable=%d mode_active=%d game_mode=%d active_calls=%ld\n",
                st.magic, (st.magic == OL_MAGIC ? "OK" : "BAD"), st.version,
                hooked, st.enable, st.mode_active, st.game_mode, st.active_calls);
    std::printf("  sector=%d tickets=%d bots=%u opening=%u respawn_unlocked=%u human_team=%d human_state=%s round_end=%u\n",
                st.sector_number, st.attacker_tickets, st.bot_count,
                st.opening_players, st.respawn_unlocked,
                st.human_team, hs, st.round_end_triggered);
    std::printf("  Attackers(T1): alive=%u wait=%u permadead=%u | Defenders(T2): alive=%u wait=%u permadead=%u\n",
                st.att_alive, st.att_wait, st.att_permadead,
                st.def_alive, st.def_wait, st.def_permadead);
    std::printf("  Counters: ticks=%llu foot_blocked=%llu veh_blocked=%llu sector_resets=%llu defeat_triggers=%llu\n",
                static_cast<unsigned long long>(st.tick_count),
                static_cast<unsigned long long>(st.foot_spawns_blocked),
                static_cast<unsigned long long>(st.veh_spawns_blocked),
                static_cast<unsigned long long>(st.sector_resets),
                static_cast<unsigned long long>(st.defeat_triggers));
    CloseHandle(hp);
    return 0;
}

int CmdSetIntField(DWORD pid, size_t off, int32_t val, const char* label) {
    uint64_t dllBase = 0, trampBase = 0, sharedVa = 0;
    if (!ReadStateFile(pid, dllBase, trampBase, sharedVa)) {
        std::printf("[FAIL] No state file for PID %lu\n", pid);
        return 1;
    }
    HANDLE hp = OpenProcess(PROCESS_VM_OPERATION | PROCESS_VM_WRITE, FALSE, pid);
    if (!hp) return 1;
    bool ok = WriteMem(hp, sharedVa + off, &val, sizeof(val));
    CloseHandle(hp);
    if (!ok) {
        std::printf("[FAIL] Write %s failed\n", label);
        return 1;
    }
    std::printf("[OK] PID %lu: %s = %d\n", pid, label, val);
    return 0;
}

int CmdRollback(DWORD pid) {
    uint64_t dllBase = 0, trampBase = 0, sharedVa = 0;
    if (!ReadStateFile(pid, dllBase, trampBase, sharedVa)) {
        std::printf("[SKIP] No state file for PID %lu\n", pid);
        return 0;
    }
    HANDLE hp = OpenProcess(PROCESS_ALL_ACCESS, FALSE, pid);
    if (!hp) {
        std::printf("[FAIL] OpenProcess(%lu) error=%lu\n", pid, GetLastError());
        return 1;
    }
    uint64_t botBase = FindRemoteModuleBase(pid, L"bf1bot.dll");
    if (!botBase) {
        CloseHandle(hp);
        return 1;
    }

    int32_t disable = 0;
    WriteMem(hp, sharedVa + offsetof(OneLifeSharedState, enable), &disable, sizeof(disable));

    // Restore original hook bytes
    WriteMem(hp, botBase + HOOK_OL1_RVA, ORIG_OL1, SIZE_OL1, true);
    WriteMem(hp, botBase + HOOK_OL2_RVA, ORIG_OL2, SIZE_OL2, true);
    WriteMem(hp, botBase + HOOK_OL3_RVA, ORIG_OL3, SIZE_OL3, true);
    WriteMem(hp, botBase + HOOK_OL4_RVA, ORIG_OL4, SIZE_OL4, true);

    // ActiveCallGuard drain before clearing slots / freeing trampoline
    for (int i = 0; i < 60; ++i) {
        long active = 0;
        if (ReadMem(hp, sharedVa + offsetof(OneLifeSharedState, active_calls), &active, sizeof(active)) && active == 0) {
            break;
        }
        Sleep(25);
    }
    Sleep(50);

    uint64_t zero = 0;
    WriteMem(hp, botBase + SLOT_OL1_RVA, &zero, 8, true);
    WriteMem(hp, botBase + SLOT_OL2_RVA, &zero, 8, true);
    WriteMem(hp, botBase + SLOT_OL3_RVA, &zero, 8, true);
    WriteMem(hp, botBase + SLOT_OL4_RVA, &zero, 8, true);

    if (trampBase) {
        VirtualFreeEx(hp, reinterpret_cast<LPVOID>(trampBase), 0, MEM_RELEASE);
    }
    std::remove(StateFilePath(pid).c_str());
    CloseHandle(hp);
    std::printf("[OK] PID %lu: Rolled back all 4 OneLife hooks cleanly.\n", pid);
    return 0;
}

} // namespace

int main(int argc, char** argv) {
    if (argc < 2) {
        std::printf("Usage: OneLifeLoader <inject|status|enable|reset-forces|rollback|verify-offline> ...\n");
        return 1;
    }
    std::string cmd = argv[1];
    if (cmd == "verify-offline") {
        if (argc < 3) return 1;
        return CmdVerifyOffline(argv[2], argc >= 4 ? argv[3] : nullptr);
    }

    DWORD pid = 0;
    int enableVal = 1;
    int levelArg = -1;
    for (int i = 2; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--pid" && i + 1 < argc) {
            pid = static_cast<DWORD>(std::strtoul(argv[++i], nullptr, 10));
        } else if (a == "--enable" && i + 1 < argc) {
            enableVal = std::atoi(argv[++i]);
        } else if (levelArg < 0 && (a == "0" || a == "1")) {
            levelArg = std::atoi(a.c_str());
        }
    }
    if (pid == 0) {
        std::printf("[FAIL] Missing --pid <PID>\n");
        return 1;
    }

    if (cmd == "inject")       return CmdInject(pid, enableVal);
    if (cmd == "status")       return CmdStatus(pid);
    if (cmd == "enable")       return CmdSetIntField(pid, offsetof(OneLifeSharedState, enable), levelArg >= 0 ? levelArg : 1, "enable");
    if (cmd == "reset-forces") return CmdSetIntField(pid, offsetof(OneLifeSharedState, force_reset_req), 1, "force_reset_req");
    if (cmd == "rollback")     return CmdRollback(pid);

    std::printf("[FAIL] Unknown command: %s\n", cmd.c_str());
    return 1;
}
