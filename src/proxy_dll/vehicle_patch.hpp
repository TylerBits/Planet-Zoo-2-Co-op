#pragma once

#include <cstddef>
#include <cstdint>

namespace pz2 {

// Removes or restores the car-specific forced boundary / auto-brake gate inside
// CarPhysicsComponentManager (the 4..25 m lookahead physics sweep and habitat/keep-out
// spatial volume stop/teleport), while leaving real Havok/Cobra rigidbody wall collisions intact.
bool setVehicleForcedBoundariesRemoved(bool remove);
bool isVehicleForcedBoundariesRemoved();

// Scales player-controlled vehicle max linear speed and drive torque natively inside
// CarPhysicsComponentManager's drivetrain step (0.50x .. 2.50x) without SetTransform fighting.
bool setVehicleSpeedMultiplier(float mult);
float getVehicleSpeedMultiplier();

// Removes or restores the 1-outpost placement cap (`bMultipleOutposts`, bit 35) in
// PlanetZoo2.exe's placement-validation result handler so players can build unlimited
// Research Outposts / Vehicle Stations.
bool setMultipleOutpostsAllowed(bool allow);
bool isMultipleOutpostsAllowed();
void startOutpostPatch();

// Installs the XINPUT1_4.dll Ordinal 2 (XInputGetState) passthrough hook used exclusively
// during automated live tests to drive forward throttle deterministically without desktop focus.
void installAutotestInputHook();
void setAutotestDriveThrottle(bool active);

// Pure buffer helpers exposed for selftest.cpp: locate the unique binary signatures inside
// [data, data + size) and apply or restore each patch.
bool patchVehicleBoundsInBuffer(std::uint8_t* data, std::size_t size, bool remove);
bool patchMultipleOutpostsInBuffer(std::uint8_t* data, std::size_t size, bool allow);
std::size_t findVehicleDrivetrainCallInBuffer(const std::uint8_t* data, std::size_t size);

} // namespace pz2
