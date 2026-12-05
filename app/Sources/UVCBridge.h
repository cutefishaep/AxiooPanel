#ifndef UVC_BRIDGE_H
#define UVC_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    bool     found;
    uint16_t vendorID;
    uint16_t productID;

    bool     hasAEMode;
    uint8_t  aeMode;          // 1 = Manual, 8 = Aperture Priority (Auto)
    uint8_t  aeModeDef;

    bool     hasAEPriority;
    uint8_t  aePriority;      // 0 = constant FPS, 1 = low-light / variable FPS

    bool     hasExposure;
    int32_t  exposure;
    int32_t  exposureMin;
    int32_t  exposureMax;
    int32_t  exposureDef;

    bool     hasBacklight;
    int32_t  backlight;
    int32_t  backlightMin;
    int32_t  backlightMax;
    int32_t  backlightDef;

    bool     hasBrightness;
    int32_t  brightness;
    int32_t  brightnessMin;
    int32_t  brightnessMax;
    int32_t  brightnessDef;

    bool     hasGamma;
    int32_t  gamma;
    int32_t  gammaMin;
    int32_t  gammaMax;
    int32_t  gammaDef;

    bool     hasGain;
    int32_t  gain;
    int32_t  gainMin;
    int32_t  gainMax;
    int32_t  gainDef;

    bool     hasPowerLineFreq;
    uint8_t  powerLineFreq;   // 0 = Off, 1 = 50 Hz, 2 = 60 Hz
    uint8_t  powerLineFreqDef;
} UVCCameraState;

bool uvc_read_state(UVCCameraState *outState);
int32_t uvc_set_ae_mode(uint8_t mode);
int32_t uvc_set_ae_priority(uint8_t priority);
int32_t uvc_set_exposure(uint32_t value);
int32_t uvc_set_backlight(uint16_t value);
int32_t uvc_set_brightness(int16_t value);
int32_t uvc_set_gamma(uint16_t value);
int32_t uvc_set_gain(uint16_t value);
int32_t uvc_set_power_line_freq(uint8_t value);

#ifdef __cplusplus
}
#endif

#endif
