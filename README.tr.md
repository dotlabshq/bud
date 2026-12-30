<p align="center"><img src="Resources/AppIcon-1024.png" width="128" alt="Bud uygulama simgesi"></p>
<h1 align="center">Bud</h1>
<p align="center"><b>It grows out of your Dock.</b><br>
Claude Code çalışırken macOS Dock'undan tomurcuklanan,<br>iş bitince Dock'a geri karışan bir cam damla. Codex bir turu bitirince de haber verir.</p>
<p align="center"><a href="README.md">English</a> · <b>Türkçe</b></p>

![Bud Dock'tan kopuyor, limitleri gösteriyor, izin istiyor ve geri karışıyor](docs/images/bud.gif)

Çalışan bir şey yokken ekranında da bir şey yoktur. Claude Code çalışmaya başlayınca Dock'un kenarından bir damla kopar.
İçindeki sıvı, 5 saatlik Claude limitinin ne kadarını kullandığını gösterir.

Swift ile yazıldı (AppKit + SwiftUI). Dış bağımlılığı, hesabı ve telemetrisi yok.
Arayüz İngilizce açılır; Türkçe için **Settings › Language › Türkçe**. Aşağıdaki menü adları Türkçe arayüze göredir.

## Ne gösterir?

| | |
| --- | --- |
| ![Üç damlacıklı damla](docs/images/working.png) | **Çalışıyor.** İlk oturum için bir damla, diğerleri için en çok üç damlacık. |
| ![Kullanım yüzdeleri](docs/images/limits.png) | **Üzerine gelince.** 5 saatlik ve haftalık kullanım. |
| ![Bekleme yazısı](docs/images/waiting.png) | **Bekliyor.** Hangi oturumun seni beklediği. Tıklayınca o uygulama öne gelir. |
| ![Onay ve ret düğmeli komut](docs/images/permission.png) | **İzin istiyor.** Komutu oradan onayla ya da reddet. Başta kapalıdır, [aşağıya bak](#izin-isteklerini-yanıtlama). |
| ![Onay işareti](docs/images/done.png) | **Bitti.** Önce ✓, sonra proje, süre ve cevabın ilk cümlesi. |
| ![Kırmızı kenarlı hata yazısı](docs/images/error.png) | **Hata.** ✕ ve kırmızı kenar; örneğin limit dolduğunda. |

Gerisi için damlaya sağ tıkla ya da menü çubuğundaki simgeyi kullan:

- **Oturumlar.** Bud'dan önce açılanlar dahil bütün Claude Code oturumları.
- **Limitler.** 5 saatlik, haftalık ve modele özel kullanım, sıfırlanma saatleri; %80, %90 ve %100'de uyarı.
- **ntfy.** İstediğin sunucudaki istediğin kadar [ntfy](https://ntfy.sh) konusuna abone ol; mesajlar damlada görünür.
- **Uyanık tut.** 1, 4 ya da 8 saat, süresiz ya da yalnızca Claude Code çalışırken.

## Kurulum

Apple Silicon bir Mac ve macOS 14 ya da üstü gerekir. Yalnızca macOS 27'de denendi.

### İndirme

1. [Son sürümden](https://github.com/dotlabshq/bud/releases/latest) `Bud-<sürüm>.zip` dosyasını indir, aç ve **Bud**'u Uygulamalar'a taşı.
2. Paket Apple Developer ID ile imzalı olmadığı için macOS ilk açılışta engeller. Bir kez açmayı dene, sonra
   **Sistem Ayarları › Gizlilik ve Güvenlik**'te **Yine de Aç**'a bas.

İmzasız bir uygulama çalıştırmak istemezsen kendin derle:

### Kaynaktan derleme

macOS 26 ya da daha yeni SDK gerekir (Xcode 26 ya da onun Command Line Tools'u).

```bash
git clone https://github.com/dotlabshq/bud.git && cd bud
make install      # derler, /Applications'a kopyalar ve açar
```

İlk açılışta Claude Code ve Codex'e hook eklemeyi teklif eder. Ayar dosyalarının yedeği `~/.bud/backups/` altına alınır,
mevcut hook'larına dokunulmaz. **Ayarlar › Bağlantılar**'dan geri alabilirsin.

Erişilebilirlik ya da ekran kaydı izni gerekmez.

## İzin isteklerini yanıtlama

Claude Code'un izin sorularını damladan yanıtlamak için **Ayarlar › Bağlantılar › İzinleri damladan yanıtla**'yı aç.
Claude kendi penceresinde de sormaya devam eder; hangisini önce yanıtlarsan o geçerli olur.

- ✓ yalnızca komutun **tamamı** damlada görünüyorsa çıkar. Çok uzun, çok satırlı ya da gizli karakter içeren komutlarda,
  dosya düzenlemelerinde ve MCP çağrılarında yerine seni Claude'a götüren **Aç** düğmesi görünür.
- Bud hiçbir şeyi kendiliğinden onaylamaz, komutu değiştirmez, kalıcı izin eklemez.
- Bud kapalıysa ya da 55 saniye içinde yanıt vermezsen soru Claude'da kalır.
- İstekler yalnızca senin kullanıcının açabildiği bir Unix soketinden geçer. Komutlar diske ya da günlüğe yazılmaz.

## Kendi olaylarını gönder

```bash
~/.bud/hook.sh custom '{"kind":"done","title":"Testler","message":"212 test geçti"}'
~/.bud/hook.sh custom '{"kind":"error","title":"Deploy","message":"staging başarısız"}'
```

`kind`: `working`, `waiting`, `done`, `error` ya da `info`.

Codex'te zaten bir `notify` ayarın varsa Bud ona dokunmaz. İkisini küçük bir betikten çağır:

```bash
#!/bin/bash
~/.bud/hook.sh codex "$1"
senin-eski-programin "$1"
```

## Nasıl çalışır?

```
Claude Code hook'ları, Codex notify ─► ~/.bud/hook.sh ─► 127.0.0.1 (EventServer) ─┐
Claude Code izin soruları ───────────► ~/.bud/permission.sh ─► Unix soketi ───────┤
~/.claude/sessions/*.json ───────────► ClaudeSessionWatcher ──────────────────────┤
claude -p /usage, statusline ────────► limitler ──────────────────────────────────┤
ntfy sunucuları ─────────────────────► NtfyClient ────────────────────────────────┤
                                                                                  ▼
   DropDirector (ne gösterilecek) ─► DropEngine (hareket) ─► LiquidShape (cam) ─► OverlayPanel
```

- Olay sunucusu yalnızca `127.0.0.1`'i dinler ve `~/.bud/token` içindeki anahtarı ister.
- Kullanım bilgisi Claude Code'un kendi `/usage` komutundan gelir. Bud kimlik bilgilerini okumaz.
- Bud yalnızca abone olduğun ntfy sunucularına bağlanır. Kullanımı okurken çalışan `claude`, her zamanki gibi Anthropic ile konuşur.
- Dock'un yeri macOS'un belgelenmemiş bir çağrısıyla (`CoreDockGetRect`) okunur, bu yüzden Bud App Store'a konamaz.
  Apple bunu kaldırırsa ya da Dock gizli / yandaysa damla ekranın sağ altından çıkar.

## Geliştirme

```bash
make run                   # paketlemeden çalıştır
swift test                 # testler
scripts/render-media.sh    # yukarıdaki görselleri yeniden üret
```

Görünüm ve hareket [`design/`](design/SPEC.md) klasöründe tanımlı. `design/reference/reference.html` tarayıcıda açılır; motor
`golden.json` ile tick tick test edilir, bu yüzden sabitlerini değiştirme.

Menüyü **⌥** basılıyken açarsan bütün durumları, ağır çekimi ve hizalamayı içeren **Geliştirici** alt menüsü görünür.

## Sorun giderme

- **Tepki yok:** `curl http://127.0.0.1:$(cat ~/.bud/port)/health` "ok" demeli. Diyorsa yeni bir agent oturumu aç.
- **Limitler yok:** `claude` komutu kurulu ve abonelikle oturum açılmış olmalı.
- **Damla Dock'la birleşmiyor:** menüyü ⌥ ile aç, **Hizayı göster** ve altındaki seçenekleri kullan.
- **Başka bir Mac'te "Bud açılamıyor":** paketler geçici imzalı. Sistem Ayarları › Gizlilik ve Güvenlik'ten izin ver ya da orada derle.
- **Kaldırmak:** **Ayarlar › Bağlantılar**'dan hepsini kapat, Bud'dan çık, uygulamayı ve `~/.bud` klasörünü sil.

## Bilinen eksikler

- Codex yalnızca biten turları bildirdiği için o çalışırken damla çıkmıyor; limiti, bekleme durumu ve izin soruları gösterilmiyor.
- Açık görünüm ve varsayılan dışındaki Dock boyutları ayrıntılı denenmedi.

## Lisans

[MIT](LICENSE). Bud bağımsız bir projedir; Anthropic, OpenAI ya da Apple ile bağlantısı yoktur.
