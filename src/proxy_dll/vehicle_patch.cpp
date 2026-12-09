#include "vehicle_patch.hpp"

#include "diag.hpp"
#include "steam_p2p.hpp"

#include <windows.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>
#include <limits>
#include <mutex>
#include <string>

namespace pz2 {

namespace {

// Inside CarPhysicsComponentManager's obstacle-avoidance & keep-out check (PlanetZoo2.exe):
//   45 38 81 F1 00 00 00   cmp byte ptr [r9+0F1h], r8b
//   0F 85 <rel32>          jne +rel32   (early return when auto-brake/keep-out is disabled; e.g. +0x63F or +0x630)
//
// Replacing the 2-byte `0F 85` (`jne rel32`) with `90 E9` (`nop; jmp rel32`) while preserving the
// existing 4-byte `rel32` displacement skips:
//   1. The 4..25 m lookahead physics sweep that cuts throttle and slams auto-brakes meters before walls/props/animals.
//   2. The spatial/habitat keep-out volume check that brakes 4+ m before habitat walls or teleports the car to spawn.
// Real physical chassis rigidbody collisions in MainPhysicsWorld remain untouched.
constexpr std::array<std::uint8_t, 7> kPrefixBytes = {0x45, 0x38, 0x81, 0xF1, 0x00, 0x00, 0x00};
constexpr std::array<std::uint8_t, 2> kOriginalBranchOp = {0x0F, 0x85};
constexpr std::array<std::uint8_t, 2> kPatchedBranchOp = {0x90, 0xE9};
constexpr std::size_t kBranchInstrLen = 6; // 2-byte opcode + 4-byte rel32
constexpr std::size_t kPatternLen = kPrefixBytes.size() + kBranchInstrLen;
constexpr std::int32_t kMinSkipRel32 = 0x200;
constexpr std::int32_t kMaxSkipRel32 = 0x2000;

// Inside CarPhysicsComponentManager's per-car physics step (PlanetZoo2.exe):
//   48 8D 95 10 01 00 00   lea rdx, [rbp+110h]     (StepCtx*, where *(void**)rdx == CarInstance*)
//   44 88 A7 B4 01 00 00   mov [rdi+1B4h], r12b
//   49 8B CD               mov rcx, r13            (CarPhysicsComponentManager*)
//   E8 <rel32>             call UpdateDrivetrain(mgr, stepCtx, throttle)
//
// Hooking this single 5-byte call site lets us scale the physics body's maxLinearSpeed ([body+0x14C])
// from the vehicle's immutable baseMaxForwardSpeed/baseMaxReverseSpeed ([car+0x180]/[car+0x184])
// and scale wheel driveTorque ([car+0x54]) natively inside the physics step — zero SetTransform jitter.
constexpr std::array<std::uint8_t, 18> kDrivetrainPrefixBytes = {
    0x48, 0x8D, 0x95, 0x10, 0x01, 0x00, 0x00,
    0x44, 0x88, 0xA7, 0xB4, 0x01, 0x00, 0x00,
    0x49, 0x8B, 0xCD,
    0xE8};
constexpr std::size_t kDrivetrainPatternLen = kDrivetrainPrefixBytes.size() + 4; // + rel32

using UpdateDrivetrainFn = void (*)(void* mgr, void* stepCtx, float throttle);

// Inside the placement-validation result handler (PlanetZoo2.exe, RVA 0x4E7830, case 0x45 = MultipleOutposts):
//   0x4E7B59: 48 B8 00 00 00 00 08 00 00 00   mov rax, 0x0000000800000000  (bMultipleOutposts bit 35)
//   0x4E7B63: E9 04 FF FF FF                  jmp 0x4E7A6C  (ORs bit 35 into [rdx+0x8E8], sets fail bit 0)
//
// Replacing the 5-byte `jmp 0x4E7A6C` with `E9 7D 05 00 00` (`jmp 0x4E80E5`) routes MultipleOutposts
// directly to the valid-result epilogue (`mov al, 1; bts [rdx+0x8F0], 1; mov al, 1; ret`), clearing
// the `bMultipleOutposts` failure reason and allowing unlimited Research Outposts / Vehicle Stations.
constexpr std::array<std::uint8_t, 10> kOutpostPrefixBytes = {
    0x48, 0xB8, 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00};
constexpr std::array<std::uint8_t, 5> kOutpostOrigJmp = {0xE9, 0x04, 0xFF, 0xFF, 0xFF};
constexpr std::array<std::uint8_t, 5> kOutpostPatchedJmp = {0xE9, 0x7D, 0x05, 0x00, 0x00};
constexpr std::size_t kOutpostPatternLen = kOutpostPrefixBytes.size() + kOutpostOrigJmp.size();

std::mutex g_patchMutex;
std::uint8_t* g_branchSite = nullptr;
bool g_scanned = false;
std::atomic<bool> g_removed{false};

std::uint8_t* g_outpostSite = nullptr;
bool g_outpostScanned = false;
std::atomic<bool> g_multipleOutpostsAllowed{false};

std::uint8_t* g_drivetrainCallSite = nullptr; // points to the 0xE8 opcode byte
bool g_drivetrainScanned = false;
bool g_drivetrainHooked = false;
std::uint8_t* g_drivetrainThunk = nullptr;
UpdateDrivetrainFn g_origUpdateDrivetrain = nullptr;
std::atomic<float> g_vehicleSpeedMult{1.0f};
std::atomic<std::uint8_t*> g_dragConfigPtr{nullptr};
float g_origFwdDrag = 0.0f;
float g_origRevDrag = 0.0f;

struct WheelOmegaCacheEntry {
    float* data = nullptr;
    std::size_t count = 0;
    float orig[16] = {};
};
std::mutex g_omegaCacheMutex;
std::array<WheelOmegaCacheEntry, 32> g_omegaCache{};
std::size_t g_omegaCacheNext = 0;

// Locate the single unique occurrence of kPrefixBytes followed by either `0F 85 <rel32>` or
// `90 E9 <rel32>` where `rel32` is a forward jump in [kMinSkipRel32, kMaxSkipRel32].
std::uint8_t* findUniqueBranchSite(std::uint8_t* data, std::size_t size) {
    if (data == nullptr || size < kPatternLen) {
        return nullptr;
    }
    std::uint8_t* found = nullptr;
    const std::size_t limit = size - kPatternLen;
    for (std::size_t i = 0; i <= limit; ++i) {
        if (data[i] != kPrefixBytes[0]) {
            continue;
        }
        if (std::memcmp(data + i, kPrefixBytes.data(), kPrefixBytes.size()) != 0) {
            continue;
        }
        std::uint8_t* branch = data + i + kPrefixBytes.size();
        const bool isOrig = std::memcmp(branch, kOriginalBranchOp.data(), kOriginalBranchOp.size()) == 0;
        const bool isPatched = std::memcmp(branch, kPatchedBranchOp.data(), kPatchedBranchOp.size()) == 0;
        if (!isOrig && !isPatched) {
            continue;
        }
        std::int32_t rel32 = 0;
        std::memcpy(&rel32, branch + 2, sizeof(rel32));
        if (rel32 < kMinSkipRel32 || rel32 > kMaxSkipRel32) {
            continue;
        }
        if (found != nullptr) {
            return nullptr; // ambiguous match: refuse to patch
        }
        found = branch;
    }
    return found;
}

// Locate the single unique occurrence of kDrivetrainPrefixBytes + <rel32>; returns pointer to the 0xE8 opcode.
std::uint8_t* findUniqueDrivetrainCallSite(std::uint8_t* data, std::size_t size) {
    if (data == nullptr || size < kDrivetrainPatternLen) {
        return nullptr;
    }
    std::uint8_t* found = nullptr;
    const std::size_t limit = size - kDrivetrainPatternLen;
    for (std::size_t i = 0; i <= limit; ++i) {
        if (data[i] != kDrivetrainPrefixBytes[0]) {
            continue;
        }
        if (std::memcmp(data + i, kDrivetrainPrefixBytes.data(), kDrivetrainPrefixBytes.size()) != 0) {
            continue;
        }
        std::uint8_t* callOp = data + i + kDrivetrainPrefixBytes.size() - 1;
        if (found != nullptr) {
            return nullptr; // ambiguous match: refuse to patch
        }
        found = callOp;
    }
    return found;
}

std::uint8_t* locateExeDrivetrainCallSite() {
    if (g_drivetrainScanned) {
        return g_drivetrainCallSite;
    }
    g_drivetrainScanned = true;
    const HMODULE exe = GetModuleHandleW(nullptr);
    if (exe == nullptr) {
        return nullptr;
    }
    auto* base = reinterpret_cast<std::uint8_t*>(exe);
    const auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) {
        return nullptr;
    }
    const auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) {
        return nullptr;
    }
    const auto* sec = IMAGE_FIRST_SECTION(nt);
    std::uint8_t* uniqueHit = nullptr;
    for (WORD i = 0; i < nt->FileHeader.NumberOfSections; ++i, ++sec) {
        if ((sec->Characteristics & IMAGE_SCN_MEM_EXECUTE) == 0) {
            continue;
        }
        const std::size_t secSize = sec->Misc.VirtualSize != 0 ? sec->Misc.VirtualSize : sec->SizeOfRawData;
        if (secSize < kDrivetrainPatternLen) {
            continue;
        }
        std::uint8_t* hit = findUniqueDrivetrainCallSite(base + sec->VirtualAddress, secSize);
        if (hit != nullptr) {
            if (uniqueHit != nullptr) {
                diagLog("vehicle_patch: ambiguous drivetrain call signature across executable sections; skipping");
                return nullptr;
            }
            uniqueHit = hit;
        }
    }
    g_drivetrainCallSite = uniqueHit;
    if (g_drivetrainCallSite != nullptr) {
        const auto rva = static_cast<std::uintptr_t>(g_drivetrainCallSite - base);
        char buf[112];
        std::snprintf(buf, sizeof(buf), "vehicle_patch: located CarPhysics drivetrain call at RVA 0x%llx",
                      static_cast<unsigned long long>(rva));
        diagLog(buf);
    } else {
        diagLog("vehicle_patch: drivetrain call signature not found in PlanetZoo2.exe");
    }
    return g_drivetrainCallSite;
}

// Fallback: locate an unused >= 18-byte 0xCC (int3) alignment cave inside the same executable
// section as `nearAddr` and write the 14-byte jump thunk at +2 bytes (leaving 2 leading 0xCC
// bytes intact so any preceding instruction's trailing byte can never be touched).
std::uint8_t* writeThunkInCodeCave(std::uint8_t* nearAddr, void* targetFn) {
    MEMORY_BASIC_INFORMATION mbi{};
    if (VirtualQuery(nearAddr, &mbi, sizeof(mbi)) == 0 || mbi.State != MEM_COMMIT) {
        return nullptr;
    }
    auto* secStart = static_cast<std::uint8_t*>(mbi.BaseAddress);
    auto* secEnd = secStart + mbi.RegionSize;
    constexpr std::size_t kNeedRun = 18;
    std::uint8_t* cave = nullptr;
    std::size_t bestDist = static_cast<std::size_t>(-1);
    std::size_t run = 0;
    for (auto* p = secStart; p < secEnd; ++p) {
        if (*p == 0xCC) {
            ++run;
            if (run == kNeedRun) {
                std::uint8_t* cand = p - kNeedRun + 3; // +2 bytes inside the 0xCC run
                const std::size_t dist =
                    cand >= nearAddr ? static_cast<std::size_t>(cand - nearAddr)
                                     : static_cast<std::size_t>(nearAddr - cand);
                if (dist < bestDist) {
                    bestDist = dist;
                    cave = cand;
                }
            }
        } else {
            run = 0;
        }
    }
    if (cave == nullptr) {
        return nullptr;
    }
    DWORD oldProtect = 0;
    if (!VirtualProtect(cave, 14, PAGE_EXECUTE_READWRITE, &oldProtect)) {
        return nullptr;
    }
    const std::uint8_t jmpOp[6] = {0xFF, 0x25, 0x00, 0x00, 0x00, 0x00};
    const std::uint64_t addr64 = reinterpret_cast<std::uint64_t>(targetFn);
    std::memcpy(cave, jmpOp, sizeof(jmpOp));
    std::memcpy(cave + sizeof(jmpOp), &addr64, sizeof(addr64));
    FlushInstructionCache(GetCurrentProcess(), cave, 14);
    DWORD ignored = 0;
    VirtualProtect(cave, 14, oldProtect, &ignored);
    return cave;
}

// Allocates a 14-byte x64 absolute jump thunk (`FF 25 00 00 00 00 <addr64>`) within ±1.9 GB of `nearAddr`
// so a 5-byte `E8 rel32` call instruction in PlanetZoo2.exe can reach our DLL function cleanly.
std::uint8_t* allocNearJumpThunk(std::uint8_t* nearAddr, void* targetFn) {
    SYSTEM_INFO si{};
    GetSystemInfo(&si);
    const std::uintptr_t gran = si.dwAllocationGranularity != 0 ? si.dwAllocationGranularity : 0x10000;
    const std::uintptr_t center = reinterpret_cast<std::uintptr_t>(nearAddr);
    const std::uintptr_t maxDist = 0x7E000000ull; // ~1.97 GB (within ±2 GB rel32)
    const std::uintptr_t minAddr = center > maxDist ? (center - maxDist) : gran;
    const std::uintptr_t maxAddr = center + maxDist;

    auto tryRegion = [&](std::uintptr_t start, std::uintptr_t end) -> std::uint8_t* {
        std::uintptr_t cur = start;
        while (cur < end) {
            MEMORY_BASIC_INFORMATION mbi{};
            if (VirtualQuery(reinterpret_cast<LPCVOID>(cur), &mbi, sizeof(mbi)) == 0) {
                break;
            }
            const std::uintptr_t regBase = reinterpret_cast<std::uintptr_t>(mbi.BaseAddress);
            const std::uintptr_t regEnd = regBase + mbi.RegionSize;
            if (mbi.State == MEM_FREE) {
                const std::uintptr_t startPos = cur > regBase ? cur : regBase;
                const std::uintptr_t aligned = (startPos + gran - 1) & ~(gran - 1);
                if (aligned + 4096 <= regEnd && aligned < end) {
                    void* mem = VirtualAlloc(reinterpret_cast<LPVOID>(aligned), 4096,
                                             MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE);
                    if (mem != nullptr) {
                        auto* thunk = static_cast<std::uint8_t*>(mem);
                        // jmp qword ptr [rip + 0]
                        const std::uint8_t jmpOp[6] = {0xFF, 0x25, 0x00, 0x00, 0x00, 0x00};
                        const std::uint64_t addr64 = reinterpret_cast<std::uint64_t>(targetFn);
                        std::memcpy(thunk, jmpOp, sizeof(jmpOp));
                        std::memcpy(thunk + sizeof(jmpOp), &addr64, sizeof(addr64));
                        FlushInstructionCache(GetCurrentProcess(), thunk, 14);
                        DWORD ignored = 0;
                        VirtualProtect(thunk, 4096, PAGE_EXECUTE_READ, &ignored);
                        return thunk;
                    }
                }
            }
            if (regEnd <= cur) {
                break;
            }
            cur = regEnd;
        }
        return nullptr;
    };

    if (auto* thunk = tryRegion(center + gran, maxAddr)) {
        return thunk;
    }
    if (auto* thunk = tryRegion(minAddr, center)) {
        return thunk;
    }
    return writeThunkInCodeCave(nearAddr, targetFn);
}

void hookedUpdateDrivetrain(void* mgr, void* stepCtx, float throttle) {
    const float mult = g_vehicleSpeedMult.load(std::memory_order_acquire);
    std::uint8_t* car = (stepCtx != nullptr) ? *reinterpret_cast<std::uint8_t**>(stepCtx) : nullptr;
    const bool playerControlled = (car != nullptr) && (car[0xF0] != 0);

    // For mult > 1.0x, temporarily lengthen the active gear ratio ([car+0x58] /= mult) during
    // UpdateDrivetrain so the engine RPM rev-limiter scales up with target top speed instead of
    // cutting torque early at the vanilla redline (~19.3 m/s).
    float origGearRatio = 0.0f;
    bool scaledGear = false;
    if (playerControlled && mult > 1.001f) {
        auto* gearRatio = reinterpret_cast<float*>(car + 0x58);
        origGearRatio = *gearRatio;
        if (std::isfinite(origGearRatio) && std::fabs(origGearRatio) > 0.01f) {
            *gearRatio = origGearRatio / mult;
            scaledGear = true;
        }
    }

    if (g_origUpdateDrivetrain != nullptr) {
        g_origUpdateDrivetrain(mgr, stepCtx, throttle);
    }

    if (!playerControlled) {
        return;
    }
    if (scaledGear) {
        *reinterpret_cast<float*>(car + 0x58) = origGearRatio;
    }

    // Offset 0x00: CarPhysicsConfig*, where +0xD4 = forwardDragCoeff, +0xD8 = reverseDragCoeff.
    // Aerodynamic drag scales as c_drag * v^2 and balances max tire traction at ~19.3 m/s in vanilla;
    // scaling c_drag by 1 / mult^2 keeps drag at mult * v_vanilla equal to vanilla drag at v_vanilla.
    auto* config = *reinterpret_cast<std::uint8_t**>(car);
    if (config != nullptr) {
        std::uint8_t* cached = g_dragConfigPtr.load(std::memory_order_acquire);
        if (cached == nullptr) {
            const float fDrag = *reinterpret_cast<const float*>(config + 0xD4);
            const float rDrag = *reinterpret_cast<const float*>(config + 0xD8);
            if (std::isfinite(fDrag) && fDrag > 0.0f && fDrag < 1000.0f &&
                std::isfinite(rDrag) && rDrag > 0.0f && rDrag < 1000.0f) {
                g_origFwdDrag = fDrag;
                g_origRevDrag = rDrag;
                g_dragConfigPtr.compare_exchange_strong(cached, config, std::memory_order_release);
                cached = g_dragConfigPtr.load(std::memory_order_acquire);
            }
        }
        if (cached == config) {
            const float dragScale = (mult > 1.001f) ? (1.0f / (mult * mult)) : 1.0f;
            *reinterpret_cast<float*>(config + 0xD4) = g_origFwdDrag * dragScale;
            *reinterpret_cast<float*>(config + 0xD8) = g_origRevDrag * dragScale;
        }
    }

    // Offset 0x68: fArray<float> maxWheelOmegaPerGear (data* at +0x68, uint32 count at +0x70).
    // UpdateWheelAngularVelocity clamps each wheel's angular speed to maxWheelOmegaPerGear[gear],
    // which hard-caps the buggy at ~19.33 m/s in top gear unless scaled by mult.
    auto* omegaData = *reinterpret_cast<float**>(car + 0x68);
    const std::size_t omegaCount = *reinterpret_cast<const std::uint32_t*>(car + 0x70);
    if (omegaData != nullptr && omegaCount > 0 && omegaCount <= 16) {
        std::lock_guard<std::mutex> lock(g_omegaCacheMutex);
        WheelOmegaCacheEntry* entry = nullptr;
        for (auto& e : g_omegaCache) {
            if (e.data == omegaData && e.count == omegaCount) {
                entry = &e;
                break;
            }
        }
        if (entry == nullptr) {
            bool valid = true;
            for (std::size_t i = 0; i < omegaCount; ++i) {
                if (!std::isfinite(omegaData[i]) || std::fabs(omegaData[i]) > 10000.0f) {
                    valid = false;
                    break;
                }
            }
            if (valid) {
                entry = &g_omegaCache[g_omegaCacheNext % g_omegaCache.size()];
                ++g_omegaCacheNext;
                entry->data = omegaData;
                entry->count = omegaCount;
                for (std::size_t i = 0; i < omegaCount; ++i) {
                    entry->orig[i] = omegaData[i];
                }
            }
        }
        if (entry != nullptr) {
            const float omegaScale = (mult > 1.001f) ? mult : 1.0f;
            for (std::size_t i = 0; i < entry->count; ++i) {
                omegaData[i] = entry->orig[i] * omegaScale;
            }
        }
    }

    // Offset 0x08: RigidBody*, Offset 0x30: int32 gear (-1=rev, 0=neutral, >=1=fwd),
    // Offset 0x180: float maxForwardSpeed, Offset 0x184: float maxReverseSpeed,
    // RigidBody + 0x14C: float maxLinearSpeed.
    auto* body = *reinterpret_cast<std::uint8_t**>(car + 0x08);
    if (body != nullptr) {
        const auto gear = *reinterpret_cast<const std::int32_t*>(car + 0x30);
        const float baseMax = *reinterpret_cast<const float*>(car + (gear < 0 ? 0x184 : 0x180));
        if (baseMax > 0.5f && baseMax < 200.0f) {
            *reinterpret_cast<float*>(body + 0x14C) = baseMax * mult;
        }
    }
    // Offset 0x54: float driveTorque per driven wheel (post-gearbox & efficiency).
    // Undo the 1/mult gear-ratio factor and boost wheel torque cleanly for mult > 1.0x.
    if (mult > 1.001f) {
        auto* driveTorque = reinterpret_cast<float*>(car + 0x54);
        const float torqueBoost = scaledGear ? (mult * mult) : mult;
        *driveTorque *= torqueBoost;
    }
}

bool ensureDrivetrainHookInstalledLocked() {
    if (g_drivetrainHooked) {
        return true;
    }
    std::uint8_t* callOp = locateExeDrivetrainCallSite();
    if (callOp == nullptr) {
        return false;
    }
    std::int32_t origRel32 = 0;
    std::memcpy(&origRel32, callOp + 1, sizeof(origRel32));
    std::uint8_t* origTarget = callOp + 5 + origRel32;
    g_origUpdateDrivetrain = reinterpret_cast<UpdateDrivetrainFn>(origTarget);

    if (g_drivetrainThunk == nullptr) {
        g_drivetrainThunk = allocNearJumpThunk(callOp, reinterpret_cast<void*>(&hookedUpdateDrivetrain));
        if (g_drivetrainThunk == nullptr) {
            diagLog("vehicle_patch: failed to allocate near jump thunk for vehicle speed hook");
            return false;
        }
    }
    const std::intptr_t delta = reinterpret_cast<std::intptr_t>(g_drivetrainThunk) -
                                reinterpret_cast<std::intptr_t>(callOp + 5);
    if (delta < (std::numeric_limits<std::int32_t>::min)() ||
        delta > (std::numeric_limits<std::int32_t>::max)()) {
        diagLog("vehicle_patch: near jump thunk out of rel32 range");
        return false;
    }
    const auto newRel32 = static_cast<std::int32_t>(delta);
    DWORD oldProtect = 0;
    if (!VirtualProtect(callOp + 1, sizeof(newRel32), PAGE_EXECUTE_READWRITE, &oldProtect)) {
        diagLog("vehicle_patch: VirtualProtect failed for drivetrain hook (err=" +
                std::to_string(GetLastError()) + ")");
        return false;
    }
    std::memcpy(callOp + 1, &newRel32, sizeof(newRel32));
    FlushInstructionCache(GetCurrentProcess(), callOp, 5);
    DWORD ignored = 0;
    VirtualProtect(callOp + 1, sizeof(newRel32), oldProtect, &ignored);
    g_drivetrainHooked = true;
    diagLog("vehicle_patch: native CarPhysics speed multiplier hook installed");
    return true;
}

// Locate the single unique occurrence of kOutpostPrefixBytes followed by either kOutpostOrigJmp or kOutpostPatchedJmp.
std::uint8_t* findUniqueOutpostSite(std::uint8_t* data, std::size_t size) {
    if (data == nullptr || size < kOutpostPatternLen) {
        return nullptr;
    }
    std::uint8_t* found = nullptr;
    const std::size_t limit = size - kOutpostPatternLen;
    for (std::size_t i = 0; i <= limit; ++i) {
        if (data[i] != kOutpostPrefixBytes[0]) {
            continue;
        }
        if (std::memcmp(data + i, kOutpostPrefixBytes.data(), kOutpostPrefixBytes.size()) != 0) {
            continue;
        }
        std::uint8_t* jmp = data + i + kOutpostPrefixBytes.size();
        const bool isOrig = std::memcmp(jmp, kOutpostOrigJmp.data(), kOutpostOrigJmp.size()) == 0;
        const bool isPatched = std::memcmp(jmp, kOutpostPatchedJmp.data(), kOutpostPatchedJmp.size()) == 0;
        if (!isOrig && !isPatched) {
            continue;
        }
        if (found != nullptr) {
            return nullptr; // ambiguous match: refuse to patch
        }
        found = jmp;
    }
    return found;
}

std::uint8_t* locateExeOutpostSite() {
    if (g_outpostScanned) {
        return g_outpostSite;
    }
    g_outpostScanned = true;
    const HMODULE exe = GetModuleHandleW(nullptr);
    if (exe == nullptr) {
        return nullptr;
    }
    auto* base = reinterpret_cast<std::uint8_t*>(exe);
    const auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) {
        return nullptr;
    }
    const auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) {
        return nullptr;
    }
    const auto* sec = IMAGE_FIRST_SECTION(nt);
    std::uint8_t* uniqueHit = nullptr;
    for (WORD i = 0; i < nt->FileHeader.NumberOfSections; ++i, ++sec) {
        if ((sec->Characteristics & IMAGE_SCN_MEM_EXECUTE) == 0) {
            continue;
        }
        const std::size_t secSize = sec->Misc.VirtualSize != 0 ? sec->Misc.VirtualSize : sec->SizeOfRawData;
        if (secSize < kOutpostPatternLen) {
            continue;
        }
        std::uint8_t* hit = findUniqueOutpostSite(base + sec->VirtualAddress, secSize);
        if (hit != nullptr) {
            if (uniqueHit != nullptr) {
                diagLog("vehicle_patch: ambiguous multiple-outposts signature across executable sections; skipping");
                return nullptr;
            }
            uniqueHit = hit;
        }
    }
    g_outpostSite = uniqueHit;
    if (g_outpostSite != nullptr) {
        const auto rva = static_cast<std::uintptr_t>(g_outpostSite - base);
        char buf[96];
        std::snprintf(buf, sizeof(buf), "vehicle_patch: located bMultipleOutposts gate at RVA 0x%llx",
                      static_cast<unsigned long long>(rva));
        diagLog(buf);
    } else {
        diagLog("vehicle_patch: multiple outposts signature not found in PlanetZoo2.exe");
    }
    return g_outpostSite;
}

std::uint8_t* locateExeBranchSite() {
    if (g_scanned) {
        return g_branchSite;
    }
    g_scanned = true;
    const HMODULE exe = GetModuleHandleW(nullptr);
    if (exe == nullptr) {
        return nullptr;
    }
    auto* base = reinterpret_cast<std::uint8_t*>(exe);
    const auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) {
        return nullptr;
    }
    const auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) {
        return nullptr;
    }
    const auto* sec = IMAGE_FIRST_SECTION(nt);
    std::uint8_t* uniqueHit = nullptr;
    for (WORD i = 0; i < nt->FileHeader.NumberOfSections; ++i, ++sec) {
        if ((sec->Characteristics & IMAGE_SCN_MEM_EXECUTE) == 0) {
            continue;
        }
        const std::size_t secSize = sec->Misc.VirtualSize != 0 ? sec->Misc.VirtualSize : sec->SizeOfRawData;
        if (secSize < kPatternLen) {
            continue;
        }
        std::uint8_t* hit = findUniqueBranchSite(base + sec->VirtualAddress, secSize);
        if (hit != nullptr) {
            if (uniqueHit != nullptr) {
                diagLog("vehicle_patch: ambiguous signature across executable sections; skipping");
                return nullptr;
            }
            uniqueHit = hit;
        }
    }
    g_branchSite = uniqueHit;
    if (g_branchSite != nullptr) {
        const auto rva = static_cast<std::uintptr_t>(g_branchSite - base);
        char buf[96];
        std::snprintf(buf, sizeof(buf), "vehicle_patch: located CarPhysics auto-brake gate at RVA 0x%llx",
                      static_cast<unsigned long long>(rva));
        diagLog(buf);
    } else {
        diagLog("vehicle_patch: signature not found in PlanetZoo2.exe");
    }
    return g_branchSite;
}

// ---- In-process SendInput helper for headless autotest driving ----------------------------------
void sendScanKey(WORD scanCode, bool keyDown) {
    INPUT inp{};
    inp.type = INPUT_KEYBOARD;
    inp.ki.wVk = 0;
    inp.ki.wScan = scanCode;
    inp.ki.dwFlags = KEYEVENTF_SCANCODE | (keyDown ? 0u : KEYEVENTF_KEYUP);
    SendInput(1, &inp, sizeof(inp));
}

HWND findSelfMainWindow() {
    struct Ctx {
        DWORD pid;
        HWND hwnd;
    } ctx{GetCurrentProcessId(), nullptr};
    EnumWindows(
        [](HWND hwnd, LPARAM lp) -> BOOL {
            auto* c = reinterpret_cast<Ctx*>(lp);
            DWORD pid = 0;
            GetWindowThreadProcessId(hwnd, &pid);
            if (pid == c->pid && IsWindowVisible(hwnd)) {
                c->hwnd = hwnd;
                return FALSE;
            }
            return TRUE;
        },
        reinterpret_cast<LPARAM>(&ctx));
    return ctx.hwnd;
}

std::atomic<bool> g_autotestThrottle{false};

} // namespace

bool patchVehicleBoundsInBuffer(std::uint8_t* data, std::size_t size, bool remove) {
    std::uint8_t* branch = findUniqueBranchSite(data, size);
    if (branch == nullptr) {
        return false;
    }
    const auto& target = remove ? kPatchedBranchOp : kOriginalBranchOp;
    std::memcpy(branch, target.data(), target.size());
    return true;
}

std::size_t findVehicleDrivetrainCallInBuffer(const std::uint8_t* data, std::size_t size) {
    auto* mutData = const_cast<std::uint8_t*>(data);
    std::uint8_t* hit = findUniqueDrivetrainCallSite(mutData, size);
    if (hit == nullptr) {
        return static_cast<std::size_t>(-1);
    }
    return static_cast<std::size_t>(hit - mutData);
}

bool setVehicleForcedBoundariesRemoved(bool remove) {
    std::lock_guard<std::mutex> lock(g_patchMutex);
    std::uint8_t* branch = locateExeBranchSite();
    if (branch == nullptr) {
        return false;
    }
    const auto& want = remove ? kPatchedBranchOp : kOriginalBranchOp;
    if (std::memcmp(branch, want.data(), want.size()) == 0) {
        g_removed.store(remove, std::memory_order_release);
        return true;
    }
    DWORD oldProtect = 0;
    if (!VirtualProtect(branch, want.size(), PAGE_EXECUTE_READWRITE, &oldProtect)) {
        diagLog("vehicle_patch: VirtualProtect failed (err=" + std::to_string(GetLastError()) + ")");
        return false;
    }
    std::memcpy(branch, want.data(), want.size());
    FlushInstructionCache(GetCurrentProcess(), branch, want.size());
    DWORD ignored = 0;
    VirtualProtect(branch, want.size(), oldProtect, &ignored);
    g_removed.store(remove, std::memory_order_release);
    diagLog(std::string("vehicle_patch: car-specific forced boundaries ") + (remove ? "REMOVED" : "RESTORED"));
    return true;
}

bool isVehicleForcedBoundariesRemoved() {
    return g_removed.load(std::memory_order_acquire);
}

bool setVehicleSpeedMultiplier(float mult) {
    if (!std::isfinite(mult)) {
        mult = 1.0f;
    }
    if (mult < 0.5f) {
        mult = 0.5f;
    } else if (mult > 2.5f) {
        mult = 2.5f;
    }
    std::lock_guard<std::mutex> lock(g_patchMutex);
    g_vehicleSpeedMult.store(mult, std::memory_order_release);
    if (std::fabs(mult - 1.0f) < 0.001f && !g_drivetrainHooked) {
        return true;
    }
    if (!ensureDrivetrainHookInstalledLocked()) {
        return false;
    }
    char buf[96];
    std::snprintf(buf, sizeof(buf), "vehicle_patch: speed multiplier set to %.2fx", static_cast<double>(mult));
    diagLog(buf);
    return true;
}

float getVehicleSpeedMultiplier() {
    return g_vehicleSpeedMult.load(std::memory_order_acquire);
}

bool patchMultipleOutpostsInBuffer(std::uint8_t* data, std::size_t size, bool allow) {
    std::uint8_t* jmp = findUniqueOutpostSite(data, size);
    if (jmp == nullptr) {
        return false;
    }
    const auto& target = allow ? kOutpostPatchedJmp : kOutpostOrigJmp;
    std::memcpy(jmp, target.data(), target.size());
    return true;
}

bool setMultipleOutpostsAllowed(bool allow) {
    std::lock_guard<std::mutex> lock(g_patchMutex);
    std::uint8_t* jmp = locateExeOutpostSite();
    if (jmp == nullptr) {
        return false;
    }
    const auto& want = allow ? kOutpostPatchedJmp : kOutpostOrigJmp;
    if (std::memcmp(jmp, want.data(), want.size()) == 0) {
        g_multipleOutpostsAllowed.store(allow, std::memory_order_release);
        return true;
    }
    DWORD oldProtect = 0;
    if (!VirtualProtect(jmp, want.size(), PAGE_EXECUTE_READWRITE, &oldProtect)) {
        diagLog("vehicle_patch: VirtualProtect failed for multiple outposts (err=" +
                std::to_string(GetLastError()) + ")");
        return false;
    }
    std::memcpy(jmp, want.data(), want.size());
    FlushInstructionCache(GetCurrentProcess(), jmp, want.size());
    DWORD ignored = 0;
    VirtualProtect(jmp, want.size(), oldProtect, &ignored);
    g_multipleOutpostsAllowed.store(allow, std::memory_order_release);
    diagLog(std::string("vehicle_patch: multiple outposts ") + (allow ? "enabled" : "restored"));
    return true;
}

bool isMultipleOutpostsAllowed() {
    return g_multipleOutpostsAllowed.load(std::memory_order_acquire);
}

void startOutpostPatch() {
    HANDLE h = CreateThread(
        nullptr, 0,
        [](LPVOID) -> DWORD {
            // Wait until the game's main loop has started (past early Steam/DRM init, NET-08) or a 5 s fallback
            // before scanning .text and toggling VirtualProtect.
            for (int i = 0; i < 100; ++i) {
                if (gameQuitting()) {
                    return 0;
                }
                if (steamMainLoopStarted()) {
                    break;
                }
                Sleep(50);
            }
            if (!gameQuitting()) {
                setMultipleOutpostsAllowed(true);
            }
            return 0;
        },
        nullptr, 0, nullptr);
    if (h != nullptr) {
        CloseHandle(h);
    }
}

void installAutotestInputHook() {}

void setAutotestDriveThrottle(bool active) {
    const bool prev = g_autotestThrottle.exchange(active, std::memory_order_acq_rel);
    if (active == prev) {
        return;
    }
    if (active) {
        if (HWND hwnd = findSelfMainWindow()) {
            if (GetForegroundWindow() != hwnd) {
                ShowWindow(hwnd, SW_RESTORE);
                SetForegroundWindow(hwnd);
                Sleep(350);
            }
        }
        sendScanKey(0x11, true); // 'W' scan code down
        Sleep(100);
        if (g_autotestThrottle.load(std::memory_order_acquire)) {
            sendScanKey(0x11, true); // reinforce in case mode transition just completed
        }
    } else {
        sendScanKey(0x11, false); // 'W' scan code up
    }
}

} // namespace pz2
