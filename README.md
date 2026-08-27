# Drone Flight Sandbox

Godot 4 için klavye ve fare ile serbestçe uçurulabilen bir drone kontrol sistemi
ve test dünyası. Drone kinematik bir `CharacterBody3D`'dir: yerçekimi yoktur,
hız sönümlenerek sıfırlanır, bu yüzden tuşu bıraktığınızda drone havada asılı
kalır. İleri uçarken gövde öne yatar, yana kayarken yana yatar.

Godot **4.7.2** ile geliştirildi ve doğrulandı.

## Projeyi açma ve çalıştırma

Godot'u açın → **Import** → bu klasördeki `project.godot` dosyasını seçin →
**Run Project** (F5).

Editör olmadan doğrudan çalıştırmak için:

```bash
bash tools/godot.sh --path .
```

`tools/godot.sh`, Godot'u önce `GODOT_BIN` ortam değişkeninden, sonra Steam
kurulumundan ve `/Applications` altından arar. Farklı bir kurulum kullanmak
için:

```bash
GODOT_BIN=/Applications/Godot.app/Contents/MacOS/Godot bash tools/godot.sh --path .
```

## Kontroller

| Tuş | İşlev |
| --- | --- |
| `W` `A` `S` `D` | Yatay hareket — daima drone'un burnuna göre |
| `Q` / `E` | Yüksel / alçal |
| Fare (yatay) | Drone gövdesini çevirir, hareket yönü de onunla döner |
| Fare (dikey) | Yalnızca kamerayı eğer, uçuşu etkilemez |
| `Shift` | Hız tavanını `boost_multiplier` kadar yükseltir |
| `R` | Drone'u helipad üzerindeki başlangıç noktasına döndürür |
| `Esc` | İmleci serbest bırakır; ekrana tıklayınca tekrar yakalanır |

Tuşlar `project.godot` içinde InputMap eylemi olarak tanımlıdır ve
`physical_keycode` kullanır: W/A/S/D, QWERTY olmayan düzenlerde de aynı fiziksel
konumda kalır. Değiştirmek için Godot'ta **Project → Project Settings → Input Map**.

## Ayarlanabilir parametreler

Hepsi `Drone` düğümündeki `DroneController` üzerinde `@export` olarak
tanımlıdır; Inspector'dan değiştirebilirsiniz. Bu değerlerin kod içinde ikinci
bir kopyası yoktur — sahne, HUD ve testler değeri buradan okur.

Bunun bir yan etkisi var: `camera_distance` ve `camera_height` sahne dosyasında
saklanmadığı için, `drone.tscn`'i editörde açtığınızda kamera kolu Godot'un
varsayılan 1.0 uzunluğunda görünür. Oyun çalıştığı anda export değerleri
uygulanır ve kamera doğru yere geçer.

| Parametre | Varsayılan | Etkisi |
| --- | --- | --- |
| `max_speed` | 18.0 | Boost'suz maksimum yatay hız (m/s) |
| `acceleration` | 45.0 | Hedef hıza ulaşma ivmesi (m/s²) |
| `deceleration` | 30.0 | Tuş bırakılınca hızın sönme oranı (m/s²) |
| `vertical_speed` | 9.0 | `Q`/`E` ile tırmanma ve alçalma hızı (m/s) |
| `boost_multiplier` | 1.8 | `Shift` basılıyken hız tavanı çarpanı |
| `yaw_sensitivity` | 0.12 | Fare pikseli başına gövde dönüşü (derece) |
| `pitch_sensitivity` | 0.12 | Fare pikseli başına kamera eğimi (derece) |
| `min_pitch_degrees` | -70.0 | Kameranın bakabileceği en aşağı açı |
| `max_pitch_degrees` | 35.0 | Kameranın bakabileceği en yukarı açı |
| `max_tilt_degrees` | 18.0 | Tam hızda görsel yatma açısı |
| `tilt_response` | 7.0 | Yatmanın hıza ne kadar çabuk uyduğu |
| `camera_distance` | 6.0 | Takip kamerasının drone'a uzaklığı (m) — sahnede kopyası yoktur, çalışma anında uygulanır |
| `camera_height` | 1.1 | Kamera kolunun drone üzerindeki yüksekliği (m) |
| `propeller_spin_speed` | 28.0 | Pervane dönüş hızı (rad/s) |

### FPV rig (`Drone/VisualPivot/FpvRig`)

| Parametre | Varsayılan | Etkisi |
| --- | --- | --- |
| `fpv_resolution` | 320 × 180 | Feed ve yakalanan PNG çözünürlüğü; her kenar 16–1920 arasına kırpılır |
| `fpv_fov` | 95° | Onboard lensin görüş açısı |
| `fpv_pitch_degrees` | −12° | Lensin aşağı bakış açısı |
| `capture_enabled` | açık | Kapalıyken feed görünür kalır, yalnızca yakalama durur |
| `captures_per_second` | 4.0 | Otomatik yakalama hızı; 2–5 aralığına kırpılır |
| `buffer_frame_count` | 8 | Halkada tutulan kare sayısı; 1–64 arasına kırpılır |

### FPV paneli (`HUD/FpvPanel`)

| Parametre | Varsayılan | Etkisi |
| --- | --- | --- |
| `panel_size` | 320 × 180 | Kenarlık hariç feed alanı |
| `panel_margin` | 20 × 16 | Sağ üst köşeden uzaklık |
| `border_width` | 2.0 | Çerçeve kalınlığı |
| `border_color` | açık gri | Çerçeve rengi |
| `reserved_left_px` | 340 | Solda HUD'a bırakılan alan; sığmazsa panel gizlenir |
| `effect_enabled` | açık | Scanline ve gürültüyü açar/kapatır |
| `scanline_strength` | 0.14 | Çizgilerin koyultma miktarı |
| `scanline_density` | 90 | Panel yüksekliğine düşen çizgi sayısı |
| `noise_strength` | 0.05 | Gürültünün genliği |

## Uçuş modeli

- **Yerçekimi yok.** Dikey hız yalnızca `Q`/`E` ile değişir ve bırakıldığında
  sıfıra iner; drone bulunduğu irtifada kalır.
- **Hız tavanı.** Yatay hız hiçbir karede `max_speed × boost_multiplier`
  değerini aşmaz. `Shift` bırakıldığında hız anında düşmez: tavanın üzerindeki
  momentum, ileri tuşu basılı olsa bile `deceleration` oranıyla erir.
- **Yatma yalnızca görseldir.** Eğilme `VisualPivot` düğümüne uygulanır; hareket
  yönü ve çarpışma şekli gövde ekseninden okunur. Bu yüzden burnu aşağı eğik bir
  drone yine de düz uçar.
- **Çarpışma.** Tüm hareket `move_and_slide()` üzerinden gider; zemin, bloklar,
  ağaçlar ve helipad drone'u durdurur. Hasar modeli yoktur.
- **Kamera.** `SpringArm3D` bir kamera kolu olarak çalışır ve araya bir engel
  girdiğinde kısalır. Kol, drone'un kendi gövdesini hesaba katmaz.

## Test dünyası

Düz zemin, yedi bina bloğu, sekiz ağaç yer işareti ve merkezde kırmızı-beyaz
eş merkezli halkalardan oluşan, ortasında beyaz `H` bulunan bir helipad. Drone, zemin
düzleminden 1.6 m yukarıda — yani helipad yüzeyinin 1.4 m üstünde — başlar ve `R`
ile buraya döner. HUD'daki irtifa da zemin düzlemine göre ölçülür. Helipad'in kendi
çarpışma yüzeyi vardır: üzerine inebilirsiniz.

Helipad işareti tamamen mesh geometrisidir — doku dosyası veya import adımı
yoktur, her kurulumda birebir aynı görünür.

Zemin 4000 × 4000 m çizilir ve çarpışma düzlemi sonsuzdur; sis görüş mesafesi
bunun çok altında kaldığı için pratikte kenara ulaşamazsınız.

## FPV paneli ve kare yakalama

Drone'un burnunda, ana oyun kamerasından bağımsız ikinci bir `Camera3D` var. Bu
kamera kendi `SubViewport`'una çizer; ana dünyayı paylaşır, yani chase kameranın
gördüğü sahneyi görür ama ekrana değil kendi dokusuna render eder. Sağ üstteki
panel bu dokuyu gösterir.

Kamera `VisualPivot`'a bağlıdır: drone öne yattığında görüntü de yatar, yana
kaydığında yan yatar. Gimbal stabilizasyonu yoktur, FPV karakteri kasıtlıdır.

Panelde hafif bir scanline ve gürültü shader'ı çalışır. Kapatmak veya şiddetini
değiştirmek için Inspector'daki `FpvPanel` export'larını kullanın; kapatıldığında
shader bağlı kalır, yalnızca uniform'ları sıfırlanır.

### Kare yakalama

Rig, saniyede 4 kez (2–5 arası ayarlanabilir) mevcut kareyi PNG'ye encode edip
bellekte tutar. Bu fazda hiçbir şey diske yazılmaz ve hiçbir yere gönderilmez;
yalnızca altyapı hazırdır.

| Metot | Ne yapar |
| --- | --- |
| `capture_now() -> PackedByteArray` | Anlık kareyi encode eder, halkaya ekler ve baytları döndürür. Render cihazı yoksa boş dizi döner ve uyarır. |
| `get_latest_frame() -> PackedByteArray` | En son yakalanan kare; hiç yakalanmadıysa boş. |
| `get_buffered_frame(index) -> PackedByteArray` | Halkadaki kare, en eskisi 0. Aralık dışı indeks boş döner. |
| `get_buffered_frame_count() -> int` | Halkadaki kare sayısı. |
| `get_buffered_byte_count() -> int` | Halkanın tuttuğu toplam bayt. |
| `clear_buffer()` | Halkayı boşaltır. |

Halka `buffer_frame_count` kareyi aşmaz; yeni kare geldiğinde **en eski** düşer.
Varsayılan 8 kare × 320×180 PNG ≈ 150–500 KB; en kötü durumda (64 kare, 1920×1080)
onlarca MB olabilir. Getirilen kareler kopyadır: döndürülen diziye yazmak halkayı
bozmaz.
Bir kare gecikmesi yaşanırsa kaçırılan yakalamalar telafi edilmez — sayaç
sıfırlanır, böylece ilan edilen hızın üzerine çıkan bir seri oluşmaz.

Üretilen tampon W3C PNG spesifikasyonuna göre doğrulanır: sekiz baytlık imza,
ilk chunk `IHDR`, son chunk `IEND`, ve geri decode edildiğinde feed
çözünürlüğünde bir görüntü.

### Ölçülen maliyet

Kolay yol burada işe yaramıyor: macOS/Metal'de ana döngü ekran yenileme hızına
sabitleniyor — `VSYNC_DISABLED`, `VSYNC_MAILBOX`, `VSYNC_ADAPTIVE` ve
`Engine.max_fps = 0` hepsi 60.0 FPS veriyor. Bu yüzden "ortalama kare süresi
oranı" iki monitör sayısını böler ve feed ne kadar pahalı olursa olsun ~1.00
okur. Godot'un görünüm başına GPU zamanlayıcısı da bu backend'de 0.0 ms
raporluyor.

Ölçülen ve iddia edilen üç şey şunlar:

| Ölçüt | Hedef | Ölçülen |
| --- | --- | --- |
| Kare hızı | ≥ 55 FPS | 60 FPS (sabitken) / 145 FPS (serbestken) |
| Feed'in eklediği geç kare | ≤ 0.5 /s | **0.00 /s** |
| Feed'in eklediği render süresi | ≤ 1.67 ms (bütçenin %10'u) | **0.32–0.36 ms** |

Eklenen süre `RenderingServer.force_draw` ile ölçülür: bu, kareyi ekrana
sunmadan render ettiği için ekran yenilemesi ölçümü kilitlemez.

Ham render oranı bilgi olarak kaydedilir, iddia edilmez: ikinci bir kamera
dünyayı yeniden çizdiği için render işi yaklaşık ikiye katlanır (0.43 → 0.79 ms),
ancak render karenin küçük bir parçası olduğundan kare bütçesi bunu soğurur.

Bu, otomatik yakalamanın PNG encode'unu bir worker thread'e taşıdıktan sonraki
sonuç. Encode ana iş parçacığındayken ölçüm **saniyede 3.75 geç kare** ve 28 ms
en kötü kare gösteriyordu; teslim edilen sürüm bunu sıfıra indiriyor.

`capture_now()` bilinçli olarak senkron kalır: çağıran anında bayt istediği için
geri okuma ve encode onun iş parçacığında yapılır. Ayrıca, halkanın yakalama
sırasında kalması için o sırada worker'da encode edilen kare varsa **onu da
bekler**. Maliyet çözünürlükle hızla büyür:

| `fpv_resolution` | `capture_now()` ortalama | en kötü |
| --- | --- | --- |
| 320 × 180 (varsayılan) | ~10 ms | ~15 ms |
| 1920 × 1080 | ~99 ms | ~126 ms |

Yani her karede çağırmayın; yüksek çözünürlükte tek bir çağrı birkaç kareyi
bloklar. Otomatik kadans bu yolu kullanmaz — o encode'u worker'a verir.

## Helipad tespiti (Godot → Python köprüsü)

Rig'in yakaladığı kareler artık bir yere gidiyor: `HUD/HelipadDetectionClient`
düğümü, rig'in en son karesini bir `Timer` ile düzenli aralıklarla alır ve
gerçek bir `HTTPRequest` üzerinden yerel Python servisine (bkz. aşağıdaki
"İlgili servisler") `multipart/form-data` olarak gönderir. `HUD/HelipadDetectionOverlay`
düğümü dönen sonucu FPV panelinin üzerine çizer; servisin kendisi bu Godot
projesinden bağımsız kalır, hiçbir dosyası değiştirilmez.

| Parametre (`HelipadDetectionClient`) | Varsayılan | Etkisi |
| --- | --- | --- |
| `service_base_url` | `http://127.0.0.1:8000` | Tespit servisinin adresi |
| `poll_interval_seconds` | 0.3 | İki istek arası süre |
| `request_timeout_seconds` | 1.5 | Bir isteğin zaman aşımına düşmeden önceki üst sınırı |
| `polling_enabled` | açık | Kapalıyken Timer tamamen durur |
| `visibility_source_path` | `HUD/FpvPanel` | Bu düğüm görünmezken polling de duraklar (dar pencerede panel kendini gizlediğinde gereksiz istek atılmaz) |

| Parametre (`HelipadDetectionOverlay`) | Varsayılan | Etkisi |
| --- | --- | --- |
| `fpv_panel_path` | `HUD/FpvPanel` | Kutunun konumlandığı panel |
| `detection_client_path` | `HUD/HelipadDetectionClient` | Sonuçların dinlendiği düğüm |
| `box_color` / `box_line_width` | kırmızımsı, 2.0 | Çizilen kutunun rengi ve kalınlığı |

HUD'da görülebilecek üç durum:

- **Tespit yok** — servis normal yanıt veriyor ama karede işaret yok: panel
  bugünkünden farksız, hiçbir kutu veya etiket eklenmez.
- **Tespit var** — servis `found: true` döndürdüğünde, işaretin gerçek
  konumuna karşılık gelen bir kutu ve yanında `PİST TESPİT EDİLDİ %XX` yazan
  bir etiket belirir (XX, servisin döndürdüğü güvenin yüzdesi).
- **Sinyal yok** — servise bağlanılamadığında (kapalı, zaman aşımı, DNS/bağlantı
  hatası) oyun çökmez; panelde `Sinyal yok` yazan bir durum etiketi belirir ve
  servis tekrar erişilebilir olduğunda otomatik olarak kaybolur.

Kutunun ekrandaki konumu, servisin döndürdüğü kutuyu `fpv_resolution` piksel
uzayından panelin gerçekte gösterdiği alana ölçekler; `FpvPanel.panel_size` ile
`FpvCameraRig.fpv_resolution` farklı en-boy oranındaysa (`Feed`'in
`STRETCH_KEEP_ASPECT_CENTERED` modu nedeniyle oluşan) siyah kenarlıklar da hesaba
katılır.

## Doğrulama

Yedisi de gerçek Godot motorunu çalıştırır; beşi headless, ikisi gerçek bir
pencerede render alır. Kanıt dosyaları `test-output/` altına yazılır.

Her script ve sahne yükleniyor mu, ana sahne var ve açılıyor mu, dokuz eylemin
her biri beklenen fiziksel tuşa bağlı mı (ek tuş eklemek serbesttir, tabloda
yazan tuşun bağlı kalması yeterlidir):

```bash
bash tools/godot.sh --headless --path . --script res://tests/static_check.gd
```

Uçuş matematiği: hız tavanı, sıfıra sönüm, pitch sınırı, yatma işareti ve sınırı,
gövdenin dik kalması, dışarıdan enjekte edilen aşırı hızın kırpılması:

```bash
bash tools/godot.sh --headless --path . --script res://tests/flight_unit_test.gd
```

Kurulu dünyada entegre uçuş: altı yön, boost, HUD tutarlılığı, helipad ve zemine
iniş, bloğa çarpma, fareyle dönüş sonrası burun yönünde uçuş, `R` ile sıfırlama:

```bash
bash tools/godot.sh --headless --path . --script res://tests/flight_scenario.gd
```

Gerçek render: takip karesi ve tepeden helipad karesi kaydedilir, halkaların ve
`H` işaretinin renkleri piksel örneklemesiyle doğrulanır:

```bash
bash tools/godot.sh --path . --script res://tests/render_probe.gd
```

FPV rig'in sınırları: montaj noktası, feed'in canlı ve paylaşılan olması, hız
kırpması, halka tabanı, cihazsız ortamda boş tampon ve kadans kapısı:

```bash
bash tools/godot.sh --headless --path . --script res://tests/fpv_unit_test.gd
```

Kurulu sahnede FPV bağlantısı: rig'in pivota bağlı olması, panelin HUD'da ve
mevcut göstergelerin dışında durması, chase kameranın ekranın sahibi kalması,
shader'ın gerçekten derlenmesi ve cihazsız ortamda yakalamanın kapanması:

```bash
bash tools/godot.sh --headless --path . --script res://tests/fpv_scenario.gd
```

Gerçek pencerede FPV: panelin ana görüntüyü değil onboard lensi gösterdiği,
feed'in drone'u takip ettiği, tamponun spec'e uygun PNG olduğu, halkanın en
eskiyi düşürdüğü ve kare süresi bütçesinin tutturulduğu ölçülür:

```bash
bash tools/godot.sh --path . --script res://tests/fpv_render_probe.gd
```

Tespit köprüsünün saf mantığı: multipart gövde inşası, HTTPRequest hata
kodlarının eşlenmesi, letterbox'a duyarlı koordinat dönüşümü, yüzde biçimi,
tek-uçuşta-istek koruması ve görünürlüğe bağlı duraklama:

```bash
bash tools/godot.sh --headless --path . --script res://tests/helipad_detection_unit_test.gd
```

Tespit köprüsü, gerçek çalışan Python servisine karşı: servis alt süreç olarak
başlatılır, drone gerçek bir isabet üretecek konuma uçurulur, kutunun gerçek
pad konumuna yakın çizildiği doğrulanır, servis çalışırken öldürülür ve
"Sinyal yok" ile çökmeden devam ettiği, sonra servis yeniden başlatılınca
tespitin kendiliğinden döndüğü kanıtlanır:

```bash
bash tools/godot.sh --path . --script res://tests/helipad_detection_scenario.gd
```

## Proje yapısı

```
project.godot              proje ayarları ve InputMap eylemleri
scenes/main.tscn           test dünyası, drone örneği ve HUD
scenes/drone.tscn          gövde, kollar, pervaneler, çarpışma, kamera kolu
scenes/helipad.tscn        kırmızı-beyaz halkalar ve H işareti
scenes/fpv_panel.tscn      ekrandaki FPV yayın paneli
scripts/drone_controller.gd  uçuş, bakış ve yatma otoritesi
scripts/drone_hud.gd       hız ve irtifa göstergesi
scripts/session_controller.gd  yalnızca imleç politikası
scripts/fpv_camera_rig.gd  onboard kamera, feed ve PNG yakalama tamponu
scripts/fpv_panel.gd       panelin yerleşimi ve shader ayarları
scripts/helipad_detection_client.gd   servise polling ve HTTP istemcisi
scripts/helipad_detection_overlay.gd  kutu/etiket/"Sinyal yok" çizimi
shaders/fpv_scanline.gdshader  scanline ve gürültü efekti
tests/                     doğrulama scriptleri
tools/godot.sh             Godot ikilisini bulur ve çalıştırır
services/helipad-detector  helipad tespit servisi (bkz. aşağı)
```

## İlgili servisler

**Helipad tespit servisi** (`services/helipad-detector/`) — kırmızı-beyaz
dairesel helipad işaretini klasik görüntü işleme ile tespit eden, bu Godot
projesinden bağımsız bir Python/FastAPI servisi. Kurulum, çalıştırma ve
`/detect` uç noktasının sözleşmesi için bkz.
[`services/helipad-detector/README.md`](services/helipad-detector/README.md).

## Bilinen sınırlar

- İrtifa göstergesi `y = 0` zemin düzlemine göredir; bir binanın üzerindeyken
  binanın çatısına olan yüksekliği değil, zemine olan yüksekliği gösterir.
- Ses, hasar modeli ve menü yoktur; kapsam dışı bırakılmıştır.
- Yakalanan kareler diske hiç yazılmaz; yalnızca bellekte tutulur ve tespit
  servisine gönderilirken doğrudan istek gövdesine kopyalanır. Servisin adresi
  çalışma zamanında değiştirilemez (yalnızca `@export` varsayılanı), ve
  geçmiş tespitler hiçbir yerde loglanmaz veya saklanmaz — yalnızca en son
  sonuç gösterilir.
- Yakalama, motorun görüntüyü geri okuyabilmesini gerektirir. Headless
  çalıştırmada `capture_now()` boş tampon döndürüp bir kez uyarır ve otomatik
  kadans durur; bu bir hata değil, kasıtlı davranıştır. Yetenek varsayımla değil,
  deneyerek belirlenir — bazı backend'lerde render cihazı `null` görünse de geri
  okuma çalışır.
- Panel, `reserved_left_px + panel_margin.x + panel_size.x + 2 × border_width`
  genişliğine sığmadığında kendini gizler. Varsayılanlarda bu eşik **684 piksel**:
  683 ve altında panel görünmez, 684 ve üstünde görünür. Amaç hız göstergesinin
  üzerine binmemesi; `reserved_left_px` ile ayarlanabilir.
- `FpvPanel.panel_size` ile `FpvCameraRig.fpv_resolution` farklıysa görüntü
  ölçeklenir ve bir kez uyarı verilir; aynı tutmanız önerilir.
