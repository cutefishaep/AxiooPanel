#include <IOKit/IOLib.h>
#include <IOKit/IOLocks.h>
#include <IOKit/IOMessage.h>
#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>
#include <IOKit/acpi/IOACPIPlatformDevice.h>
#include <IOKit/pci/IOPCIDevice.h>
#include <IOKit/pci/IOPCIFamilyDefinitions.h>
#include <IOKit/pwr_mgt/IOPM.h>
#include <IOKit/pwr_mgt/RootDomain.h>
#include <architecture/i386/pio.h>
#include <pexpert/pexpert.h>

#define AMDSLEEPFIX_VERSION "2.1.1"

// ---------------------------------------------------------------------------
// Axioo Panel interface (shared with AxiooPanel.app, keep layout in sync)
// ---------------------------------------------------------------------------
enum {
    kAxiooPanelSelGetStatus  = 0,   // struct out: AxiooPanelStatus
    kAxiooPanelSelSetProfile = 1,   // scalar in: profile (1..4), local console user
    kAxiooPanelSelCount
};

enum {
    kAxiooProfileNone        = 0,
    kAxiooProfileHemat       = 1,   // OEM ITS0[2]: 10 W
    kAxiooProfileSeimbang    = 2,   // OEM ITS0[3]: 12 W
    kAxiooProfilePerforma    = 3,   // OEM ITS0[4]: 15 W
    kAxiooProfileTurbo       = 4,   // OEM ITS0[6]: 15 W STAPM, 25/30 W PPT
    kAxiooProfileMax         = 4
};

struct AxiooPanelStatus {
    uint32_t abiVersion;    // 1
    uint32_t ecFound;       // 1 if EC0 (PNP0C09) resolved
    uint32_t profile;       // last profile applied by panel (0 = never)
    uint32_t acOnline;      // EC0.ACST
    uint32_t cpuTempEC;     // EC0.CPUT (deg C)
    uint32_t fnLock;        // EC0.FNLK
    uint32_t touchpadLock;  // EC0.TPTL (raw)
    uint32_t ecMajor;       // EC0.MVER
    uint32_t ecMinor;       // EC0.SVER
    uint32_t kbdVer;        // EC0.KBDV
    uint32_t testVer;       // EC0.TVER
    uint32_t lastResult;    // IOReturn of last profile apply
    uint32_t applyCount;    // number of successful profile applies
    uint32_t reserved[3];
};

// OEM DSDT power table index (\_SB.PCI0.SBRG.EC0.ITS0)
static const uint32_t kProfileIts0Index[kAxiooProfileMax + 1] = { 0, 2, 3, 4, 6 };

static IOPMPowerState gPowerStates[2] = {
    { kIOPMPowerStateVersion1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    { kIOPMPowerStateVersion1, kIOPMDeviceUsable, kIOPMPowerOn, kIOPMPowerOn, 0, 0, 0, 0, 0, 0, 0, 0 }
};

class AMDSleepFix : public IOService {
    OSDeclareDefaultStructors(AMDSleepFix)

private:
    IOPCIDevice *fXhc0 { nullptr };
    IOPCIDevice *fXhc1 { nullptr };
    IOPCIDevice *fGp17 { nullptr };
    IOPCIDevice *fWifi { nullptr };
    IOService   *fAcpiPci { nullptr };
    IOService   *fAcpiExpert { nullptr };

    IONotifier  *fXhc1Notifier { nullptr };
    IONotifier  *fGp17Notifier { nullptr };
    IONotifier  *fAcpiPciNotifier { nullptr };
    IONotifier  *fAcpiExpertNotifier { nullptr };

    uint16_t fPm1EvtBlk { 0 };
    uint16_t fGpe0Blk   { 0 };
    bool     fHasPm1    { false };
    bool     fHasGpe0   { false };
    bool     fFixEnabled { true };
    bool     fMaskLid    { false };
    uint32_t fSleepCount { 0 };
    uint32_t fXhc1OffCount { 0 };
    uint32_t fGp17OffCount { 0 };
    uint32_t fAcpiPciOffCount { 0 };
    uint32_t fExpertOffCount { 0 };
    uint32_t fWakeCount  { 0 };

    // Axioo Panel state
    IOACPIPlatformDevice *fEc { nullptr };
    IOLock   *fPanelLock { nullptr };
    uint32_t fProfile { kAxiooProfileNone };
    uint32_t fLastResult { kIOReturnSuccess };
    uint32_t fApplyCount { 0 };

    void resolveEc() {
        if (fEc) return;
        OSDictionary *matching = IOService::nameMatching("PNP0C09");
        if (!matching) return;
        OSIterator *iter = IOService::getMatchingServices(matching);
        matching->release();
        if (!iter) return;
        OSObject *obj = nullptr;
        while ((obj = iter->getNextObject()) != nullptr) {
            IOACPIPlatformDevice *dev = OSDynamicCast(IOACPIPlatformDevice, obj);
            if (dev) {
                dev->retain();
                fEc = dev;
                break;
            }
        }
        iter->release();
        setProperty("PanelECFound", fEc != nullptr);
    }

    uint32_t readEcField(const char *name) {
        if (!fEc) return 0xFFFFFFFFU;
        UInt32 value = 0;
        if (fEc->evaluateInteger(name, &value) != kIOReturnSuccess) return 0xFFFFFFFFU;
        return value;
    }

    static uint16_t readPmio16(uint8_t reg) {
        outb(0xCD6, reg);
        uint8_t lo = inb(0xCD7);
        outb(0xCD6, static_cast<uint8_t>(reg + 1));
        uint8_t hi = inb(0xCD7);
        return static_cast<uint16_t>(lo | (static_cast<uint16_t>(hi) << 8));
    }

    static bool isValidIoBase(uint16_t base) {
        return (base >= 0x0100 && base < 0xFFF0 && (base & 0x3) == 0);
    }

    static uint8_t getPmCapOffset(IOPCIDevice *dev, uint8_t fallback) {
        if (!dev) return 0;
        OSNumber *num = OSDynamicCast(OSNumber, dev->getProperty("acpi-pmcap-offset"));
        uint32_t off = num ? num->unsigned32BitValue() : fallback;
        if (off >= 0x40 && off <= 0xF8) {
            return static_cast<uint8_t>(off);
        }
        return fallback;
    }

    static uint16_t readPmcsr(IOPCIDevice *dev, uint8_t fallback) {
        if (!dev) return 0xFFFF;
        uint8_t off = getPmCapOffset(dev, fallback);
        if (!off) return 0xFFFF;
        return dev->configRead16(static_cast<uint8_t>(off + 4));
    }

    static uint16_t clearDevicePme(IOPCIDevice *dev, uint8_t fallback) {
        if (!dev) return 0xFFFF;
        uint8_t off = getPmCapOffset(dev, fallback);
        if (!off) return 0xFFFF;
        uint16_t val = dev->configRead16(static_cast<uint8_t>(off + 4));
        if (val == 0xFFFF) return val;
        // Clear PME_En (bit 8) and write-1-to-clear PME_Status (bit 15), preserve D-state bits
        uint16_t next = static_cast<uint16_t>((val & ~0x0100U) | 0x8000U);
        dev->configWrite16(static_cast<uint8_t>(off + 4), next);
        return dev->configRead16(static_cast<uint8_t>(off + 4));
    }

    static IOPCIDevice *findPciDevice(uint16_t wantVendor, uint16_t wantDevice) {
        OSDictionary *matching = IOService::serviceMatching("IOPCIDevice");
        if (!matching) return nullptr;
        OSIterator *iter = IOService::getMatchingServices(matching);
        matching->release();
        if (!iter) return nullptr;

        IOPCIDevice *found = nullptr;
        OSObject *obj = nullptr;
        while ((obj = iter->getNextObject()) != nullptr) {
            IOPCIDevice *dev = OSDynamicCast(IOPCIDevice, obj);
            if (!dev) continue;
            OSData *vd = OSDynamicCast(OSData, dev->getProperty("vendor-id"));
            OSData *dd = OSDynamicCast(OSData, dev->getProperty("device-id"));
            if (!vd || !dd || vd->getLength() < 2 || dd->getLength() < 2) continue;
            uint16_t v = *reinterpret_cast<const uint16_t *>(vd->getBytesNoCopy());
            uint16_t d = *reinterpret_cast<const uint16_t *>(dd->getBytesNoCopy());
            if (v == wantVendor && d == wantDevice) {
                dev->retain();
                found = dev;
                break;
            }
        }
        iter->release();
        return found;
    }

    static IOService *findServiceByClass(const char *className) {
        OSDictionary *matching = IOService::serviceMatching(className);
        if (!matching) return nullptr;
        OSIterator *iter = IOService::getMatchingServices(matching);
        matching->release();
        if (!iter) return nullptr;
        IOService *found = nullptr;
        OSObject *obj = iter->getNextObject();
        if (obj) {
            found = OSDynamicCast(IOService, obj);
            if (found) found->retain();
        }
        iter->release();
        return found;
    }

    void disableS3PmePolicy() {
        if (!fFixEnabled) return;
        const IOOptionBits noPmeS3 = kPCIPMCSPowerStateD3 | kPCIPMCSPMEDisableInS3;
        if (fXhc1) {
            IOReturn r = fXhc1->enablePCIPowerManagement(noPmeS3);
            setProperty("Xhc1DisableS3PmeRet", static_cast<uint32_t>(r), 32);
        }
        if (fXhc0) {
            fXhc0->enablePCIPowerManagement(noPmeS3);
        }
        if (fGp17) {
            fGp17->enablePCIPowerManagement(noPmeS3);
        }
    }

    void resolveDevices() {
        if (!fXhc0) fXhc0 = findPciDevice(0x1022, 0x15e0);
        if (!fXhc1) fXhc1 = findPciDevice(0x1022, 0x15e1);
        if (!fGp17) fGp17 = findPciDevice(0x1022, 0x15db);
        if (!fWifi) fWifi = findPciDevice(0x10ec, 0xc822);
        if (!fAcpiPci) fAcpiPci = findServiceByClass("AppleACPIPCI");
        if (!fAcpiExpert) fAcpiExpert = findServiceByClass("AppleACPIPlatformExpert");

        if (fXhc1 && !fXhc1Notifier) {
            fXhc1Notifier = fXhc1->registerInterest(gIOGeneralInterest, deviceInterestHandler, this, reinterpret_cast<void *>(1));
        }
        if (fGp17 && !fGp17Notifier) {
            fGp17Notifier = fGp17->registerInterest(gIOGeneralInterest, deviceInterestHandler, this, reinterpret_cast<void *>(2));
        }
        if (fAcpiPci && !fAcpiPciNotifier) {
            fAcpiPciNotifier = fAcpiPci->registerInterest(gIOGeneralInterest, deviceInterestHandler, this, reinterpret_cast<void *>(3));
        }
        if (fAcpiExpert && !fAcpiExpertNotifier) {
            fAcpiExpertNotifier = fAcpiExpert->registerInterest(gIOGeneralInterest, deviceInterestHandler, this, reinterpret_cast<void *>(4));
        }
    }

    void applyHardwareFix(bool touchPolicy) {
        if (!fFixEnabled) return;

        if (touchPolicy) {
            disableS3PmePolicy();
        }

        clearDevicePme(fXhc1, 0x50);
        clearDevicePme(fXhc0, 0x50);
        clearDevicePme(fGp17, 0x50);
        clearDevicePme(fWifi, 0x40);

        if (fHasPm1) {
            uint16_t pm1En = inw(static_cast<uint16_t>(fPm1EvtBlk + 2));
            // Bit 14 = PCIEXPWAK_DIS (1 = disable PCIe wake from S3)
            outw(static_cast<uint16_t>(fPm1EvtBlk + 2), static_cast<uint16_t>(pm1En | 0x4000U));
            // Bit 14 = PCIEXPWAK_STS (W1C)
            outw(fPm1EvtBlk, 0x4000U);
        }

        if (fHasGpe0) {
            uint32_t mask = (1U << 25) | (1U << 8);
            if (fMaskLid) mask |= (1U << 14);
            uint32_t gpeEn = inl(static_cast<uint16_t>(fGpe0Blk + 4));
            outl(static_cast<uint16_t>(fGpe0Blk + 4), gpeEn & ~mask);
            outl(fGpe0Blk, mask);
        }
    }

    void snapshot(const char *prefix) {
        char key[64];
        if (fHasPm1) {
            snprintf(key, sizeof(key), "%sPm1Sts", prefix);
            setProperty(key, inw(fPm1EvtBlk), 32);
            snprintf(key, sizeof(key), "%sPm1En", prefix);
            setProperty(key, inw(static_cast<uint16_t>(fPm1EvtBlk + 2)), 32);
        }
        if (fHasGpe0) {
            snprintf(key, sizeof(key), "%sGpe0Sts", prefix);
            setProperty(key, inl(fGpe0Blk), 32);
            snprintf(key, sizeof(key), "%sGpe0En", prefix);
            setProperty(key, inl(static_cast<uint16_t>(fGpe0Blk + 4)), 32);
        }
        snprintf(key, sizeof(key), "%sXhc1Pmcsr", prefix);
        setProperty(key, readPmcsr(fXhc1, 0x50), 32);
        snprintf(key, sizeof(key), "%sXhc0Pmcsr", prefix);
        setProperty(key, readPmcsr(fXhc0, 0x50), 32);
        snprintf(key, sizeof(key), "%sGp17Pmcsr", prefix);
        setProperty(key, readPmcsr(fGp17, 0x50), 32);
    }

    static IOReturn deviceInterestHandler(void *target, void *refCon, UInt32 messageType,
                                          IOService *provider, void *messageArgument, vm_size_t argSize) {
        AMDSleepFix *self = static_cast<AMDSleepFix *>(target);
        if (!self) return kIOReturnSuccess;
        uintptr_t tag = reinterpret_cast<uintptr_t>(refCon);

        if (messageType == kIOMessageDeviceWillPowerOff) {
            if (tag == 1) {
                self->fXhc1OffCount++;
                self->setProperty("Xhc1OffCount", self->fXhc1OffCount, 32);
                self->snapshot("Xhc1OffBefore");
                self->applyHardwareFix(true);
                self->snapshot("Xhc1OffAfter");
            } else if (tag == 2) {
                self->fGp17OffCount++;
                self->setProperty("Gp17OffCount", self->fGp17OffCount, 32);
                self->snapshot("Gp17OffBefore");
                self->applyHardwareFix(false);
                self->snapshot("Gp17OffAfter");
            } else if (tag == 3) {
                self->fAcpiPciOffCount++;
                self->setProperty("AcpiPciOffCount", self->fAcpiPciOffCount, 32);
                self->snapshot("PciOffBefore");
                self->applyHardwareFix(false);
                self->snapshot("PciOffAfter");
            } else if (tag == 4) {
                self->fExpertOffCount++;
                self->setProperty("ExpertOffCount", self->fExpertOffCount, 32);
                self->snapshot("ExpertOffBefore");
                self->applyHardwareFix(false);
                self->snapshot("ExpertOffAfter");
            }
        }
        return kIOReturnSuccess;
    }

public:
    IOReturn panelGetStatus(AxiooPanelStatus *out) {
        if (!out) return kIOReturnBadArgument;
        bzero(out, sizeof(*out));
        IOLockLock(fPanelLock);
        resolveEc();
        out->abiVersion   = 1;
        out->ecFound      = fEc ? 1 : 0;
        out->profile      = fProfile;
        out->acOnline     = readEcField("ACST");
        out->cpuTempEC    = readEcField("CPUT");
        out->fnLock       = readEcField("FNLK");
        out->touchpadLock = readEcField("TPTL");
        out->ecMajor      = readEcField("MVER");
        out->ecMinor      = readEcField("SVER");
        out->kbdVer       = readEcField("KBDV");
        out->testVer      = readEcField("TVER");
        out->lastResult   = fLastResult;
        out->applyCount   = fApplyCount;
        IOLockUnlock(fPanelLock);
        return kIOReturnSuccess;
    }

    // Applies one of the OEM power profiles using EC0.LITS (ALIB 0x0C STAPM/PPT limits).
    // The EC query methods _Q40/_Q41 are intentionally NOT called because they
    // also write the SMI command port (0xB2).
    IOReturn panelSetProfile(uint32_t profile) {
        if (profile < kAxiooProfileHemat || profile > kAxiooProfileMax) return kIOReturnBadArgument;
        IOLockLock(fPanelLock);
        resolveEc();
        if (!fEc) {
            fLastResult = static_cast<uint32_t>(kIOReturnNoDevice);
            IOLockUnlock(fPanelLock);
            return kIOReturnNoDevice;
        }

        IOReturn result = kIOReturnNoMemory;
        OSNumber *cnt  = OSNumber::withNumber(3, 32);
        OSNumber *idx  = OSNumber::withNumber(kProfileIts0Index[profile], 32);
        if (cnt && idx) {
            OSObject *litsArgs[2] = { cnt, idx };
            result = fEc->evaluateObject("LITS", nullptr, litsArgs, 2);
            setProperty("PanelLastLITS", static_cast<uint32_t>(result), 32);
        }
        OSSafeReleaseNULL(cnt);
        OSSafeReleaseNULL(idx);

        fLastResult = static_cast<uint32_t>(result);
        if (result == kIOReturnSuccess) {
            fProfile = profile;
            fApplyCount++;
            setProperty("PanelProfile", fProfile, 32);
            setProperty("PanelApplyCount", fApplyCount, 32);
        }
        IOLockUnlock(fPanelLock);
        IOLog("AMDSleepFix: panel profile %u -> 0x%x\n", profile, result);
        return result;
    }

    virtual bool start(IOService *provider) APPLE_KEXT_OVERRIDE {
        if (!IOService::start(provider)) return false;

        fPanelLock = IOLockAlloc();
        if (!fPanelLock) return false;

        int dummy = 0;
        if (PE_parse_boot_argn("-amdsleepfixoff", &dummy, sizeof(dummy))) {
            fFixEnabled = false;
        }
        if (PE_parse_boot_argn("-amdsleepfix-lid", &dummy, sizeof(dummy))) {
            fMaskLid = true;
        }

        fPm1EvtBlk = readPmio16(0x60);
        fGpe0Blk   = readPmio16(0x68);
        fHasPm1    = isValidIoBase(fPm1EvtBlk);
        fHasGpe0   = isValidIoBase(fGpe0Blk);

        setProperty("Version", AMDSLEEPFIX_VERSION);
        setProperty("PanelProfile", fProfile, 32);
        setProperty("FixEnabled", fFixEnabled);
        setProperty("MaskLid", fMaskLid);
        setProperty("Pm1EvtBlk", fPm1EvtBlk, 32);
        setProperty("Gpe0Blk", fGpe0Blk, 32);

        resolveDevices();
        disableS3PmePolicy();
        snapshot("Boot");

        PMinit();
        IOPMrootDomain *root = getPMRootDomain();
        if (root) {
            root->joinPMtree(this);
        }
        registerPowerDriver(this, gPowerStates, 2);

        registerService();
        IOLog("AMDSleepFix " AMDSLEEPFIX_VERSION ": started (PM1=0x%04x GPE0=0x%04x fix=%d)\n",
              fPm1EvtBlk, fGpe0Blk, fFixEnabled ? 1 : 0);
        return true;
    }

    virtual IOReturn setPowerState(unsigned long ordinal, IOService *whatDevice) APPLE_KEXT_OVERRIDE {
        resolveDevices();
        if (ordinal == 0) {
            fSleepCount++;
            setProperty("SleepCount", fSleepCount, 32);
            snapshot("PreSleep");
            applyHardwareFix(true);
            snapshot("AfterFix");
        } else {
            if (fSleepCount > 0) {
                fWakeCount++;
                setProperty("WakeCount", fWakeCount, 32);
                snapshot("Wake");
            }
        }
        return kIOPMAckImplied;
    }

    virtual void stop(IOService *provider) APPLE_KEXT_OVERRIDE {
        if (fXhc1Notifier) { fXhc1Notifier->remove(); fXhc1Notifier = nullptr; }
        if (fGp17Notifier) { fGp17Notifier->remove(); fGp17Notifier = nullptr; }
        if (fAcpiPciNotifier) { fAcpiPciNotifier->remove(); fAcpiPciNotifier = nullptr; }
        if (fAcpiExpertNotifier) { fAcpiExpertNotifier->remove(); fAcpiExpertNotifier = nullptr; }
        PMstop();
        OSSafeReleaseNULL(fXhc0);
        OSSafeReleaseNULL(fXhc1);
        OSSafeReleaseNULL(fGp17);
        OSSafeReleaseNULL(fWifi);
        OSSafeReleaseNULL(fAcpiPci);
        OSSafeReleaseNULL(fAcpiExpert);
        OSSafeReleaseNULL(fEc);
        if (fPanelLock) { IOLockFree(fPanelLock); fPanelLock = nullptr; }
        IOService::stop(provider);
    }
};

OSDefineMetaClassAndStructors(AMDSleepFix, IOService)

// ---------------------------------------------------------------------------
// AxiooPanelUserClient
// ---------------------------------------------------------------------------
class AxiooPanelUserClient : public IOUserClient {
    OSDeclareDefaultStructors(AxiooPanelUserClient)

private:
    AMDSleepFix *fOwner { nullptr };
    task_t       fTask  { nullptr };

public:
    virtual bool initWithTask(task_t owningTask, void *securityID, UInt32 type,
                              OSDictionary *properties) APPLE_KEXT_OVERRIDE {
        if (!IOUserClient::initWithTask(owningTask, securityID, type, properties)) return false;
        fTask = owningTask;
        return true;
    }

    virtual bool start(IOService *provider) APPLE_KEXT_OVERRIDE {
        fOwner = OSDynamicCast(AMDSleepFix, provider);
        if (!fOwner) return false;
        return IOUserClient::start(provider);
    }

    virtual IOReturn clientClose() APPLE_KEXT_OVERRIDE {
        if (!isInactive()) terminate();
        return kIOReturnSuccess;
    }

    virtual IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *args,
                                    IOExternalMethodDispatch *dispatch, OSObject *target,
                                    void *reference) APPLE_KEXT_OVERRIDE {
        if (!fOwner || !args) return kIOReturnNotAttached;

        switch (selector) {
            case kAxiooPanelSelGetStatus: {
                if (args->structureOutput == nullptr || args->structureOutputSize < sizeof(AxiooPanelStatus)) {
                    return kIOReturnBadArgument;
                }
                AxiooPanelStatus status;
                IOReturn r = fOwner->panelGetStatus(&status);
                if (r == kIOReturnSuccess) {
                    bcopy(&status, args->structureOutput, sizeof(status));
                    args->structureOutputSize = sizeof(status);
                }
                args->scalarOutputCount = 0;
                return r;
            }
            case kAxiooPanelSelSetProfile: {
                if (args->scalarInputCount != 1) return kIOReturnBadArgument;
                if (clientHasPrivilege(fTask, kIOClientPrivilegeLocalUser) != kIOReturnSuccess) {
                    return kIOReturnNotPrivileged;
                }
                args->scalarOutputCount = 0;
                args->structureOutputSize = 0;
                return fOwner->panelSetProfile(static_cast<uint32_t>(args->scalarInput[0]));
            }
            default:
                return kIOReturnUnsupported;
        }
    }
};

OSDefineMetaClassAndStructors(AxiooPanelUserClient, IOUserClient)
