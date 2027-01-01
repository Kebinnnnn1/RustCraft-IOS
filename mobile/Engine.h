#pragma once
#include "RustCraft.h"
#include <stdbool.h>
void rc_game_entries(const char *root, bool servers, void *context, void (*emit)(void *, const char *, const char *, uint16_t));
int32_t rc_protocol_version(void);
int32_t rc_world_version(void);
// 0 menu, 1 playing, 2 flying, 3 launcher, 4 first frame, 5 title ready, 6 landscape ready, 7 launcher rotation ready, 8 return to launcher.
typedef void (*RCOverlay)(void *view, uint8_t phase);
int32_t rc_run_client(const char *game, const char *resources, const char *player, RCOverlay overlay);
// 0 split pad, 1 normalized menu pointer, 2 key pulse, 3 release all, 4 wheel, 5 start game, 6 rotation (1 game, 0 launcher), 7 menu keyboard (1 show, 0 hide), 8 hotkey (mask = slot, x = F-number or ASCII, y = smooth look)
// 12 selects a visible hotbar slot (mask = 0...8). Hit-test normalized window coordinates.
int32_t rc_hotbar_slot(double x, double y);
void rc_client_input(uint32_t kind, uint32_t mask, double x, double y);
void rc_set_performance(uint32_t scale, uint32_t fps, uint32_t chunks, uint32_t textures, uint32_t particles, bool dynamic);
int32_t rc_unpack_percent(void);
bool rc_unpack_resources(const char *archive, const char *staging);
bool rc_stage_pack(const char *input, const char *output, bool shader);
// 1 valid startup options, 0 rejected, -1 launcher-only build. Does not start gameplay.
int32_t rc_validate_client(const char *game_dir, const char *resources,
                           const char *name, const char *server);
// Returns -1 on read failure. The region is opened read-only.
int32_t rc_region_chunks(const char *path);
int32_t rc_packet_size(uint8_t first, uint8_t second, uint8_t third, uint8_t available);

uint32_t rc_gesture(uint32_t previous, float elapsed, float distance, bool ended, bool cancelled);
void rc_disable_profile(void);
void rc_pacing_stats(float *out); // 24 floats
void rc_frame_stats(float *out);
void rc_thermal(uint32_t level); // 0-3 thermal state, 4 disables adaptation
void rc_device_memory(uint32_t mib);
bool rc_mod_id(const char *path, char *output, uint32_t capacity);
void rc_audio_stats(float *out);
// NULL revokes access immediately. Otherwise pass the authorized system input name.
void rc_microphone(const char *route, bool speaker);
