#pragma once
#include <stdint.h>
enum {
    RC_UP = 1, RC_DOWN = 2, RC_LEFT = 4, RC_RIGHT = 8,
    RC_JUMP = 16, RC_ATTACK = 32, RC_USE = 64, RC_SNEAK = 128, RC_SPRINT = 256
};
typedef struct {
    float right, forward, yaw, pitch;
    uint32_t actions;
} RCFrame;
RCFrame rc_split_input(uint32_t held, float dx, float dy, float radians_per_point);
