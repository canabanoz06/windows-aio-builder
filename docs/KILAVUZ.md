# Windows AIO Builder · Ayrıntılı Kılavuz (Türkçe)

[← README](../README.md)

## Başlatma
**Tek dosya:** `WindowsAIOBuilder.exe` dosyasına çift tıkla; yanında başka dosya gerekmez. Yönetici yetkisini kendisi ister. Program İngilizce açılır; Ayarlar → Language menüsünden Türkçeye geçebilirsin.

**Betik olarak:** `Baslat.bat` dosyasına çift tıkla.

**EXE'yi yeniden derlemek için:** `Build-Exe.ps1` dosyasını çalıştır. Çıktı `dist\WindowsAIOBuilder.exe` dosyasıdır; kurulu Windows ADK'daki oscdimg dosyaları içine gömülür (`-NoAdkTools` ile gömülmez). İnternet gerekmez; Windows ile gelen .NET Framework derleyicisi kullanılır.

**Gereksinimler**
- Windows 10 veya 11, PowerShell 5.1 (Windows'ta hazır gelir)
- ISO oluşturmak için **Windows ADK → Deployment Tools** (`oscdimg.exe`). Program kurulu ADK'yı kendisi bulur; yoksa tek tıkla indirip kurar. İstersen `oscdimg.exe` dosyasını programın yanındaki `tools\` klasörüne de koyabilirsin.
- Çalışma klasörü için bol boş alan (imaj sayısına göre 20–60 GB). Varsayılan çalışma klasörü `C:\AIO_Work`.

## Sayfalar
| Sayfa | Ne yapar |
|---|---|
| Kaynak ISO'lar | ISO ekle (sürükle-bırak da olur), sürümleri seç, sırala, AIO'daki adlarını düzenle |
| Sürüm Ayarları | Her sürüme ayrı **ayar profili**, **sürüm yükseltme** (ör. Pro → Education, DISM /Set-Edition) ve **ürün anahtarı** |
| Sürücüler | Sürücü klasörlerini, Windows sürümüne ve mimariye göre `install.wim` ve isteğe bağlı olarak `boot.wim` içine ekler |
| Diller | **Dil paketi yükleme** (internetten veya yerel kaynaktan), **kurulum dilleri** (önyüklemede dil menüsü), eklenen dillerin kurulumun ilk ekranındaki "Yüklenecek dil" listesinde seçilebilmesi, dil özellikleri |
| Güncellemeler | Seçili sürümlerin build ve mimarisine göre **güncelleme listesi** ve tek tek seçim; otomatik "en son" seçenekleri, Microsoft Defender imaj güncellemesi; elle .msu/.cab ekleme |
| Bileşenler | Hazır uygulamaları (Appx) kaldırma, Windows özelliklerini açma/kapatma, isteğe bağlı bileşenleri kaldırma, WinRE kaldırma, bileşen deposu temizliği, WIM'i yeniden oluşturma |
| İnce Ayarlar | 59 kayıt defteri ayarı ve grup ilkesi, hazır hizmet grupları ve **tüm hizmetlerin** başlangıç türünü tek tek değiştirme |
| Kişiselleştirme | İmaja dosya/klasör kopyalama, `.reg` dosyaları, varsayılan uygulamalar, Başlat ve görev çubuğu düzeni, OEM bilgileri ve logo, duvar kâğıdı, kilit ekranı |
| Katılımsız Kurulum | Yerel kullanıcı, ek kullanıcılar, parola, bilgisayar adı, saat dilimi, otomatik oturum, EULA/OOBE atlama, çalışma grubu / etki alanı, Wi-Fi profili; kurulum sonunda veya ilk oturumda program/betik/.reg çalıştırma |
| Ayarlar | Ön ayar kaydet/yükle, temel ISO, çıktı yolu, WIM/ESD, ei.cfg kaldırma, Windows 11 kontrol atlama, 4 GB bölme, tema, arayüz dili, Hakkında |
| İndirmeler | Microsoft kataloğundan ISO, **UUP dump ile tüm Windows 11 build'lerinden ISO**, resmi ISO sayfaları, ADK, Fido, Rufus, sürücü kaynakları |
| Oluştur | Özet, indirme ve yükleme çubukları, renkli günlük, iptal |

## Windows ISO indirme
1. Microsoft Medya Oluşturma Aracı'nın resmi kataloğu (`products.cab`) download.microsoft.com'dan alınır: Windows 11 (x64) ve Windows 10 22H2 (x64 / x86), 38 dil, bireysel ve kurumsal.
2. Seçilen tam kurulum imajı (`.esd`) Microsoft sunucusundan iner; kesilirse kaldığı yerden devam eder; SHA-1 katalogdakiyle karşılaştırılır.
3. DISM ile ISO yapısına çevrilir ve önyüklenebilir ISO yapılır; ISO, Kaynak ISO'lar listesine eklenir.

### UUP dump ile Windows 11 (tüm build'ler)
1. Dosya listesi UUP dump'tan alınır; Windows dosyaları Microsoft'un Windows Update sunucularından (`*.microsoft.com`) iner, her birinin SHA-1 değeri doğrulanır. Microsoft dışı adresler reddedilir. İndirme adreslerinin süresi dolarsa (HTTP 403) yeni adresler otomatik alınır.
2. Parçaları ISO'ya birleştirmek için UUP dump'ın açık kaynak dönüştürücüsü (abbodi1406 convert-UUP.cmd, wimlib, 7-Zip) uupdump.net'ten indirilir, SHA-256 ile doğrulanır ve yönetici olarak çalıştırılır. Başlatmadan önce program bunu sorar.
3. Çalışma klasörü `C:\AIO_UUP\...`; ~25 GB boş alan gerekir. Yarıda kalırsa indirilenler korunur.

## Otomatik indirmeler
- **Depolama sürücüleri:** Intel RST/VMD, Intel RST (eski nesil), AMD RAID, Windows 7 NVMe (KB3020369 + KB3125574), Windows 7 için Fresco Logic ve Intel USB 3. Microsoft Update Catalog'dan iner; Microsoft imzası doğrulanmayan dosya kullanılmaz. Intel USB 3 sürücüsü Internet Archive kopyasından iner, SHA-256 değeri programa sabitlenmiştir.
- **Windows ADK:** `oscdimg` bulunamazsa `adksetup.exe` Microsoft'tan indirilir, imzası doğrulanır, yalnızca Deployment Tools sessizce kurulur.
- **Güncellemeler:** toplu güncellemeler, .NET, servis yığını, Windows 7 (2020-01) / Windows 8.1 (2023-01) son güncellemeleri.
- **Dil paketleri (Windows 10 22H2 / 11):** dosya listesi UUP dump API'sinden, dosyalar Microsoft sunucularından; SHA-1 ve Microsoft imzası doğrulanır.
- **Microsoft Defender:** Microsoft'un resmi imaj güncelleme paketi ve aracı (`DefenderUpdateWinImage.ps1`).
- Önbellek: `C:\ProgramData\WindowsAIOBuilder\DriverCache`.

## Ayar profilleri
Bileşenler ve İnce Ayarlar sayfalarında seçim yap, Sürüm Ayarları sayfasında profil olarak kaydet ve sürümlere ata. Kişiselleştirme sayfası tüm sürümler için ortaktır; yalnızca "(Özelleştirme yok)" seçilen sürümlere uygulanmaz.

## Çok dilli kurulum
1. Her dil için o dildeki bir Windows ISO'sunu ekle.
2. Diller → Kurulum Dilleri bölümünden ek dilleri seç.
3. ISO açılırken bir menü çıkar: `Windows Setup - Türkçe (tr-TR)`, `Windows Setup - English (US) (en-US)` …
4. "Kurulan Windows'ta da kullanılsın" açıksa karşılama ekranı, bölge, klavye ve arayüz de o dilde ayarlanır.
5. Dil paketi eklenen imajlardan DISM /Gen-LangINI ile `lang.ini` üretilir ve kurulum ortamına kopyalanır; eklenen diller kurulumun ilk ekranında seçilebilir.

## Notlar
- Temel ISO olarak **Windows 10** önerilir.
- Seçilen tüm imajlar temel ISO ile aynı mimaride olmalıdır (x64 veya x86).
- Windows 7'yi yeni donanıma kuracaksan USB 3 ve NVMe sürücüleri ekle; UEFI'de CSM gerekebilir.
- `install.wim` 4 GB'ı aşarsa bölme seçeneğini aç ya da Rufus kullan.
- "Kurulum sonu" komutları SetupComplete.cmd ile SİSTEM hesabında çalışır (OEM anahtarlı sistemlerde Windows bunu çalıştırmaz); "İlk oturum" komutları ilk yönetici oturumunda çalışır.
- Yanıt dosyasındaki parolalar açık metin saklanır; böyle ISO'ları paylaşma. Ön ayarlara parola yazılmaz.
- Disk bölümlendirme bilinçli olarak otomatik yapılmaz.
- Çalışma klasörü NTFS olmayan bir sürücüdeyse (exFAT/FAT32) imajlar `C:\AIO_Mount` klasörüne bağlanır. Program kapanırken bağlı imajları, kayıt defteri kovanlarını ve geçici dosyaları temizler.
