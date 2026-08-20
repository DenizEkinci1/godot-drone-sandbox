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

## Proje yapısı

```
project.godot              proje ayarları ve InputMap eylemleri
scenes/main.tscn           test dünyası, drone örneği ve HUD
scenes/drone.tscn          gövde, kollar, pervaneler, çarpışma, kamera kolu
scenes/helipad.tscn        kırmızı-beyaz halkalar ve H işareti
scripts/drone_controller.gd  uçuş, bakış ve yatma otoritesi
scripts/drone_hud.gd       hız ve irtifa göstergesi
scripts/session_controller.gd  yalnızca imleç politikası
tests/                     doğrulama scriptleri
tools/godot.sh             Godot ikilisini bulur ve çalıştırır
```

## Bilinen sınırlar

- İrtifa göstergesi `y = 0` zemin düzlemine göredir; bir binanın üzerindeyken
  binanın çatısına olan yüksekliği değil, zemine olan yüksekliği gösterir.
- Ses, hasar modeli, FPV kamera ve menü yoktur; kapsam dışı bırakılmıştır.
