#pragma once
#include <math.h>
#include <stddef.h>

static inline double SGRTabProgressInset(double radius, double clearance) {
    radius = fmax(0, radius);
    clearance = fmax(0, fmin(radius, clearance));
    return radius - sqrt(clearance * (2 * radius - clearance));
}

static inline double SGRTabRollShift(double platterX, double height, double compactCenterX) {
    double shift = compactCenterX - height * .5 - platterX;
    return isfinite(shift) ? fmin(0, shift) : 0;
}
static inline double SGRTabRoundedRadius(double w, double h, double radius) {
    return isfinite(w) && isfinite(h) && isfinite(radius) ? fmax(0, fmin(radius, fmin(w,h)*.5)) : 0;
}
static const double SGRTabReferenceSlotWidth = 100.3333333333;
static const double SGRTabReferenceStep = 83.8888888889;
static inline double SGRTabPreferredPlatterWidth(size_t count) {
    return !count ? 0 : count <= 4 ? SGRTabReferenceSlotWidth + 8 + (count-1)*SGRTabReferenceStep : 90*count;
}
static inline double SGRTabPlatterWidth(double hostWidth, double apartRoom, size_t count) {
    double margin = count == 4 && apartRoom == 0 ? 15 : 16;
    return fmax(0, fmin(SGRTabPreferredPlatterWidth(count), hostWidth - 2*margin - apartRoom));
}
static inline double SGRTabNativeSlotWidth(double width, size_t count) {
    if (!count || count > 4 || !isfinite(width) || width <= 8) return 0;
    return SGRTabReferenceSlotWidth*fmin(1,(width-8)/(SGRTabPreferredPlatterWidth(count)-8));
}
static inline double SGRTabNativeSlotCenter(double width, size_t count, size_t i) {
    double slot = SGRTabNativeSlotWidth(width,count);
    if (!slot || i >= count) return 0;
    return count == 1 ? width/2 : 4 + slot/2 + ((double)i/(count-1))*(width-8-slot);
}
static inline double SGRTabAdaptivePillWidth(double width, size_t count) {
    return count && isfinite(width) ? fmax(1,width/count-12) : 0;
}
