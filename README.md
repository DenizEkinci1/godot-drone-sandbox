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
| `fpv_resolution` | 320 × 180 | Feed ve yakalanan PNG çözünürlüğü |
| `fpv_fov` | 95° | Onboard lensin görüş açısı |
| `fpv_pitch_degrees` | −12° | Lensin aşağı bakış açısı |
| `capture_enabled` | açık | Kapalıyken feed görünür kalır, yalnızca yakalama durur |
| `captures_per_second` | 4.0 | Otomatik yakalama hızı; 2–5 aralığına kırpılır |
| `buffer_frame_count` | 8 | Halkada tutulan kare sayısı; en az 1 |

### FPV paneli (`HUD/FpvPanel`)

| Parametre | Varsayılan | Etkisi |
| --- | --- | --- |
| `panel_size` | 320 × 180 | Kenarlık hariç feed alanı |
| `panel_margin` | 20 × 16 | Sağ üst köşeden uzaklık |
| `border_width` | 2.0 | Çerçeve kalınlığı |
| `border_color` | açık gri | Çerçeve rengi |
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
Bir kare gecikmesi yaşanırsa kaçırılan yakalamalar telafi edilmez — sayaç
sıfırlanır, böylece ilan edilen hızın üzerine çıkan bir seri oluşmaz.

Üretilen tampon W3C PNG spesifikasyonuna göre doğrulanır: sekiz baytlık imza,
ilk chunk `IHDR`, son chunk `IEND`, ve geri decode edildiğinde feed
çözünürlüğünde bir görüntü.

**Ölçülen maliyet:** vsync kapalıyken, 1280×720 pencerede, feed kapalı 8.34 ms /
açık 8.69 ms — **oran 1.042**, yani %4.2 artış (bütçe %10) ve 115 FPS.

## Doğrulama

Dördü de gerçek Godot motorunu çalıştırır; ilk üçü headless, sonuncusu gerçek
bir pencerede render alır. Kanıt dosyaları `test-output/` altına yazılır.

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
shaders/fpv_scanline.gdshader  scanline ve gürültü efekti
tests/                     doğrulama scriptleri
tools/godot.sh             Godot ikilisini bulur ve çalıştırır
```

## Bilinen sınırlar

- İrtifa göstergesi `y = 0` zemin düzlemine göredir; bir binanın üzerindeyken
  binanın çatısına olan yüksekliği değil, zemine olan yüksekliği gösterir.
- Ses, hasar modeli ve menü yoktur; kapsam dışı bırakılmıştır.
- Yakalanan kareler yalnızca bellekte durur. Diske yazma ve dışarı gönderme bu
  fazın kapsamı dışındadır; altyapı hazır, taşıma katmanı yoktur.
- Yakalama bir render cihazı gerektirir. Headless çalıştırmada `capture_now()`
  boş tampon döndürüp uyarır; bu bir hata değil, kasıtlı davranıştır.
