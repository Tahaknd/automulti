# ASO denetimi — AutoMulti (iOS), 2026-12-11

Yöntem: `.claude/skills/aso` (coreyhaines31/marketingskills, MIT). Veriler App Store Connect API'sinden
ve `itunes.apple.com/lookup`'tan okundu; tahmin yok.

| | |
|---|---|
| App id | 6833557713 · `com.tahacaliskan.automulti` |
| Canlı sürüm | 1.2 (10 Aralık 2026) · 1.3 review'da bekliyor |
| Kategori | Utilities (birincil) + Developer Tools (ikincil) |
| Diller | EN, TR |
| Fiyat | Ücretsiz, uygulama içi satın alma yok |
| Puan | **0 oy, 0 yorum** |
| Boyut | 1,9 MB |
| Olgunluk seviyesi | **Challenger** — marka bilinirliği yok, keşif tamamen anahtar kelimeye bağlı, sıkı puanlanır |

## Puan kartı

| # | Boyut | Ağırlık | Puan | Notlar |
|---|---|---|---|---|
| 1 | Başlık ve alt başlık | 20% | **2**/10 | Başlık 9/30 karakter, tek anahtar kelime yok |
| 2 | Açıklama | 15% | **6**/10 | İyi yazılmış ama ilk 3 satır fayda değil marka sesi; promo metni 113/170 |
| 3 | Görseller | 25% | **3**/10 | 9+9 ekran görüntüsü var ama **başlık metni yok**, önizleme videosu yok |
| 4 | Puan ve yorumlar | 20% | **0**/10 | Sıfır oy |
| 5 | Meta ve tazelik | 10% | **5**/10 | Güncel, 2 dil doğru; ikincil kategori yanlış, anahtar kelime alanı boş kalıyor |
| 6 | Dönüşüm sinyalleri | 10% | **4**/10 | Ücretsiz ve küçük (artı), sosyal kanıt yok |
| | **Toplam** | | **29,5/100 — F** | |

Bu puanın 20 puanı (yorumlar) bugün düzeltilemez, zamanla gelir. Senin kontrolündeki 80 puanın
29,5'ini alıyorsun. **Asıl kayıp başlık/alt başlık ve ekran görüntülerinde.**

---

## En hızlı üç kazanç

### 1. Başlık ve alt başlıkta 51 karakter boşa gidiyor (en büyük etki)

App Store aramasında **yalnızca başlık, alt başlık ve anahtar kelime alanı** indekslenir. Açıklama
indekslenmez. Şu an başlık "AutoMulti" — kimsenin aramadığı bir kelime — ve alt başlık
"Read what your car reports", içinde tek arama terimi yok. Yani uygulama bugün pratikte sadece
anahtar kelime alanıyla bulunabiliyor.

| Alan | Şimdi | Öneri | Karakter |
|---|---|---|---|
| Başlık (en) | `AutoMulti` | `AutoMulti: OBD2 Live Car Data` | 29/30 |
| Başlık (tr) | `AutoMulti` | `AutoMulti: OBD2 Araç Verisi` | 27/30 |
| Alt başlık (en) | `Read what your car reports` | `Live OBD2 data and readiness` | 28/30 |
| Alt başlık (tr) | `Arabanın söylediğini oku` | `Canlı OBD2 verisi ve muayene` | 28/30 |

Neden bu kelimeler: `OBD2` kategorinin en çok aranan terimi; `live data` / `canlı veri` uygulamanın
gerçekten yaptığı şey; `readiness` / `muayene` ise Türkiye'de insanların muayene öncesi aradığı şey ve
uygulama bunu gerçekten okuyor. **Bilerek kullanmadığım kelime: `teşhis` / `diagnosis`** — uygulama
teşhis koymuyor, başlıkta iddia etmek bütün tonu bozar. O terim anahtar kelime alanında kalıyor,
orada iddia değil sadece eşleşme.

### 2. Anahtar kelime alanında 15 ve 25 karakter boş

Başlık/alt başlıkta geçen kelimeyi anahtar kelimeye tekrar yazmak israf — Apple alanları birleştirip
eşleştiriyor. Yeni başlık `obd2`, `car`, `data`, `araç`, `verisi`, `muayene` kelimelerini zaten
taşıyacağı için bunlar alandan çıkıyor, yerine yenileri giriyor.

```
en (97/100)  obd,elm327,obdii,scanner,diagnostic,dtc,fault,code,ecu,engine,vehicle,sensor,inspection,bluetooth
tr (92/100)  obd,elm327,obdii,teşhis,arıza,kod,hata,dtc,motor,tarayıcı,araba,ecu,sensör,bluetooth,okuyucu
```

Eklenenler: `obdii` (yaygın ikinci yazım), `fault,code` / `arıza,kod,hata` (modül taraması bunları
gerçekten okuyor), `bluetooth` (adaptör tipi aranıyor), `okuyucu`. `can bus` ve `scan tool`
çıkarıldı — iki kelimelik terim boşlukla 2 karakter fazla yiyor, Apple zaten tekil kelimeleri
birleştiriyor.

### 3. Promo metni: 170 karakterin 113'ü kullanılıyor ve yeni sürümü anlatmıyor

Promo metni açıklamanın üstünde çıkar ve **yeni sürüm göndermeden değiştirilebilir** — yani 1.3
review'dayken bile bugün güncellenebilir.

```
en (164/170)
The module scan now reaches every make: ABS, airbag, body and comfort units, each with its own
part number, software version and fault memory. Read-only by default.

tr (165/170)
Modül taraması artık her markada: ABS, airbag, gövde ve konfor üniteleri, her biri kendi parça
numarası, yazılım sürümü ve arıza hafızasıyla. Varsayılan salt-okunur.
```

---

## Ekran görüntüleri — en büyük ikinci kayıp (ağırlık %25)

9 iPhone + 9 iPad görseli var, sayı yeterli. Sorun şu: **hepsi ham cihaz ekran görüntüsü, üstünde tek
kelime pazarlama metni yok.** Arama sonucunda kullanıcı ilk iki görseli yaklaşık 3 saniye görür;
`01-live.png` yoğun bir veri tablosu ve ne işe yaradığını kendi başına anlatmıyor.

Yapılacak: her görselin üst %15'ine tek satır başlık koy, ve sırayı değiştir.

| Sıra | Dosya | Önerilen başlık (en / tr) |
|---|---|---|
| 1 | `01-live` | Every number names the OBD request behind it / Her sayının yanında onu üreten OBD isteği |
| 2 | `02-readiness` | Inspection readiness, read from the car / Muayene hazırlığı, arabadan okunuyor |
| 3 | `07-report` | Every session becomes a report you can share / Her oturum paylaşılabilir bir rapor |
| 4 | `06-vehicle` | It knows the car from what the car says / Aracı, aracın kendi söylediğinden tanır |
| 5 | `03-adapter` | It measures your adapter, not just the car / Yalnızca arabayı değil adaptörü de ölçer |
| 6 | `04-traffic` | Every byte that went over the wire / Hat üzerinden geçen her bayt |

Eksik: **önizleme videosu yok.** 15-20 saniyelik bir ekran kaydı (bağlan → canlı veri → MARK'a bas)
dönüşümde ölçülebilir fark yaratan tek görsel ekleme.

---

## Diğer bulgular

**İkincil kategori "Developer Tools" yanlış.** Alıcı bir araç sahibi ya da usta, yazılımcı değil.
App Store'da Automotive kategorisi yok; `Utilities` + `Reference` daha doğru. Etkisi düşük, ama
bedava.

**Uygulama içinde değerlendirme istemi yok.** `SKStoreReviewController` kodun hiçbir yerinde geçmiyor.
Puan boyutu toplamın %20'si ve şu an sıfır. Başarılı bir oturum bittikten sonra (rapor ekranında,
oturumda hata yoksa) istenecek tek bir `requestReview` çağrısı, uzun vadede bu denetimdeki en yüksek
getirili değişiklik. Sürüş sırasında veya bağlantı hatasından sonra **sorulmamalı**.

**Açıklamanın ilk üç satırı.** İndekslenmiyor ama dönüşümü belirliyor; şu an marka sesiyle başlıyor
("Nothing more."). Kullanıcının aradığı cevabı ilk satıra taşımak dönüşümü artırır. Bu, başlık ve
alt başlık yerleştikten sonra yapılacak bir sonraki iş.

---

## Uygulama sırası

| # | İş | Etki | Emek | Sürüm gerekir mi |
|---|---|---|---|---|
| 1 | Promo metni (iki dil) | Orta | 5 dk | **Hayır** — bugün yapılabilir |
| 2 | Başlık + alt başlık + anahtar kelimeler | **Yüksek** | 15 dk | Evet — 1.3'ü review'dan çekip yeniden göndermek ya da 1.4'e bırakmak |
| 3 | Ekran görüntülerine başlık metni | **Yüksek** | 2-3 saat | Evet (görseller sürüme bağlı) |
| 4 | Önizleme videosu | Orta-yüksek | 2-3 saat | Evet |
| 5 | `requestReview` çağrısı | Yüksek (uzun vade) | 30 dk | Evet (kod değişikliği) |
| 6 | İkincil kategori → Reference | Düşük | 2 dk | Hayır |

**Dikkat:** 2, 3 ve 4 sürüm meta verisi. 1.3 şu an `WAITING_FOR_REVIEW`; bu alanları değiştirmek için
1.3'ün review'dan çekilmesi ve yeniden gönderilmesi gerekir, bu da sıradaki yerini kaybettirir
(1.3 bugün gönderildi, maliyeti yaklaşık bir gün). Alternatif: 1.3 geçsin, bunların hepsi 1.4'e girsin.

## Ölçülemeyenler

Arama hacmi, gerçek sıralama ve rakip anahtar kelime boşlukları ücretli araç ister (AppFigures,
Sensor Tower, AppTweak). Buradaki anahtar kelime önerileri terimlerin kategori içindeki bilinen
kullanımına ve uygulamanın gerçekten yaptığı işe dayanıyor, ölçülmüş hacme değil.
