# Axioo Panel

Compact macOS menu bar utility for **Axioo HYPE 5 AMD X3** (AMD Ryzen 5 3500U / Radeon Vega 8) running OpenCore Hackintosh, paired with `AMDSleepFix.kext` (`2.1.1+`).

[English](#english) • [Bahasa Indonesia](#bahasa-indonesia)

---

## English

### Overview

Axioo Panel runs solely from the macOS menu bar (`LSUIElement = true`, no Dock icon or standalone window). Clicking the menu bar icon opens a compact popover showing live CPU/battery telemetry, switching between the laptop's four OEM ACPI power profiles, and adjusting UVC webcam exposure/brightness controls automatically.

### Features

- **Live telemetry:** CPU temperature, CPU package power, average CPU frequency, and battery percentage in the top summary bar.
- **OEM Power Profiles (4 modes):** Switches AMD SMU STAPM/PPT power limits directly via the OEM DSDT table (`\_SB.PCI0.SBRG.EC0.ITS0` / `EC0.LITS` -> `ALIB 0x0C`) through `AxiooPanelUserClient` in `AMDSleepFix.kext` `2.1.1+`.
- **Keep Profile (`Pertahankan profil`):** Automatically re-applies the selected profile after wake from sleep, power source changes (AC/battery), and every 2 minutes in case the Embedded Controller resets it.
- **Webcam UVC Controls (`Kamera`):** Fixes the dark default exposure on the built-in SunplusIT (`1bcf:5830`) UVC webcam directly from user-space (no kext or sudo required). Includes **Low-Light (Auto-FPS)** (`AE Priority = 1`), Auto/Manual exposure, Brightness, Backlight Compensation, Gamma, Gain, 3 quick presets (**Bawaan**, **Terang**, **Manual**), and automatic re-apply via CoreMediaIO whenever any app opens the camera or after wake from sleep.
- **Hardware details:** Charger state, battery health, battery temperature, EC firmware version (`MVER.SVER.KBDV.TVER`), and Fn Lock state.
- **CPU P-state toggle:** Toggle automatic low-power P-state management (PPM) via `AMDRyzenCPUPowerManagement.kext`.
- **Launch at login:** Native `SMAppService.mainApp` login item toggle.
- **No password prompt:** Uses `kIOClientPrivilegeLocalUser` in `AxiooPanelUserClient`, so the locally logged-in macOS user can switch profiles directly.

### OEM Power Profiles

| Profile | OEM Table Entry | Configured Limits (DSDT `ITS0`) | Measured 4-Core Load |
| :--- | :--- | :--- | :--- |
| **Hemat** | `ITS0[2]` | 10 W STAPM / 10 W Fast / 10 W Slow | ~9.8 W (~1.6 GHz) |
| **Seimbang** | `ITS0[3]` | 12 W STAPM / 12 W Fast / 12 W Slow | ~11.7 W (~1.9 GHz) |
| **Performa** | `ITS0[4]` | 15 W STAPM / 15 W Fast / 15 W Slow | ~14.6 W (~2.1-2.2 GHz) |
| **Turbo** | `ITS0[6]` | 15 W STAPM / 25 W Fast / 30 W Slow | ~25-28 W boost (up to 3.1 GHz) |

> Measured on Axioo HYPE 5 AMD X3 (Ryzen 5 3500U) running macOS Tahoe `26.7.1`.

### Requirements

- **Hardware:** Axioo HYPE 5 AMD X3 (or compatible AMD Picasso ODM board with `EC0.ITS0` / `EC0.LITS` in DSDT).
- **macOS:** macOS 13 Ventura or newer (`x86_64`), tested on macOS Tahoe `26.7.1`.
- **Kexts:**
  - `AMDSleepFix.kext` **2.1.1+** in `EFI/OC/Kexts/` (required for OEM power profiles and EC telemetry).
  - `AMDRyzenCPUPowerManagement.kext` (for CPU temperature, package power, frequency, and PPM toggle).
  - `SMCBatteryManager.kext` (for battery percentage, health, temperature, and AC state).

### Installation

1. Download `AxiooPanel-1.1.0.zip` and `AMDSleepFix-2.1.1.zip` from [Releases](https://github.com/cutefishaep/AxiooPanel/releases).
2. Extract `Axioo Panel.app` and move it to `/Applications/`.
3. Replace `EFI/OC/Kexts/AMDSleepFix.kext` on your OpenCore EFI partition with `AMDSleepFix.kext` (`2.1.1`), then reboot.
   - If you already use the [cutefishaep/hype5x3](https://github.com/cutefishaep/hype5x3) EFI, `config.plist` does not need any changes.
4. Open `/Applications/Axioo Panel.app` (on first launch, right-click -> **Open** if macOS prompts for an ad-hoc signed app).

### How It Works

- `AMDSleepFix.kext` (`2.1.1`) keeps all S3 sleep fixes from `2.0.0` (AMD Picasso `XHC0`/`XHC1`/`GP17` PME clearing and `GPE 25`/`GPE 8` masking) and adds `AxiooPanelUserClient`.
- Selector `0` (`kAxiooPanelSelGetStatus`) reads EC fields (`ACST`, `CPUT`, `FNLK`, `TPTL`, `MVER`, `SVER`, `KBDV`, `TVER`) from `PNP0C09` (`EC0`).
- Selector `1` (`kAxiooPanelSelSetProfile`) validates `kIOClientPrivilegeLocalUser` and calls `EC0.LITS(3, idx)` to apply the OEM `ALIB 0x0C` STAPM/PPT power limits directly. The OEM EC query methods `_Q40`/`_Q41` are intentionally not called so SMI port `0xB2` is never written.
- **UVC Webcam Control:** Sends non-exclusive USB Video Class (`UVC_SET_CUR` / `UVC_GET_CUR`) control requests via `IOUSBInterfaceInterface190` on the VideoControl interface (`1bcf:5830` or any UVC webcam) without conflicting with active camera apps, and listens to `kCMIODevicePropertyDeviceIsRunningSomewhere` in CoreMediaIO (no Camera TCC prompt) to re-apply saved UVC values right after a video stream starts.

### Hardware Limitations

- **No manual fan control:** The OEM DSDT/EC does not expose fan RPM, PWM, or thermal control registers to ACPI. Fan curves are managed solely by the EC firmware.
- **No hardware battery charge limit:** The OEM EC `ERAM` exposes battery telemetry only (no charge limit or charge inhibit register in ACPI/WMI).
- **No Core Performance Boost (CPB) toggle:** `AMDRyzenCPUPowerManagement.kext` reports `cpbSupported = false` on Ryzen 5 3500U, so the CPB switch is hidden automatically.

### Build from Source

Requires Xcode Command Line Tools (`swiftc`, `clang`, `iconutil`, `codesign`).

```bash
# 1. Build Axioo Panel.app (outputs to build/app/)
./scripts/build-app.sh

# 2. Build AMDSleepFix.kext (requires acidanthera/MacKernelSDK)
MACKERNELSDK=/path/to/MacKernelSDK ./scripts/build-kext.sh
```

### Repository Structure

```text
.
├── app/
│   └── Sources/
│       ├── AxiooPanelApp.swift   # MenuBarExtra entry point (LSUIElement)
│       ├── CameraController.swift# UVC camera presets, sliders, CMIO stream observer
│       ├── ContentView.swift     # Compact SwiftUI popover UI
│       ├── Hardware.swift        # Power profiles, CPU, EC, and battery readers
│       ├── IOKitBridge.swift     # IOKit IOUserClient wrapper
│       ├── PanelModel.swift      # State, timers, wake/AC re-apply, login item
│       ├── UVCBridge.c           # Non-exclusive IOKit USB UVC control requests
│       └── UVCBridge.h           # C bridging header for UVC controls
├── kext/
│   ├── AMDSleepFix.cpp           # AMDSleepFix 2.1.1 + AxiooPanelUserClient
│   ├── Info.plist
│   └── kmod_info.c
├── scripts/
│   ├── build-app.sh              # Build, ad-hoc sign, and zip Axioo Panel.app
│   ├── build-kext.sh             # Build AMDSleepFix.kext with MacKernelSDK
│   └── make-icon.swift           # Programmatic app icon generator
└── LICENSE
```

### Related Projects

- [cutefishaep/hype5x3](https://github.com/cutefishaep/hype5x3): OpenCore EFI configuration for Axioo HYPE 5 AMD X3
- [trulyspinach/SMCAMDProcessor](https://github.com/trulyspinach/SMCAMDProcessor): `AMDRyzenCPUPowerManagement.kext`
- [acidanthera/MacKernelSDK](https://github.com/acidanthera/MacKernelSDK): Kernel headers for building `AMDSleepFix.kext`

---

## Bahasa Indonesia

### Ringkasan

Axioo Panel adalah utilitas menu bar ringan untuk **Axioo HYPE 5 AMD X3** (AMD Ryzen 5 3500U / Radeon Vega 8) di macOS Hackintosh, berpasangan dengan `AMDSleepFix.kext` (`2.1.1+`).

Aplikasi ini hanya tampil di top bar (`LSUIElement = true`, tanpa ikon Dock dan tanpa jendela penuh). Klik ikonnya untuk membuka popover ringkas berisi pemantauan CPU/baterai, 4 pilihan profil daya bawaan OEM, serta pengaturan exposure/kecerahan webcam UVC otomatis.

### Fitur

- **Pantau real-time:** suhu CPU, daya paket CPU (Watt), rata-rata frekuensi CPU, dan persentase baterai di baris atas.
- **4 Profil Daya OEM:** mengubah batas daya STAPM/PPT AMD SMU langsung lewat tabel DSDT OEM (`\_SB.PCI0.SBRG.EC0.ITS0` / `EC0.LITS` -> `ALIB 0x0C`) melalui `AxiooPanelUserClient` di `AMDSleepFix.kext` `2.1.1+`.
- **Pertahankan profil:** menerapkan ulang profil yang dipilih secara otomatis saat bangun dari sleep, saat charger dicolok/dicabut, dan berkala tiap 2 menit jika EC me-reset batas daya.
- **Kontrol Kamera UVC (`Kamera`):** mengatasi exposure bawaan yang gelap pada webcam SunplusIT (`1bcf:5830`) langsung dari user-space (tanpa kext/sudo). Menyediakan toggle **Low-Light (Auto-FPS)** (`AE Priority = 1`), Auto/Manual exposure, slider Brightness, Backlight, Gamma, Gain, 3 preset cepat (**Bawaan**, **Terang**, **Manual**), dan penerapan otomatis lewat CoreMediaIO setiap kali aplikasi kamera (Meet, Zoom, FaceTime, Photo Booth) mulai aktif atau setelah bangun dari sleep.
- **Info hardware:** status charger, kesehatan baterai, suhu baterai, versi firmware EC (`MVER.SVER.KBDV.TVER`), dan status Fn Lock.
- **Pengaturan P-state CPU:** toggle P-state otomatis (PPM) via `AMDRyzenCPUPowerManagement.kext`.
- **Buka saat login:** integrasi native `SMAppService.mainApp`.
- **Tanpa password:** `AxiooPanelUserClient` memakai `kIOClientPrivilegeLocalUser`, sehingga user lokal yang sedang login bisa langsung mengganti profil daya tanpa diminta password.

### Profil Daya OEM

| Profil | Entri DSDT | Batas Daya OEM (`ITS0`) | Hasil Uji Beban 4-Core |
| :--- | :--- | :--- | :--- |
| **Hemat** | `ITS0[2]` | 10 W STAPM / 10 W Fast / 10 W Slow | ~9,8 W (~1,6 GHz) |
| **Seimbang** | `ITS0[3]` | 12 W STAPM / 12 W Fast / 12 W Slow | ~11,7 W (~1,9 GHz) |
| **Performa** | `ITS0[4]` | 15 W STAPM / 15 W Fast / 15 W Slow | ~14,6 W (~2,1-2,2 GHz) |
| **Turbo** | `ITS0[6]` | 15 W STAPM / 25 W Fast / 30 W Slow | ~25-28 W boost (hingga 3,1 GHz) |

> Diuji pada Axioo HYPE 5 AMD X3 (Ryzen 5 3500U) di macOS Tahoe `26.7.1`.

### Kebutuhan

- **Hardware:** Axioo HYPE 5 AMD X3 (atau board ODM AMD Picasso yang memiliki `EC0.ITS0` / `EC0.LITS` pada DSDT).
- **macOS:** macOS 13 Ventura atau lebih baru (`x86_64`), diuji pada macOS Tahoe `26.7.1`.
- **Kext:**
  - `AMDSleepFix.kext` **2.1.1+** di `EFI/OC/Kexts/` (wajib untuk profil daya OEM dan info EC).
  - `AMDRyzenCPUPowerManagement.kext` (untuk suhu, daya, frekuensi CPU, dan toggle PPM).
  - `SMCBatteryManager.kext` (untuk persentase, kesehatan, suhu baterai, dan status charger).

### Cara Pemasangan

1. Unduh `AxiooPanel-1.1.0.zip` dan `AMDSleepFix-2.1.1.zip` dari halaman [Releases](https://github.com/cutefishaep/AxiooPanel/releases).
2. Ekstrak `Axioo Panel.app` lalu pindahkan ke `/Applications/`.
3. Ganti `EFI/OC/Kexts/AMDSleepFix.kext` di partisi EFI OpenCore dengan `AMDSleepFix.kext` (`2.1.1`), lalu restart.
   - Jika sudah memakai EFI dari [cutefishaep/hype5x3](https://github.com/cutefishaep/hype5x3), `config.plist` tidak perlu diubah.
4. Buka `/Applications/Axioo Panel.app` (saat pertama dibuka, klik kanan -> **Open** jika muncul peringatan aplikasi ad-hoc).

### Keterbatasan Hardware

- **Kontrol kipas tidak tersedia:** DSDT/EC bawaan tidak mengekspos register RPM, PWM, atau kontrol kipas ke ACPI. Kecepatan kipas sepenuhnya diatur firmware EC.
- **Pembatas cas baterai tidak tersedia:** Register `ERAM` pada EC hanya menyediakan pembacaan status baterai (tidak ada register charge limit / charge inhibit di ACPI maupun WMI).
- **Toggle CPU Boost (CPB) disembunyikan:** `AMDRyzenCPUPowerManagement.kext` melaporkan `cpbSupported = false` pada Ryzen 5 3500U.

### Build dari Source

Membutuhkan Xcode Command Line Tools (`swiftc`, `clang`, `iconutil`, `codesign`).

```bash
# 1. Build Axioo Panel.app (hasil di build/app/)
./scripts/build-app.sh

# 2. Build AMDSleepFix.kext (butuh acidanthera/MacKernelSDK)
MACKERNELSDK=/path/to/MacKernelSDK ./scripts/build-kext.sh
```
