#pragma once
#include "RustCraft.h"
#include <stdbool.h>
int32_t rc_protocol_version(void);
int32_t rc_world_version(void);
// A null view signals the first interactive title frame before overlay attachment.
typedef void (*RCOverlay)(void *view, bool playing);
int32_t rc_run_client(const char *game, const char *resources, const char *player, RCOverlay overlay);
// 0 split pad, 1 normalized menu pointer, 2 key pulse, 3 release all, 4 wheel
void rc_client_input(uint32_t kind, uint32_t mask, double x, double y);
bool rc_unpack_resources(const char *archive, const char *staging);
// 1 valid startup options, 0 rejected, -1 launcher-only build. Does not start gameplay.
int32_t rc_validate_client(const char *game_dir, const char *resources,
                           const char *name, const char *server);
// Returns -1 on read failure. The region is opened read-only.
int32_t rc_region_chunks(const char *path);
int32_t rc_packet_size(uint8_t first, uint8_t second, uint8_t third, uint8_t available);

uint32_t rc_gesture(uint32_t previous, float elapsed, float distance, bool ended, bool cancelled);
