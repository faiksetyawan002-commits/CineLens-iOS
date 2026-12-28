# CineLens — Aplikasi Kamera Sinematik iPhone (iOS 17+)

CineLens adalah aplikasi kamera native iOS berbasis **SwiftUI**, **AVFoundation**, **Core Image**, **Metal**, dan **Vision** untuk foto & video sinematik dengan fokus utama pada **Rack Focus & Depth Bokeh**.

## Fitur Sinematik Utama

1. **Rack Focus & Depth Bokeh Real-Time (`f/1.4` – `f/16`)**
   - **Tap-to-Rack-Focus**: Ketuk objek di layar untuk transisi fokus halus (*cubic ease-in-out*).
   - **Dual Focus Marks (`A` & `B`)**: Simpan titik fokus **A** dan **B** (`+A` / `+B`, atau tekan lama untuk memperbarui), lalu tekan **RACK** untuk menarik fokus `A ↔ B` otomatis (`0.6s` – `3.0s`).
   - **Multi-Source Depth Engine**: Menggunakan hardware `AVDepthData` (iPhone Dual/Triple/TrueDepth), segmentasi subjek neural (`VNGeneratePersonSegmentationRequest`) untuk single-lens, dan bidang fokus radial optik sebagai fallback.

2. **Foto & Video Sinematik**
   - Mode **FOTO**, **CINEMA**, dan **PRO**.
   - Rekam video **HEVC / H.264** + audio AAC (`24 / 30 / 60 FPS`, `1080p / 4K`) langsung ke Galeri Foto iPhone.

3. **Color Grading 3D LUT & Monitoring Pro**
   - Preset LUT real-time: **Natural**, **Teal & Orange**, **Kodak 2383**, **Noir 35mm**, **Golden Hour**, dan **Cine Log** + kontrol intensitas LUT, **Halation**, dan **Vignette**.
   - Kontrol manual **ISO**, **Shutter Speed**, **EV Bias**, **White Balance (Kelvin)**, **Focus Peaking**, **Zebra**, **Luma Histogram**, **Audio VU Meter**, framing **2.39:1 Anamorphic / 16:9 / 9:16**, dan grid **3x3 / Golden Ratio**.

---

## Cara Impor & Pasang ke iPhone (Dari Windows maupun Mac)

Karena iOS mewajibkan kompilasi lewat toolchain Apple (Xcode / macOS SDK), file `.ipa` dapat dihasilkan melalui **GitHub Actions (gratis, tanpa perlu Mac)** lalu dipasang ke iPhone langsung dari Windows.

### Opsi 1 — Dari Windows (Tanpa Mac) via GitHub Actions + Sideloadly / AltStore

1. **Push proyek ini ke GitHub**:
   - Buat repository baru di GitHub (misalnya `CineLens-iOS`), lalu jalankan dari folder proyek ini:
     ```bash
     git remote add origin https://github.com/<USERNAME>/CineLens-iOS.git
     git push -u origin main
     ```
2. **Download file `.ipa` dari GitHub Actions**:
   - Buka tab **Actions** di repository GitHub Anda → tunggu workflow **Build CineLens iOS IPA** selesai (hijau).
   - Klik workflow run tersebut → di bagian **Artifacts**, unduh **`CineLens-IPA`** lalu ekstrak untuk mendapatkan **`CineLens-unsigned.ipa`**.
3. **Impor / Instal ke iPhone dari Windows**:
   - Instal dan buka **Sideloadly** (atau **AltStore**) di Windows, lalu hubungkan iPhone ke PC via kabel USB (atau Wi-Fi sync).
   - Tarik (*drag & drop*) file **`CineLens-unsigned.ipa`** ke Sideloadly.
   - Masukkan Apple ID Anda → klik **Start** untuk menandatangani (*sign*) dan memasang aplikasi langsung ke iPhone.
   - Di iPhone, buka **Pengaturan → Umum → Manajemen VPN & Perangkat**, lalu ketuk Apple ID Anda dan pilih **Percayai (Trust)**.
   - Buka **CineLens** di iPhone dan izinkan akses Kamera, Mikrofon, serta Galeri Foto!

> **Catatan**: Dengan Apple ID gratis, aplikasi *sideload* berlaku 7 hari dan bisa diperpanjang otomatis lewat Sideloadly/AltStore. Jika Anda memiliki akun Apple Developer berbayar, aplikasi bisa dipasang via Xcode / TestFlight dengan masa berlaku 1 tahun.

### Opsi 2 — Langsung via Mac & Xcode

1. Salin folder proyek ini ke Mac.
2. Buka `CineLens.xcodeproj` di **Xcode 15/16+**.
3. Pilih target **CineLens → Signing & Capabilities → Team** (pilih akun Apple ID / Developer Anda).
4. Hubungkan iPhone fisik via kabel/Wi-Fi, lalu tekan **Cmd + R**.
