#include "UVCBridge.h"

#include <string.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>

#define UVC_SET_CUR  0x01
#define UVC_GET_CUR  0x81
#define UVC_GET_MIN  0x82
#define UVC_GET_MAX  0x83
#define UVC_GET_INFO 0x86
#define UVC_GET_DEF  0x87

#define UVC_UNIT_CT  1
#define UVC_UNIT_PU  2

// Preferred built-in webcam (SunplusIT on Axioo HYPE 5 AMD X3)
#define PREFERRED_VID 0x1bcf
#define PREFERRED_PID 0x5830

typedef struct {
    IOUSBInterfaceInterface190 **intf;
    uint8_t ifaceNum;
    uint16_t vid;
    uint16_t pid;
} UVCHandle;

static bool open_uvc_handle(UVCHandle *h) {
    memset(h, 0, sizeof(*h));
    CFMutableDictionaryRef match = IOServiceMatching(kIOUSBInterfaceClassName);
    if (!match) return false;
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &iter) != KERN_SUCCESS) {
        return false;
    }

    UVCHandle fallback;
    memset(&fallback, 0, sizeof(fallback));
    io_service_t svc = 0;
    while ((svc = IOIteratorNext(iter)) != 0) {
        IOCFPlugInInterface **plug = NULL;
        SInt32 score = 0;
        if (IOCreatePlugInInterfaceForService(svc, kIOUSBInterfaceUserClientTypeID,
                                              kIOCFPlugInInterfaceID, &plug, &score) == KERN_SUCCESS && plug) {
            IOUSBInterfaceInterface190 **intf = NULL;
            if ((*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID190),
                                        (LPVOID *)&intf) == S_OK && intf) {
                UInt16 vid = 0, pid = 0;
                UInt8 cls = 0, sub = 0, num = 0;
                (*intf)->GetDeviceVendor(intf, &vid);
                (*intf)->GetDeviceProduct(intf, &pid);
                (*intf)->GetInterfaceClass(intf, &cls);
                (*intf)->GetInterfaceSubClass(intf, &sub);
                (*intf)->GetInterfaceNumber(intf, &num);
                if (cls == 14 && sub == 1) {
                    if (vid == PREFERRED_VID && pid == PREFERRED_PID) {
                        h->intf = intf;
                        h->ifaceNum = num;
                        h->vid = vid;
                        h->pid = pid;
                        (*plug)->Release(plug);
                        IOObjectRelease(svc);
                        break;
                    }
                    if (!fallback.intf) {
                        fallback.intf = intf;
                        fallback.ifaceNum = num;
                        fallback.vid = vid;
                        fallback.pid = pid;
                        intf = NULL; // ownership moved to fallback
                    }
                }
                if (intf) (*intf)->Release(intf);
            }
            (*plug)->Release(plug);
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);

    if (h->intf) {
        if (fallback.intf) (*fallback.intf)->Release(fallback.intf);
        return true;
    }
    if (fallback.intf) {
        *h = fallback;
        return true;
    }
    return false;
}

static void close_uvc_handle(UVCHandle *h) {
    if (h && h->intf) {
        (*h->intf)->Release(h->intf);
        h->intf = NULL;
    }
}

static IOReturn uvc_req(const UVCHandle *h, uint8_t req, uint8_t cs, uint8_t unit, void *buf, uint16_t len) {
    IOUSBDevRequest r;
    memset(&r, 0, sizeof(r));
    r.bmRequestType = (req & 0x80) ? 0xA1 : 0x21;
    r.bRequest = req;
    r.wValue = (uint16_t)(cs << 8);
    r.wIndex = (uint16_t)((unit << 8) | h->ifaceNum);
    r.wLength = len;
    r.pData = buf;
    return (*h->intf)->ControlRequest(h->intf, 0, &r);
}

static int32_t decode_val(const uint8_t *b, uint16_t len, bool is_signed) {
    if (len == 1) return is_signed ? (int32_t)(int8_t)b[0] : (int32_t)b[0];
    if (len == 2) {
        uint16_t u = (uint16_t)(b[0] | ((uint16_t)b[1] << 8));
        return is_signed ? (int32_t)(int16_t)u : (int32_t)u;
    }
    uint32_t u = (uint32_t)b[0] | ((uint32_t)b[1] << 8) | ((uint32_t)b[2] << 16) | ((uint32_t)b[3] << 24);
    return (int32_t)u;
}

static bool read_range_ctrl(const UVCHandle *h, uint8_t unit, uint8_t cs, uint16_t len, bool is_signed,
                            int32_t *cur, int32_t *mn, int32_t *mx, int32_t *def) {
    uint8_t info = 0;
    if (uvc_req(h, UVC_GET_INFO, cs, unit, &info, 1) != kIOReturnSuccess) return false;
    uint8_t bcur[4] = {0}, bmn[4] = {0}, bmx[4] = {0}, bdef[4] = {0};
    if (uvc_req(h, UVC_GET_CUR, cs, unit, bcur, len) != kIOReturnSuccess) return false;
    if (uvc_req(h, UVC_GET_MIN, cs, unit, bmn, len) != kIOReturnSuccess) return false;
    if (uvc_req(h, UVC_GET_MAX, cs, unit, bmx, len) != kIOReturnSuccess) return false;
    bool hasDef = (uvc_req(h, UVC_GET_DEF, cs, unit, bdef, len) == kIOReturnSuccess);
    *cur = decode_val(bcur, len, is_signed);
    *mn  = decode_val(bmn, len, is_signed);
    *mx  = decode_val(bmx, len, is_signed);
    *def = hasDef ? decode_val(bdef, len, is_signed) : *cur;
    return true;
}

bool uvc_read_state(UVCCameraState *outState) {
    if (!outState) return false;
    memset(outState, 0, sizeof(*outState));

    UVCHandle h;
    if (!open_uvc_handle(&h)) return false;

    outState->found = true;
    outState->vendorID = h.vid;
    outState->productID = h.pid;

    uint8_t u8 = 0, def8 = 0;
    if (uvc_req(&h, UVC_GET_CUR, 0x02, UVC_UNIT_CT, &u8, 1) == kIOReturnSuccess) {
        outState->hasAEMode = true;
        outState->aeMode = u8;
        outState->aeModeDef = (uvc_req(&h, UVC_GET_DEF, 0x02, UVC_UNIT_CT, &def8, 1) == kIOReturnSuccess) ? def8 : 8;
    }
    if (uvc_req(&h, UVC_GET_CUR, 0x03, UVC_UNIT_CT, &u8, 1) == kIOReturnSuccess) {
        outState->hasAEPriority = true;
        outState->aePriority = u8;
    }

    outState->hasExposure = read_range_ctrl(&h, UVC_UNIT_CT, 0x04, 4, false,
                                            &outState->exposure, &outState->exposureMin,
                                            &outState->exposureMax, &outState->exposureDef);
    outState->hasBacklight = read_range_ctrl(&h, UVC_UNIT_PU, 0x01, 2, false,
                                             &outState->backlight, &outState->backlightMin,
                                             &outState->backlightMax, &outState->backlightDef);
    outState->hasBrightness = read_range_ctrl(&h, UVC_UNIT_PU, 0x02, 2, true,
                                              &outState->brightness, &outState->brightnessMin,
                                              &outState->brightnessMax, &outState->brightnessDef);
    outState->hasGain = read_range_ctrl(&h, UVC_UNIT_PU, 0x04, 2, false,
                                        &outState->gain, &outState->gainMin,
                                        &outState->gainMax, &outState->gainDef);
    outState->hasGamma = read_range_ctrl(&h, UVC_UNIT_PU, 0x09, 2, false,
                                         &outState->gamma, &outState->gammaMin,
                                         &outState->gammaMax, &outState->gammaDef);

    if (uvc_req(&h, UVC_GET_CUR, 0x05, UVC_UNIT_PU, &u8, 1) == kIOReturnSuccess) {
        outState->hasPowerLineFreq = true;
        outState->powerLineFreq = u8;
        outState->powerLineFreqDef = (uvc_req(&h, UVC_GET_DEF, 0x05, UVC_UNIT_PU, &def8, 1) == kIOReturnSuccess) ? def8 : 1;
    }

    close_uvc_handle(&h);
    return true;
}

static int32_t uvc_set_generic(uint8_t unit, uint8_t cs, void *buf, uint16_t len) {
    UVCHandle h;
    if (!open_uvc_handle(&h)) return kIOReturnNotFound;
    IOReturn kr = uvc_req(&h, UVC_SET_CUR, cs, unit, buf, len);
    close_uvc_handle(&h);
    return kr;
}

int32_t uvc_set_ae_mode(uint8_t mode) {
    return uvc_set_generic(UVC_UNIT_CT, 0x02, &mode, 1);
}

int32_t uvc_set_ae_priority(uint8_t priority) {
    return uvc_set_generic(UVC_UNIT_CT, 0x03, &priority, 1);
}

int32_t uvc_set_exposure(uint32_t value) {
    uint8_t b[4] = {
        (uint8_t)(value & 0xFF),
        (uint8_t)((value >> 8) & 0xFF),
        (uint8_t)((value >> 16) & 0xFF),
        (uint8_t)((value >> 24) & 0xFF)
    };
    return uvc_set_generic(UVC_UNIT_CT, 0x04, b, 4);
}

int32_t uvc_set_backlight(uint16_t value) {
    uint8_t b[2] = { (uint8_t)(value & 0xFF), (uint8_t)((value >> 8) & 0xFF) };
    return uvc_set_generic(UVC_UNIT_PU, 0x01, b, 2);
}

int32_t uvc_set_brightness(int16_t value) {
    uint16_t u = (uint16_t)value;
    uint8_t b[2] = { (uint8_t)(u & 0xFF), (uint8_t)((u >> 8) & 0xFF) };
    return uvc_set_generic(UVC_UNIT_PU, 0x02, b, 2);
}

int32_t uvc_set_gain(uint16_t value) {
    uint8_t b[2] = { (uint8_t)(value & 0xFF), (uint8_t)((value >> 8) & 0xFF) };
    return uvc_set_generic(UVC_UNIT_PU, 0x04, b, 2);
}

int32_t uvc_set_gamma(uint16_t value) {
    uint8_t b[2] = { (uint8_t)(value & 0xFF), (uint8_t)((value >> 8) & 0xFF) };
    return uvc_set_generic(UVC_UNIT_PU, 0x09, b, 2);
}

int32_t uvc_set_power_line_freq(uint8_t value) {
    return uvc_set_generic(UVC_UNIT_PU, 0x05, &value, 1);
}
