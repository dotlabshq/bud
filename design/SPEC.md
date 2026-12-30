# Tasarım ve hareket

Ölçüler punto (pt), referans Dock yüksekliği **60**. Gerçek Dock yüksekliği `H` ise her uzunluk `s = H / 60` ile çarpılır. Motor 60'lık uzayda çalışır, `s` yalnızca çizimde uygulanır.
`D` = Dock camının sağ kenarı, `CY` = Dock camının dikey ortası. Referansta D=290, CY=132. y aşağı doğru artar (AppKit'te çevir).

## Damlalar
Beş damla her zaman vardır, boşta Dock'un içinde saklanır: `0` Claude, `1` Codex, `2-4` alt görevler.
Hepsi kapsüldür: köşe yarıçapı = yükseklik / 2. `x`, `y` merkezdir.

### Hedefler
| Durum | Claude genişliği | Codex genişliği | Alt görevler |
|---|---|---|---|
| `idle` | Dock içinde | Dock içinde | Dock içinde |
| `work` | 44 | 44 | görünür |
| `open` (üzerine gelme) | 178 | 104 | görünür |
| `ask` (izin) | 170 | 44 | görünür |
| `done` | 44 | 44 | Dock içinde |

- Dock içindeki hedef: `x = D - 26`, `y = CY`, `w = h = 40` (alt görevlerde 16).
- Claude: sol kenar **her zaman** `D + 30`, yükseklik 44. Yani yalnızca sağa doğru genişler.
- Codex çalışıyorsa: sol kenar = Claude'un sağ kenarı + 16, yükseklik 44. Çalışmıyorsa Dock içinde.
- Alt görev `i` (0, 1, 2): 18x18, `R` = son büyük damlanın sağ kenarı,
  `x = min(D + 374, R + 22 + (i > 1 ? 24 : 0))`, `y = CY + [-11, +13, -2][i]`. En çok üç tane çizilir.

## Hareket
Saniyede **60 sabit tick**. Kareler arası süreyi biriktir, her 1/60 saniye için bir adım at. Kare başına süre en çok 0,1 s sayılır.

Her damlanın `x, y, w, h` değerleri için ayrı ayrı:
```
v     = (v + (hedef - değer) * 0.055) * 0.79
değer = değer + v
```
- Hedef değişince hız **sıfırlanmaz**. Akışkanlık hissi buradan gelir.
- `idle -> work`: 7. tick'te (yaklaşık 0,12 s) kenarı geçer, 16. tick'te (0,27 s) en uzak noktaya gider (x=352.85, hedef 342), yaklaşık 45. tick'te durur.

### Esneme (yalnızca çizimde, motor değerini değiştirmez)
```
q = min(10, |vx| * 0.9)
çizilen w = w + q
çizilen h = h - q * 0.7
```

### Sıvı
- Görünen seviye her tick: `l = l + (limit - l) * 0.1`. `limit` = 5 saatlik pencerenin **kullanılan** yüzdesi.
- Damlanın içine, çizilen boyutun 7 küçüğü (her yandan 3,5) bir kapsül maskesiyle çizilir.
- `h' = çizilen h - 7`, `üst = y + h'/2 - h' * l/100`.
- Yüzey, damla genişliği 12 eşit parçaya bölünerek 13 noktayla çizilir:
  `Y(X) = üst + sin(t*3.2 + X*0.16) * m + vx * 0.5 * (X - x) / 22`
  `m` = `work` durumunda 1.6, diğerlerinde 0. `t` saniye. Son terim hareket ederken çalkalanmadır.
- Yalnızca damla Dock'tan çıkınca görünür: `x - w/2 > D + 2`.
- `w > 70` ise (yazı varken) ve `done` durumunda Claude'da gizlenir. Görünürlük anında değişir, solma yok.

### Cam birleşmesi
Dock şekli ve beş damla tek katmanda, tek renkle çizilir, sonra:
1. Gauss bulanıklığı, standart sapma **7**.
2. Alfa eşiği `alfa' = clamp(22 * alfa - 10, 0, 1)` (kenar 0,4545 ile 0,5 arasında).
3. İçeri doğru 1 pt kenar çizgisi.

Dock şekli: sağ kenar `D`, yükseklik 60, köşe 19. Simgeler, sıvı ve yazılar bu işlemden sonra, bulanıklaşmadan çizilir.

### Yazılar
Görünürken 0,2 s gecikme + 0,2 s `ease`. Kaybolurken **anında**. Yazı damlanın ortasındadır ve her karede `w` ile taşınır.

## Renkler
| Öğe | Değer |
|---|---|
| Damla dolgusu (düz renk yedeği) | `#548085` |
| Kenar çizgisi | `#BFDBDE`, %80 |
| Claude sıvısı | `#F0997B` |
| Codex sıvısı | `#85B7EB` |
| Onay düğmesi | zemin `#FFFFFF`, simge `#191919` |
| Ret düğmesi | zemin `#24474B`, simge beyaz |

Dolgu ve kenar referansta temsilîdir: gerçek uygulama Dock'un malzemesine uyar (`Sources/Bud/Dock/OverlayPanel.swift`). Sıvı renkleri sabittir.

## Yazı ve düğmeler
- SF Pro 12, normal 400, sayılar 500, beyaz. Komut: SF Mono 12. Öğe arası 6, komut ile düğme arası 10.
- Claude `open`: `5 saat %19  hafta %50`. Codex `open`: `5 saat %42`.
- `ask`: komut, sonra 28x28 yuvarlak ✓ ve ✕. Simge 15, çizgi 2.
- `done`: 20 pt ✓, çizgi 2.
- Veri yoksa `%0` değil `-` yaz ve sıvıyı çizme.

## Etkileşim
- `idle` ya da `work` iken üzerine gelince `open`, ayrılınca önceki durum.
- Algılama alanı: Claude damlası, soldan `D + 10`'dan başlar, sağdan 4 taşar, yükseklik 60. Boşta `D - 8` ile `D + 18` arası.
- `ask` üzerine gelmeyle kapanmaz.
- `done` 1700 ms sürer, sonra `idle`.
- Hareketi Azalt açıksa: konumlar doğrudan hedefe, dalga yok.

## Prototipte olmayan, burada tanımlanan davranışlar
- **✕:** Prototip `idle`'a döner. Gerçekte ret iletilir ve durum ajanın gerçek durumuna göre belirlenir.
- **Yalnızca Codex çalışıyorsa** Claude'un yerine geçer: sol kenar `D + 30`, mavi sıvı.
- **Codex izin isterse** onun damlası 170'e genişler, komut orada görünür.
- **Birden çok istek** sıraya girer, eskiden yeniye, tek tek gösterilir.
- **Biri biter, diğeri sürerse** yalnızca biten damla ✓ gösterip Dock'a döner.
- **Komut sığmıyorsa** damla en çok 320'ye genişler. Yine sığmıyorsa ✓ yerine `Terminalde aç` göster: kullanıcı görmediği bir komutu onaylamamalıdır.
- **Üçten çok alt görev:** üç damlacık çizilir, sayı `open` yazısına eklenir.

## Uygulamada tasarımdan ayrılan yerler
- **Küçük damlacıklar** alt görevleri değil, ilkinden sonraki çalışan oturumları gösterir.
- **Hata:** ✓ yerine ✕ ve kırmızı kenar (`#F2555A`).
- **İzin isteği** yer varsa 420'ye kadar genişler; komut yine sığmıyorsa ✓ / ✕ yerine `Aç` görünür.
- **Boşta üzerine gelme:** Dock'un kenarından açılan damla, imleç hâlâ oradayken kapanmaz.
- **Köşe yerleşimi:** Dock'un yanında yer yoksa damla ekranın sağ altından, alt kenardan 14 uzaklıkta çıkar.
- **Codex sıvısı** çizilmez, çünkü Codex limiti henüz okunmuyor.
