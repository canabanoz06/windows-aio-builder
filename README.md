<div align="center">

# 💿 Windows AIO Builder

**One ISO. Every Windows. Your way.**
Merge Windows 7, 8, 8.1, 10 and 11 into a single bootable all-in-one setup ISO — with drivers, updates, languages, tweaks and unattended setup baked in.

[![Release](https://img.shields.io/github/v/release/canabanoz06/windows-aio-builder?color=E8590C&label=download)](https://github.com/canabanoz06/windows-aio-builder/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/canabanoz06/windows-aio-builder/total?color=2F5DB3)](https://github.com/canabanoz06/windows-aio-builder/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-1E7A46)](LICENSE)
![Platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-555)
![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE)
[![Buy Me a Coffee](https://img.shields.io/badge/Buy%20me%20a%20coffee-☕-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/lancelotcan)

**[⬇ Download the latest release](https://github.com/canabanoz06/windows-aio-builder/releases/latest)** · **[💬 Give feedback](https://github.com/canabanoz06/windows-aio-builder/issues/new/choose)** · **[☕ Buy me a coffee](https://buymeacoffee.com/lancelotcan)** · **[🇹🇷 Türkçe](#-türkçe)**

<img src="docs/screenshots/hero.png" alt="Windows AIO Builder screenshots" width="900">

</div>

---

## ✨ Why Windows AIO Builder?

Making a multi-edition Windows ISO usually means hours of DISM commands, registry hives and boot files. Windows AIO Builder turns all of it into a clean, guided **12-step app** — a single `.exe`, no installation, nothing to configure.

- 🧩 **All Windows versions in one ISO** — Windows 7 · 8 · 8.1 · 10 · 11, x64 or x86, as many editions as you like, in any order and with your own names.
- ⬇️ **Download Windows straight from Microsoft** — official Media Creation Tool catalog *and* **every Windows 11 build via UUP dump** (21H2 → latest, Insider builds too), in 38 languages, all files SHA-1 verified.
- 🔄 **Always up to date** — picks the right cumulative updates, .NET updates, servicing stack and Defender definitions for *each* image from the Microsoft Update Catalog. You choose exactly which ones.
- 🌍 **Truly multilingual setup** — a boot menu to pick the setup language, language packs downloaded automatically, and languages selectable on the first setup screen.
- 🚀 **Ready for modern hardware** — Intel RST/VMD, AMD RAID and Windows 7 NVMe/USB 3 drivers downloaded and signature-checked automatically. Windows 11 TPM/Secure Boot/CPU checks can be skipped.
- 🧹 **Debloat & tweak** — remove preinstalled apps, Copilot, Recall, telemetry, ads and more; turn features on/off; change any service's startup type.
- 🤖 **Unattended setup** — local and extra users, computer name, time zone, skip OOBE, domain/workgroup join, Wi-Fi profile, scripts after setup.
- 🔒 **Safety first** — downloads only from Microsoft servers (non-Microsoft addresses are rejected), SHA-1/SHA-256 and Microsoft signature checks everywhere, nothing is ever changed on your running system.

## 📸 Screenshots

| | |
|---|---|
| **Source ISOs** — add ISOs, pick and rename editions<br><img src="docs/screenshots/en_sources.png" width="440"> | **Downloads** — Microsoft catalog & all Windows 11 builds<br><img src="docs/screenshots/en_downloads.png" width="440"> |
| **Languages** — language packs, setup language menu<br><img src="docs/screenshots/en_languages.png" width="440"> | **Updates** — exact updates for each image<br><img src="docs/screenshots/en_updates.png" width="440"> |
| **Tweaks** — privacy, UI and service settings<br><img src="docs/screenshots/en_tweaks.png" width="440"> | **Unattended setup** — users, OOBE, network<br><img src="docs/screenshots/en_unattended.png" width="440"> |
| **Drivers** — automatic storage & USB drivers<br><img src="docs/screenshots/en_drivers.png" width="440"> | **Build** — summary, download & install progress, log<br><img src="docs/screenshots/en_build.png" width="440"> |

## 🧰 Everything it can do

| Step | What you get |
|---|---|
| **Source ISOs** | Drag & drop ISOs; every edition is listed with build, language and size. Tick, reorder and rename what goes into the AIO. |
| **Edition settings** | A different settings profile per edition, edition upgrades (e.g. Pro → Education via DISM `/Set-Edition`) and product keys. |
| **Drivers** | Add driver folders per Windows version/architecture, into `install.wim` and/or `boot.wim`. Export this PC's drivers in one click. Automatic Intel RST/VMD, AMD RAID, Windows 7 NVMe & USB 3 drivers. |
| **Languages** | Download language packs and features (spell check, OCR, speech, handwriting) from Microsoft; make them selectable during setup (`lang.ini`); set default language/region; multi-language **boot menu**. |
| **Updates** | A detailed list of updates matching your images (latest and previous cumulative updates, previews, .NET, servicing stack, Windows 7/8.1 final updates). Automatic "latest" options and Microsoft Defender offline update. |
| **Components** | Remove Appx apps (Copilot, Teams, Xbox, Bing, Clipchamp…), enable/disable features (.NET 3.5, Hyper-V, WSL, Sandbox, SMB1…), remove capabilities, remove WinRE, clean up the component store, rebuild the WIM. |
| **Tweaks** | 59 registry tweaks and policies (privacy, telemetry, Windows Update, BypassNRO, classic context menu, taskbar…) and full service startup control. |
| **Personalization** | Copy files into the image, apply `.reg` files, default app associations, Start/taskbar layout, OEM info & logo, wallpaper and lock screen. |
| **Unattended setup** | Answer file with users, password, computer name, time zone, auto logon, skip EULA/OOBE, workgroup/domain join, Wi-Fi, and programs/scripts at end of setup or first sign-in. |
| **Settings** | Presets (save/load everything), base ISO, WIM/ESD compression, remove `ei.cfg`, skip Windows 11 checks, split for FAT32, **gray or warm theme**, **English / Türkçe interface**. |
| **Downloads** | Windows 10/11 ISOs from Microsoft's official catalog, **all Windows 11 builds via UUP dump**, Windows ADK auto-install, links to Rufus, Fido and driver sites. |
| **Build** | Summary, separate **download** and **install** progress bars, colored log, cancel with automatic cleanup. |

## 🚀 Getting started

1. **[Download `WindowsAIOBuilder.exe`](https://github.com/canabanoz06/windows-aio-builder/releases/latest)** and run it (it asks for administrator rights — DISM needs them).
2. Add your ISOs on **Source ISOs** — or download them on the **Downloads** page.
3. Go through the steps you need; everything is optional.
4. Press **Build AIO** on the last page. Done! ✅

**Requirements:** Windows 10 or 11 · PowerShell 5.1 (built in) · ~20–60 GB free space on C: · Windows ADK Deployment Tools for `oscdimg.exe` — *the app downloads and installs it for you with one click if it's missing.*

> 💡 Use a **Windows 10 ISO as the base ISO**: its setup can install every Windows from 7 to 11 and doesn't enforce Windows 11 hardware checks.

### Run from source / build the exe
```powershell
# run the script directly
.\Baslat.bat
# build the single-file exe (uses the .NET Framework compiler that ships with Windows)
.\Build-Exe.ps1               # embeds oscdimg from your local Windows ADK
.\Build-Exe.ps1 -NoAdkTools   # public release build: no Microsoft ADK files inside
```

## 💬 Feedback wanted!

This is a brand-new project and **your feedback shapes what comes next**. 🙏

- 🐞 Found a bug? → [Report it](https://github.com/canabanoz06/windows-aio-builder/issues/new?template=bug_report.yml) (the **Save log** button on the Build page helps a lot)
- 💡 Have an idea? → [Suggest a feature](https://github.com/canabanoz06/windows-aio-builder/issues/new?template=feature_request.yml)
- ✉️ Prefer email? → **[canabanoz@gmail.com](mailto:canabanoz@gmail.com)**
- 🌐 Want the app in your language? Translations are a simple text table in `build/i18n` — PRs are very welcome!
- ⭐ If it saved you time, **star the repo** — it really helps others find it.

## ☕ Support

Windows AIO Builder is free and always will be. If it saved you hours of DISM work, you can keep the coffee flowing:

<a href="https://buymeacoffee.com/lancelotcan"><img src="https://img.buymeacoffee.com/button-api/?text=Buy%20me%20a%20coffee&emoji=%E2%98%95&slug=lancelotcan&button_colour=FFDD00&font_colour=000000&font_family=Bree&outline_colour=000000&coffee_colour=ffffff" alt="Buy me a coffee" height="48"></a>

## 🙏 Thanks

- **[UUP dump](https://uupdump.net)** — a huge thank-you! Windows 11 build lists, language pack file lists and the UUP-to-ISO conversion package come from uupdump.net. Please support their project.
- **abbodi1406** — [uup-converter-wimlib](https://github.com/abbodi1406/BatUtil), **wimlib** and **7-Zip**, used by the UUP conversion.
- **Microsoft** — Update Catalog, Windows ADK, Media Creation Tool catalog.

## ⚠️ Notes

- Download Windows only from official or trusted sources. Windows 7 / 8 / 8.1 can no longer be downloaded publicly; use your own licensed media.
- Passwords in the answer file (users, domain, Wi-Fi) are stored as plain text inside the ISO — don't share such ISOs. Presets never contain passwords.
- Disk partitioning is intentionally left to you during setup.
- You need valid licenses for the Windows editions you install. This project is not affiliated with Microsoft.

---

## 🇹🇷 Türkçe

**Tek ISO. Tüm Windows sürümleri. Tam istediğin gibi.**
Windows 7, 8, 8.1, 10 ve 11'i sürücüleri, güncellemeleri, dilleri, ince ayarları ve katılımsız kurulumuyla birlikte tek bir önyüklenebilir kurulum ISO'sunda birleştir.

**[⬇ Son sürümü indir](https://github.com/canabanoz06/windows-aio-builder/releases/latest)** · **[💬 Geri bildirim gönder](https://github.com/canabanoz06/windows-aio-builder/issues/new/choose)**

### ✨ Neden Windows AIO Builder?

Çok sürümlü bir Windows ISO'su hazırlamak genelde saatlerce DISM komutu, kayıt defteri kovanı ve önyükleme dosyasıyla uğraşmak demek. Windows AIO Builder bunların hepsini **12 adımlı**, sade bir uygulamaya dönüştürür: tek `.exe`, kurulum yok, ayar yok.

- 🧩 **Tüm Windows sürümleri tek ISO'da**: Windows 7 · 8 · 8.1 · 10 · 11, x64 ya da x86, istediğin kadar sürüm, istediğin sırada ve istediğin adla.
- ⬇️ **Windows'u doğrudan Microsoft'tan indir**: Medya Oluşturma Aracı'nın resmi kataloğu ve **UUP dump ile tüm Windows 11 build'leri** (21H2 → en yenisi, Insider dahil), 38 dil, tüm dosyalar SHA-1 doğrulamalı.
- 🔄 **Hep güncel**: her imaja uygun toplu güncellemeleri, .NET güncellemelerini, servis yığınını ve Defender tanımlarını Microsoft Update Catalog'dan bulur; hangilerinin ekleneceğini sen seçersin.
- 🌍 **Gerçek çok dilli kurulum**: önyüklemede kurulum dili menüsü, otomatik indirilen dil paketleri, kurulumun ilk ekranında seçilebilen diller.
- 🚀 **Yeni donanıma hazır**: Intel RST/VMD, AMD RAID ve Windows 7 NVMe/USB 3 sürücüleri otomatik iner, imzaları doğrulanır. Windows 11 TPM/Secure Boot/CPU kontrolleri atlanabilir.
- 🧹 **Sadeleştir ve ayarla**: hazır uygulamaları, Copilot'u, Recall'u, telemetriyi, reklamları kaldır; özellikleri aç/kapat; her hizmetin başlangıç türünü değiştir.
- 🤖 **Katılımsız kurulum**: kullanıcılar, bilgisayar adı, saat dilimi, OOBE atlama, etki alanı/çalışma grubu, Wi-Fi, kurulum sonrası betikler.
- 🔒 **Önce güvenlik**: yalnızca Microsoft sunucularından indirir (Microsoft dışı adresler reddedilir), her yerde SHA-1/SHA-256 ve Microsoft imzası denetimi yapar; çalışan sistemine asla dokunmaz.

### 📸 Ekran görüntüleri

| | |
|---|---|
| **Kaynak ISO'lar**<br><img src="docs/screenshots/tr_sources.png" width="440"> | **İndirmeler**<br><img src="docs/screenshots/tr_downloads.png" width="440"> |
| **Diller**<br><img src="docs/screenshots/tr_languages.png" width="440"> | **Oluştur**<br><img src="docs/screenshots/tr_build.png" width="440"> |

### 🚀 Başlangıç

1. **[`WindowsAIOBuilder.exe`'yi indir](https://github.com/canabanoz06/windows-aio-builder/releases/latest)** ve çalıştır (DISM için yönetici yetkisi ister).
2. Program İngilizce açılır; **Settings → Language → Türkçe** seçip "Apply and restart" ile Türkçeye geç.
3. ISO'larını **Kaynak ISO'lar** sayfasına ekle ya da **İndirmeler** sayfasından indir.
4. İhtiyacın olan adımları ayarla (hepsi isteğe bağlı) ve **AIO Oluştur**'a bas. ✅

**Gereksinimler:** Windows 10 veya 11 · PowerShell 5.1 (hazır gelir) · C: sürücüsünde ~20–60 GB boş alan · `oscdimg.exe` için Windows ADK Deployment Tools. *Eksikse program tek tıkla kendisi indirip kurar.*

> 💡 Temel ISO olarak **Windows 10 ISO'su** kullan: kurulumu 7'den 11'e kadar her Windows'u kurabilir ve Windows 11 donanım kontrolü yapmaz.

### 💬 Geri bildirimini bekliyorum!

Proje yepyeni ve **bundan sonrasını senin geri bildirimin belirleyecek**. 🙏
- 🐞 Hata mı buldun? → [Bildir](https://github.com/canabanoz06/windows-aio-builder/issues/new?template=bug_report.yml) (Oluştur sayfasındaki **Günlüğü kaydet** çok yardımcı olur)
- 💡 Fikrin mi var? → [Öner](https://github.com/canabanoz06/windows-aio-builder/issues/new?template=feature_request.yml)
- ✉️ E-postayı mı tercih edersin? → **[canabanoz@gmail.com](mailto:canabanoz@gmail.com)**
- 🌐 Programı kendi dilinde mi görmek istiyorsun? Çeviriler `build/i18n` içinde basit bir metin tablosu; katkılara açığız!
- ⭐ İşine yaradıysa **yıldız ver**; başkalarının da bulmasını sağlar.
- ☕ Destek olmak istersen: **[Bana bir kahve ısmarla](https://buymeacoffee.com/lancelotcan)**. Program ücretsiz ve hep ücretsiz kalacak.

### 🙏 Teşekkürler

**[UUP dump](https://uupdump.net)** ekibine çok teşekkürler! Windows 11 build listeleri, dil paketi dosya listeleri ve UUP'den ISO dönüştürme paketi uupdump.net sayesinde mümkün. Lütfen projelerini destekleyin. Ayrıca abbodi1406 (uup-converter-wimlib), wimlib, 7-Zip ve Microsoft'a teşekkürler.

---

<div align="center">

Made with ❤️ by **Can Abanoz** · [✉️ canabanoz@gmail.com](mailto:canabanoz@gmail.com) · [MIT License](LICENSE) · [☕ Buy me a coffee](https://buymeacoffee.com/lancelotcan)

</div>
