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
| `Tab` | Ayarlar menüsünü açar/kapatır; oyun durmaz |
| `↑` / `↓` | Onboard (FPV) kamerayı yukarı/aşağı eğer; basılı tutunca sürer |
| `1` … `9` | Ekranda o numarayla işaretlenmiş piste otomatik inişi başlatır |
| `X` | Süren otomatik inişi iptal eder, kontrolü geri alır |
| `L` | LiDAR: kısa bas = kameranın gördüğü yeri bir kez tara, basılı tut = sürekli tara |
| `O` | Deneme engeli: ana helipad'e araba boyunda bir engel koyar, tekrar basınca kaldırır |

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
| `fpv_pitch_degrees` | −12° | Lensin aşağı bakış açısı; `↑`/`↓` ile uçuşta değiştirilebilir, −89°…30° arasına kırpılır |
| `pitch_adjust_speed_degrees` | 40°/s | `↑`/`↓` basılı tutulduğunda açının değişim hızı |
| `capture_enabled` | açık | Kapalıyken feed görünür kalır, yalnızca yakalama durur |
| `captures_per_second` | 4.0 | Otomatik yakalama hızı; 2–5 aralığına kırpılır |
| `buffer_frame_count` | 8 | Halkada tutulan kare sayısı; 1–64 arasına kırpılır |

### FPV paneli (`HUD/FpvPanel`)

| Parametre | Varsayılan | Etkisi |
| --- | --- | --- |
| `panel_size` | 480 × 270 | Kenarlık hariç feed alanı (kenarlıkla 484 × 274) |
| `panel_margin` | 20 × 16 | Sağ üst köşeden uzaklık |
| `border_width` | 2.0 | Çerçeve kalınlığı |
| `border_color` | açık gri | Çerçeve rengi |
| `reserved_left_px` | 340 | Solda HUD'a bırakılan alan; sığmazsa panel gizlenir |
| `effect_enabled` | açık | Scanline ve gürültüyü açar/kapatır |
| `scanline_strength` | 0.14 | Çizgilerin koyultma miktarı |
| `scanline_density` | 90 | Panel yüksekliğine düşen çizgi sayısı |
| `noise_strength` | 0.05 | Gürültünün genliği |
| `signal_link_path` | — | Bozulmayı süren `FpvSignalLink`; boşsa feed hep temiz |
| `loss_noise_strength` | 0.55 | Sinyal sıfırken eklenen gren |
| `loss_tear_strength` | 0.06 | Yırtılan bandın yanal kayması (UV birimi) |
| `loss_tear_speed` | 1.7 | Bandın aşağı kayma hızı (ekran/saniye) |
| `loss_tear_width` | 0.09 | Bandın yüksekliği (görüntünün oranı) |
| `loss_desaturation` | 0.8 | Sinyal sıfırken renkten arınma |
| `loss_dim` | 0.25 | Sinyal sıfırken kalan parlaklık |

`loss_*` değerlerinin tamamı shader içinde `(1 - signal_quality)` ile çarpılır,
yani sinyal tamken hepsi tam olarak devre dışıdır: bu durumda shader, bu görev
öncesindeki hâliyle **piksel piksel aynı** görüntüyü üretir. Bu garanti
`tests/final_polish_scenario.gd` tarafından, iki shader aynı karede yan yana
render edilerek doğrulanır (57600 pikselin 0'ı farklı).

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

Düz zemin, on beş bina bloğu, on altı ağaç yer işareti, binaları birbirine
bağlayan basit bir yol ağı ve yol kenarına park etmiş altı araç. Merkezde
kırmızı-beyaz eş merkezli halkalardan oluşan, ortasında beyaz `H` bulunan bir
helipad; ayrıca üç bina çatısında **12 m**, **20 m** ve **34 m** yükseklikte
birer helipad daha. Çatı pistleri yerdekiyle aynı sahnedir, ölçüsü
değiştirilmemiştir — yalnızca onları taşıyacak kadar geniş çatılar eklenmiştir.

Yollar bilerek yalnızca meshtir, çarpışma gövdesi yoktur: zemine 2 cm yükseklikte
uzanırlar ve bir collider oraya konsaydı iniş tahmincisinin ve yer sondasının
aşağı doğru attığı her ışının önüne bir yüzey koyardı. Araçların hiçbiri kırmızı
değildir; tespit kırmızı-beyaz bir işaret arar ve beyaz bir şeridin yanına
park etmiş kırmızı bir araç, hiç tartışmak zorunda kalmaması gereken bir yanlış
pozitiftir.

Drone, zemin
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

Panelde iki katman çalışır: hafif bir scanline/gürültü shader'ı (kozmetik) ve
onun üzerine binen sinyal bozulması (oynanış durumu). Kozmetik katmanı
`effect_enabled` ile kapatabilirsiniz; kapatıldığında shader bağlı kalır,
yalnızca uniform'ları sıfırlanır. Sinyal bozulmasının ayrı bir açma/kapama
anahtarı **yoktur** — kasıtlı olarak, çünkü aynı durumu tespit kapısı da
okuyor: panele özel bir geçersiz kılma, görüntünün temiz görünüp tespitin ölü
olduğu bir çelişki üretirdi.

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
- **Tespit var** — servis kaç işaret bulduysa her biri için bir kutu ve yanında
  `N · %XX` yazan bir etiket belirir: `N`, o piste basılacak tuş; `XX`, servisin
  döndürdüğü güvenin yüzdesi. Aynı anda en fazla dokuz pist numaralanır, çünkü
  dokuz tuş vardır; onuncusu yine çizilir ve yalnızca güvenini gösterir —
  seçilemez olduğunu saklamak yerine dürüstçe söyler.
- **Sinyal yok** — servise bağlanılamadığında (kapalı, zaman aşımı, DNS/bağlantı
  hatası) oyun çökmez; panelde `Sinyal yok` yazan bir durum etiketi belirir ve
  servis tekrar erişilebilir olduğunda otomatik olarak kaybolur.

Hangi sınıfın iniş hedefi olduğuna **servis** karar verir: yanıttaki
`target_class_name` alanı klasik backend'de `helipad`, YOLO backend'de
`YOLO_TARGET_CLASS_NAME` ile ayarlanan değerdir. İstemci kendi sabitini değil
bu alanı süzgeç olarak kullanır — çünkü değer serviste yapılandırılabilir ve
tahmin eden bir istemci iki yönde de yanılıyordu: servis başka bir sınıfa
nişanlıyken otobüsü iniş pisti diye sunuyor, o filtrelendikten sonra ise
servis doğru şekilde bir bulgu bildirirken hiçbir şey göstermiyordu. Alan
eksik veya boş gelirse yanıt bozuk sayılır; istemci tahmine geri dönmez.

Numaralar `HelipadDetectionClient` içinde atanır ve bir piste yapışır: her
ankette kutular bir önceki ankettekilere en yakın eşleşmeye göre eşlenir,
eşleştirme çiftleri mesafeye göre sıralanıp en yakından başlanarak tüketilir
(ilk gelene vermek, yan yana geçen iki pistin numaralarını takas etmesinin tam
yoludur), ve bir numara ancak `get_number_grace_seconds()` boyunca hiç
bildirilmediğinde serbest kalır. Bu süre `max(number_grace_seconds, yoklama
aralığı + istek zaman aşımı)`'dır: alt sınır canlı değerlerden gelir, çünkü
ayarlar menüsü tespit aralığını çalışırken saniyelere çıkarabilir ve yalnızca
sabit bir süre olsaydı her sağlıklı yanıt çifti arasında her numara düşerdi.
Varsayılanlarda 3.5 saniyelik taban baskındır (yoklama + zaman aşımı = 1.8 s) ve
bu kasıtlıdır: bir numara aynı zamanda pistin **kimliğidir**, ve kimliğin,
ona bağlı inişten uzun yaşaması gerekir. `AutoLandingController` bir inişi
bırakmadan önce `detection_timeout_seconds` (3.0 s) bekler; kimlik önce
düşerse, bir an gözden kaybolup dönen pist yabancı olarak geri gelir ve iniş,
pist apaçık ortadayken iptal olur. Bu ilişki yoruma bırakılmamıştır:
`tests/static_check.gd` sevk edilen sahnede `get_number_grace_seconds() >
detection_timeout_seconds` olduğunu doğrular.

Numara ile kimlik ayrı şeylerdir. Numara oyuncunun bastığı **tuştur**, küçük
olmak zorundadır ve bu yüzden geri dönüştürülür; `track_id` ise monotondur ve
asla yeniden kullanılmaz. Otomatik iniş seçimden sonra numaraya değil kimliğe
kilitlenir — aksi hâlde serbest kalan bir numarayı devralan başka bir pist,
seçilen pist sanılabilirdi.

Kutunun ekrandaki konumu, servisin döndürdüğü kutuyu `fpv_resolution` piksel
uzayından panelin gerçekte gösterdiği alana ölçekler; `FpvPanel.panel_size` ile
`FpvCameraRig.fpv_resolution` farklı en-boy oranındaysa (`Feed`'in
`STRETCH_KEEP_ASPECT_CENTERED` modu nedeniyle oluşan) siyah kenarlıklar da hesaba
katılır.

## Sinyal kaybı, ayarlar ve tespit geçmişi

Bu üç özellik birlikte tek bir hikâye anlatır: downlink'in durumu hem görüntüyü
hem tespiti aynı anda yönetir.

### Sinyal kalitesi (`FpvSignalLink`)

Bağlantı kalitesini hesaplayan **tek** yer burasıdır; hem panelin shader'ı hem
tespit istemcisinin yoklama kapısı bu değeri okur, dolayısıyla ekrandaki
görüntüyle HUD'un söylediği şey birbiriyle çelişemez.

Kalite iki bağımsız nedenden gelir ve kötü olan kazanır:

- **Mesafe.** Helipad'e `clean_distance` kadar uzağa dek kusursuz, oradan
  `lost_distance`'a kadar doğrusal olarak sıfıra iner. Rampa monotondur:
  uzaklaşmak görüntüyü asla temizlemez.
- **Rastgele kesintiler.** Mesafeden bağımsız, kısa süreli tam kayıplar.

| Parametre | Varsayılan | Etkisi |
| --- | --- | --- |
| `station_path` | `../Helipad` | Mesafenin ölçüldüğü yer istasyonu |
| `clean_distance` | 100 m | Bu mesafeye kadar bağlantı kusursuz |
| `lost_distance` | 180 m | Bu mesafede bağlantı tamamen kopar |
| `blackout_quality_threshold` | 0.05 | Bu kalitenin altı "bağlantı yok" sayılır |
| `blackout_recovery_margin` | 0.05 | Geri dönüş için gereken ek kalite (histerezis) |
| `dropouts_enabled` | açık | Rastgele kesintileri açar/kapatır |
| `dropout_min_gap_seconds` | 8 | İki kesinti arasındaki en kısa süre |
| `dropout_max_gap_seconds` | 20 | En uzun süre |
| `dropout_min_seconds` | 0.25 | Bir kesintinin en kısa süresi |
| `dropout_max_seconds` | 0.7 | En uzun süresi |
| `dropout_seed` | 0 | 0 rastgeleler; başka bir değer tekrarlanabilir kılar |

Histerezis yalnızca **mesafeye** uygulanır. Mesafe sürekli bir büyüklüktür ve
üzerinde asılı kalınabilir, bu yüzden bir bant gerekir; kesinti ise başlayıp
biten kesikli bir olaydır, ve bitişini de marja tabi tutmak yarım saniyelik bir
parazitin bağlantıyı kalıcı olarak koparmasına yol açardı.

Bağlantı koptuğunda tespit yoklaması durur, uçuştaki istek iptal edilir ve
HUD'da mevcut **"Sinyal yok"** durumu görünür — yani ölü bir görüntünün üzerinde
eski bir tespit kutusu asılı kalmaz.

### Ayarlar menüsü (`Tab`)

`Tab` menüyü açar, oyun **durmaz** — değişikliğin etkisini canlı görebilmeniz
için. İmleç açılışta serbest bırakılır, kapanışta yeniden yakalanır.

| Ayar | Aralık | Uygulanır |
| --- | --- | --- |
| Tespit aralığı | 50 ms – 1 s | `HelipadDetectionClient.poll_interval_seconds` ve çalışan Timer'a |
| FPV çözünürlüğü | 160×90, 320×180, 640×360 | `FpvCameraRig.fpv_resolution`'a |

Değişiklikler **anında** uygulanır ve aynı anda kaydedilir; uygulamak ile
kaydetmek tek bir çağrıdır, böylece ikisi birbirinden ayrı düşemez. Dosya
`user://settings.cfg` altındadır (macOS'ta
`~/Library/Application Support/Godot/app_userdata/Drone Flight Sandbox/`).
Dosya yoksa varsayılanlar kullanılır; bozuk, okunamaz veya hasmane bir dosyada
her değer aralığına kırpılır, kırpılamayan varsayılana döner ve oyun çökmez.

Çözünürlük değişince panelin **ekrandaki boyutu sabit kalır**; değişen yalnızca
feed'in netliği ve maliyetidir. Panel farkı `STRETCH_KEEP_ASPECT_CENTERED` ile
ölçekler.

### Tespit geçmişi paneli

Sağ üstte, FPV panelinin altında. Kayıt birimi **epizottur**, yoklama değil:
kesintisiz bir tespit tek bir satırdır, hedef kaybolup yeniden bulununca yeni
satır açılır. Saniyede üç yoklamayla her sonucu ayrı kaydetmek listeyi tek bir
helipad'in kopyalarıyla doldurur ve sınırsız büyürdü — ki bu da dördüncü
gerekliliğin yasakladığı bellek sızıntısının ta kendisi olurdu.

Her satır görev-başlangıcına göre zaman damgası, hedef adı ve epizot boyunca
görülen **en yüksek** güveni taşır. Bağlantı kopması da bir epizodu kapatır.
Liste `capacity` (varsayılan 50) kaydında sabitlenir; dolduğunda en eski düşer.

## Otomatik iniş modu

Tespit sistemi pist bulduğunda HUD'un altında bir teklif belirir:
`Helipad tespit edildi — inecek pisti seçin:    [1] [2]` — parantez içindekiler
o an kadrajda olan pistlerin numaralarıdır ve kutularının yanındaki numaralarla
birebir aynıdır. Onay verilene kadar hiçbir otomatik hareket başlamaz; teklif
ile eylem aynı `get_selectable_numbers()` çağrısından kurulur, dolayısıyla
teklifin sunmadığı bir tuş hiçbir şey yapmaz.

Tek onay yolu vardır: **pistin yanındaki numaraya basmak** — kadrajda tek pist
varken bile. `Enter` ile ayrı bir kısayol yoktur ve bilerek kaldırılmıştır:
hangi piste inileceği söylenmeden iniş başlatmanın bir yolu olurdu, ki seçimin
var olma sebebi tam olarak budur.

Numaraya basıldığında sırayla: **Yaklaşılıyor** (hedefin üzerine yatay
yaklaşma, burun hedefe döner), **İniş yapılıyor** (hedef kilitlenir, alçalma
hızı yere yaklaştıkça düşer), **İniş tamamlandı**. Her durum HUD'da yazar.
İniş boyunca manuel kontroller devre dışıdır: uçuş tuşları okunmaz, fare
gövdeyi çevirmez ve `↑`/`↓` ile FPV kamerası da eğilemez. Kamera kilidi
bilerek konuldu — hedef tahmini tam da o kameradan ölçülür, dolayısıyla iniş
sırasında kamerayı süpürmek hedefi zeminde kaydırır ya da pisti kadrajdan
çıkarıp tespit kaybı iptaline yol açar. `X` her an inişi iptal edip kontrolü
geri verir; iptal, iniş ve durdurma hallerinde kamera kilidi de kalkar.

Seçilen pistten sonrası, tek hedefli sürümün birebir aynı kodudur: hedef seçim
anında sabitlenir ve yaklaşma, alçalma, watchdog'lar, iptaller ve dokunuş
mantığının hiçbiri ikinci bir pistin var olduğunu öğrenmez. Diğer pistler
boyunca izlenmeye devam eder — numaraları ve kutuları ekranda canlı kalır — ama
iki kural onları süren inişin dışında tutar: yalnızca seçilen pist hedefi
düzeltir ve **yalnızca seçilen pist tespit watchdog'unu sıfırlar**. İkincisi
olmasa, kadrajdan geçen başka bir pist, kendi hedefi çoktan kaybolmuş bir inişi
açık tutardı — drone, görüş alanında başka bir şey durduğu sürece bayat bir
konuma körlemesine uçardı.

### Hedefin nasıl bulunduğu

Tespit kutusunun merkezinden FPV kamerasının kendi ışını fırlatılır ve fizik
dünyasıyla kesiştiği nokta hedef olarak alınır (`LandingTargetEstimator`).
Bu yöntem, kutu boyutundan mesafe tahminine ölçümle tercih edildi: 12–45 m
irtifa ve −25°…−70° kamera açısı arasındaki beş pozdan hedef, 7 m yarıçaplı
pistin merkezine 0.22–1.66 m uzaklıkta bulundu.

Kutu boyutundan mesafe tahmininin bu projede sabit bir referansı yok: detektörün
kutusu `ring_search_multiple` ile sınırlı bir renk-bölgesi algoritmasından gelir
ve çevredeki bölge fazla büyüyünce kırmızı çekirdeğe geri düşer, ayrıca detektör
60°'ye kadar açıdan çalıştığı için kutu genelde eğik bir elipsin sınırlayıcı
dikdörtgenidir — genişlik ile yükseklik aynı şeyi ifade etmez.

Tahmin edilemeyen her girdi reddedilir: kamera yok, kutu merkezi kadrajın
dışında, ışın hiçbir şeye çarpmadı, ya da çarpılan yüzey iniş için fazla eğik
(duvar). Reddedilen bir tespit hedefi güncellemez.

### İptal ve güvenli durdurma

| Durum | Ne olur |
| --- | --- |
| Oyuncu `X`'e bastı | `İniş iptal edildi`, kontrol hemen geri verilir |
| Yaklaşma sırasında tespit 3 sn gelmedi | `Hedef görüntüden kayboldu` |
| Hedef bir anda 12 m'den fazla kaydı | `Hedef konumu aniden değişti` |
| Hedef, onaylanan noktadan toplam 15 m'den fazla uzaklaştı | `Hedef konumu aniden değişti` |
| 6 sn boyunca hedefe 1 m yaklaşılamadı | `Hedefe yaklaşılamıyor` |
| 6 sn boyunca 1 m alçalınamadı | `Hedefe yaklaşılamıyor` |
| LiDAR pist alanında engel gördü | `Pistte engel var` (bkz. [İniş bölgesi güvenliği](#iniş-bölgesi-güvenliği)) |

Her durumda drone durur ve kontrol oyuncuya döner.

**Yaklaşma düz bir çizgidir ve engelden kaçınma yoktur.** Otopilot yalnızca
hedefin yatay yönüne sürer ve yaklaşma boyunca irtifayı korur; yol planlaması
yapmaz.

Yine de bu sahnede engel yüzünden `Hedefe yaklaşılamıyor` almak ölçülemedi.
3200 poz tarandı; 524'ü teklif verilebilir durumdaydı, bunların 20'sinde
0.85 m gövde için koridor kapalıydı (8'i bina, 12'si ağaç tepesi) ve
**20'sinin 20'si de inişi tamamladı** — drone engele dayanıp kaysa bile
yaklaşmayı sürdürebiliyor. Yani bu mesajın sebebi pratikte geometri değil,
drone'un tutulması ya da hedefin ulaşılamaz olmasıdır.

Buna karşılık dokunuş artık yalnızca hedefe olan mesafeye bakmaz: drone'un
altında gerçekten bir yüzey bulunması da gerekir (`ground_probe_distance`).
Hedef bir noktadır ve yüksek bir yüzeyin kenarına yakın bir noktanın hemen
yanında boşluk vardır; yalnızca mesafeye bakmak bu pencereyi daraltır ama
kapatmaz. Ölçüldü: mesafe sınırı konduktan sonra bile Building7'nin çatı
kenarındaki bir hedef onaylanıp "iniş tamamlandı" veriyordu — altında
30.44 m boşlukla.

Bu otopilot yalnızca alçalabilir: yaklaşma irtifayı korur, hiçbir aşama
tırmanmaz. Bu yüzden drone'un altında (dokunuş eşiğinden daha aşağıda)
olmayan bir hedef inilebilir değildir ve **teklif hiç görünmez** — pistin
üzerinde zaten durmakta olan bir drone için de böyledir. Bu, tuşa basıldıktan
sonra reddetmeye yeğlendi: aksi halde ya hiçbir şey olmazdı, ya da gayet
sağlam bir pist hakkında hata mesajı gösterilirdi.

Dokunuş tespiti üç koşulun birlikte sağlanmasıdır: kilitlenmiş hedefe olan
yüksekliğin `touchdown_height` altına inmesi, yatayda ona `touchdown_radius`
kadar yaklaşılmış olması **ve** drone'un altında `ground_probe_distance`
mesafesinde gerçekten bir yüzey bulunması. Yalnızca yükseklik yetmez —
alçalma hedeften `descent_start_radius` kadar uzakta başlayabildiği için,
yüksekteki bir yüzeyin (çatı, çıkıntı) kenarının dışında, boşlukta asılıyken
de yükseklik koşulu sağlanabilirdi. Yükseklik sağlanıp diğer iki koşuldan biri
sağlanmadıysa drone alçalmayı durdurup yatayda yaklaşmayı sürdürür;
başaramazsa alçalma ilerlemesi durduğu için `Hedefe yaklaşılamıyor` ile
güvenli biçimde durdurulur.

`is_on_floor()` kullanılmaz. Drone `MOTION_MODE_FLOATING`
ile uçar ve bu modda Godot her teması duvar sayar, dolayısıyla zeminde
dururken bile `is_on_floor()` false kalır. Bu varsayım testte sabitlenmiştir:
motion mode değişirse test düşer. Alçalma başladıktan sonra
tespit kaybı inişi durdurmaz: hedef kilitlenmiştir ve drone pistin üzerine
indikçe pistin kadrajdan çıkması beklenen bir durumdur.

Kadrajın kestiği (kenara dayanan) bir tespit kutusu hedefi güncellemez. Böyle
bir kutunun merkezi pistin değil, görünen parçanın merkezidir; yaklaşmanın
sonunda — pist tam da kadraja sığmaz hale geldiğinde — bu kutulardan hedef
güncellemek inişi pistin kenarına kaydırır.

### İniş bölgesi güvenliği

Otomatik iniş boyunca LiDAR kendiliğinden tarar ve her taramada pist alanına
bakar (`LandingZoneMonitor`). Alanda bir şey durursa iniş
**İniş durduruldu — Pistte engel var** yazısıyla durur, drone yerinde kalır ve
kontrol oyuncuya döner. Denetim yaklaşmada da alçalmada da sürer: alçalma
başladıktan sonra alana giren bir araba da, drone güvertenin 2 m üstüne
inene kadar, inişi dokunuştan önce durdurur — dört pistte de ölçüldü. Son
metredeki sınır için bkz. [Bilinen sınırlar](#bilinen-sınırlar).

Engel kuralı: hedefin 8 m yatay çevresinde, pist güvertesinin **0,3 m'den
fazla** üstünde, **en az 4** LiDAR noktası. Güverte yüksekliği hedeften değil
bulutun kendisinden, hedefin 4,5 m çevresindeki noktalardan ölçülür. Bu yüzden
pist dik bir açıdan seçilip hedef bir arabanın tavanına düştüğünde de araba
engel sayılır ve iniş durur. 0,3 m'den alçak ya da 4'ten az nokta veren bir
şey engel sayılmaz.

Alçalma başlarken FPV kamerası — ve onunla LiDAR — dik aşağı (−89°) döner:
alçalmanın başında ve 10 m yükseklikte pist alanının tamamı görüş alanındadır.
Yere yaklaştıkça görüş daralır; 3 m'de alanın %39-41'i görülür. İniş bitince, iptal edilince ya da
durdurulunca kamera inişten önceki açısına döner. `L` ile taramaya dokunulmaz:
iniş kendi taramasını açar ve kapatır, `L`'yi bırakmak inişin taramasını
durdurmaz, iniş bitince de basılı tutulan `L` taramayı sürdürür.

İniş taraması 6 yerine **12 karede** biter (5 Hz). Dik aşağı ve yere yakın
bakarken ışın başına maliyet, LiDAR'ın kare bütçesinin ölçüldüğü pozdakinin
2-3 katıdır: 6 karede en kötü kare 7,2-8,8 ms çıktı, 12 karede 4,98-5,42 ms
(bütçe 6,0 ms). Yarı hızda da bir engel en geç saniyenin beşte birinde
görülür. `L` ile tarama 10 Hz kalır; ikisi birden tararsa yavaş olan geçerlidir.

`O` tuşu ana helipad'e, merkezinden 3,5 m uzağa, araba boyunda (1,8 × 1,5 ×
4,2 m) bir deneme engeli koyar; tekrar basınca kaldırır. Ayarlar menüsü
açıkken tuş bir şey yapmaz. Engelle bir otomatik iniş denenirse alçalma
başlamadan durur.

## Doğrulama

Toplam 19 doğrulama komutu vardır; 10'u headless, 9'u gerçek bir pencerede
render alır. Hepsi gerçek Godot motorunu çalıştırır. Kanıt dosyaları
`test-output/` altına yazılır. Bu üç sayı elle sayılmaz:
`tests/static_check.gd` aşağıdaki komutları sayar ve bu satırla
karşılaştırır — daha önce iki kez eskimişti.

Her script ve sahne yükleniyor mu, ana sahne var ve açılıyor mu, **yirmi dört**
eylemin her biri beklenen fiziksel tuşa bağlı mı (ek tuş eklemek serbesttir,
tabloda yazan tuşun bağlı kalması yeterlidir), ve otomatik iniş kapılarının
ölçtüğü hiçbir bina/ağaç/pist yerinden veya boyutundan oynamış mı:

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

Otomatik iniş: hedef tahmininin geometrisi ve her reddetme yolu, seçim kapısı,
yaklaşma/alçalma durum makinesi, iki iptal kuralı, manuel kilit, hangi tuşa
basıldığının hangi piste inildiğini belirlemesi, beş farklı başlangıç pozundan
uçurulan tam inişler, üç çatı pistine (12/20/34 m) yapılan tam inişler, ve
inişin gerçek istemcinin kendi HTTP yanıt yolundan sürülmesi. Kontrollerin bir
kısmı gerçek zamanda uçurulan tam inişler olduğu için headless kapılar içinde
en uzunudur; bu makinede ölçülen süre 4 dakika 41 saniye:

```bash
bash tools/godot.sh --headless --path . --script res://tests/auto_landing_unit_test.gd
```

Otomatik iniş, gerçek pencerede: teklifin ekrana gerçekten çizilmesi, tam bir
iniş, `X` ile iptal ve tespit kaybında güvenli durdurma:

```bash
bash tools/godot.sh --path . --script res://tests/auto_landing_scenario.gd
```

Çoklu hedef, gerçek pencerede: aynı karede numaralanmış iki pist (biri çatıda),
numaraların pistlerine yapışması, basılan numaranın pistine inilmesi, büyütülmüş
panellerin kalıcı HUD ile çakışmaması, `X` ile iptal ve seçilen pist
kaybolduğunda — başka bir pist tüm kare boyunca görünürken — güvenli durdurma:

```bash
bash tools/godot.sh --path . --script res://tests/multi_target_scenario.gd
```

İniş bölgesi güvenliği, headless: engel kuralının sınırları, güvertenin
buluttan ölçülmesi, inişin LiDAR taramasını kendisinin açıp kapatması ve
12 karelik tarama hızı, gerçek otopilotla iki pistte engelli ve engelsiz
inişler ve `O` tuşu. Testler oyuncunun kayıtlı ayarlarını okumaz; sahne
`tests/shipped_scene.gd` ile, ayar dosyası testlere ait bir yola yönlendirilerek
yüklenir:

```bash
bash tools/godot.sh --headless --path . --script res://tests/landing_zone_unit_test.gd
```

İniş bölgesi güvenliği, gerçek pencerede, dört pistin hepsinde: boş piste
alarmsız iniş, alçalma boyunca dik aşağı bakış ve alanın görülmesi, park etmiş
arabanın inişi alçalmadan önce durdurması ve HUD'daki yazı, alçalmada gelen
arabanın inişi dokunuştan önce durdurması, merkezdeki ve tavanına hedef düşen
araba, ve iniş sırasında LiDAR'ın en kötü kare maliyeti. Tespit kutuları, öteki
iniş senaryolarındaki gibi pistin kameradaki izdüşümünden beslenir: tespit
servisi pisti yalnızca neredeyse tepeden bulur.

```bash
bash tools/godot.sh --path . --script res://tests/landing_zone_scenario.gd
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


Bu görevin eklediği otoriteler: sinyal kalitesi rampası ve kesinti kapısı,
ayarların kırpılması/kalıcılığı/canlı uygulanması, tespit geçmişinin epizot
kuralı ve halka sınırı, ve bunların `scenes/main.tscn` içindeki gerçek bağlantısı:

```bash
bash tools/godot.sh --headless --path . --script res://tests/final_polish_unit_test.gd
```

Gerçek pencerede: shader'ın tam sinyalde görev öncesiyle piksel piksel aynı
olduğu, sıfır sinyalde dört bozulma teriminin her birinin ayrı ayrı çalıştığı,
dört özelliğin birlikte çalıştığı, çözünürlük değişince panelin yerinden
oynamadığı ve HUD bölgelerinin çakışmadığı:

```bash
bash tools/godot.sh --path . --script res://tests/final_polish_scenario.gd
```

**On dakikalık** kesintisiz oynanış: drone sürekli bozulma bantlarını geçerken
statik bellek, düğüm/nesne/orphan sayıları ve kare süresi iki saniyede bir
örneklenir, ilk üçte bir ile son üçte bir karşılaştırılır. Tam süre koşar, bu
yüzden on dakika sürer:

```bash
bash tools/godot.sh --path . --script res://tests/soak_probe.gd
```

Ölçüm yöntemi hakkında bir not: bu makinede ana döngü ekran tazeleme hızına
sabitlenebiliyor (bkz. `tests/fpv_render_probe.gd`), ve Godot'un dokümanı
`TIME_FPS`'in saniyede bir güncellendiğini söylüyor. Bu yüzden ortalama FPS tek
başına ayırt edici değildir; kaydedilir ama testin dayandığı şey değildir.
Gerçek sinyali bellek/nesne eğrileri ve kare süresinin eğilimi taşır — Godot
orphan düğümleri sızıntı göstergesi olarak belgeliyor, Unity'nin resmi sızıntı
iş akışı da aynı şekilde zaman içindeki bellek eğrisini karşılaştırmayı öneriyor.

### LiDAR nesne tespiti

LiDAR, FPV kamerasının gördüğü yeri tarar: ışınlarını kameranın bakış pozundan
ve görüş açısından atar (95° dikey, 320×180 en-boy oranıyla ~125,5° yatay), ve
`↑`/`↓` ile kamera eğildiğinde tarama da onunla eğilir. Drone'un arkası
taranmaz. Bir tarama 128 sütun × 48 satır = 6144 ışındır, görüntü düzleminde
eşit aralıklıdır ve her karede bir sütun dilimi olmak üzere altı karede
tamamlanır — 10 Hz'lik bir katı-hal ünitesinin tarama süresi. Poz formülü tek
yerdedir (`FpvCameraRig.get_view_transform()`); kamera da sensör de onu
kullanır.

`L` tuşuna kısa basmak bir tarama ister, basılı tutmak sürekli tarar. Zemin
düzlemi noktaların kendisinden kestirilip ayrılır (±0,15 m bant), kalanı 2 m'lik
voxel komşuluğuyla kümelenir ve her küme için 3B kutu, mesafe ve boyut
raporlanır. Mesafe, ışınların çıktığı kamera merceğinden ölçülür; sol üstteki
panel (hız/irtifa göstergesinin altında) en yakın nesneyi önce listeler. Çıktı etiketsizdir: kümeleme ışının
çarptığı düğümün adını okumaz.

Tespit karede değil, bir `WorkerThreadPool` iş parçacığında çalışır; sonuç bir
sonraki fizik karesinde toplanır. Basılı tutmada LiDAR'ın en kötü ana iş
parçacığı karesi 6,0 ms'yi geçemez. Beş ardışık koşuda 4,8-5,3 ms ölçüldü;
tespit karede çalışınca ~8 ms. Pay dar ve ölçüm koşudan koşuya değişir: bu
makinede odaksız pencere ışın dilimini headless'a göre 2-5 kat yavaşlatıyor.
Panel alttaki bant (kontrol ipucu ve otomatik iniş teklif satırı) ile sağ
sütun arasında sığmıyorsa kendini gizler: 934×424 ve üstünde görünür. 1280×720'de
açık ayar menüsüyle çakışmaz; daha dar pencerelerde menü, öteki paneller gibi onu
da örter.

Bilinen sınır: bir duvara ~2-3,5 m'den yakın park etmiş bir araba o duvarın
kümesine katılabilir — mesafe tabanlı kümelemenin bölme ödünleşimi. Başka bir
gövdeye iki voxel kenarından (4 m) yakın olmayan bir araba 10, 15, 20 ve 30 m'de
kendi kümesini alır.

Sensör, kümeleme ve tuş davranışı headless ölçülür; raycast bir render cihazı
gerektirmediği için aynı poz aynı bulutu verir. Kapı, sensörün döndürdüğü her
noktanın kamera konisinin içinde olduğunu (varsayılan eğimde ve -60°'de),
bulutun kameranın ızgarasıyla nokta nokta aynı olduğunu, görülen nesnelerin
bakılan yöne bağlı olduğunu, zemin ayırmanın nokta nokta isabetini ve panel
satırlarının ayrı nesneler olduğunu ölçer:

```bash
bash tools/godot.sh --headless --path . --script res://tests/lidar_unit_test.gd
```

HUD yerleşimi ve kare başına maliyet gerçek bir pencere ister. Headless 64×64
bir viewport kullanır, bu da alta çapalı kontrolleri çökertir ve panelleri
gizler; kare bütçesi de ancak gerçekten çizilen bir kareye karşı anlam taşır.
Senaryo önce LiDAR boştayken, sonra `L` basılı tutulurken ölçer ve yerleşimi
birkaç pencere yüksekliğinde dener:

```bash
bash tools/godot.sh --path . --script res://tests/lidar_scenario.gd
```

`--evidence-name` bir dosya adı alır; yol ayırıcı veya `..` içeren bir ad
reddedilir ve hiçbir şey yazılmaz.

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
scripts/fpv_signal_link.gd   downlink kalitesinin tek otoritesi
scripts/settings_store.gd    ayarların okunması, kırpılması, uygulanması, kaydı
scripts/settings_menu.gd     Tab ile açılan ayarlar paneli
scripts/detection_history.gd       epizot kuralı ve halka tampon
scripts/detection_history_panel.gd tespit geçmişi listesi
scripts/landing_target_estimator.gd  tespit kutusundan 3B hedef konumu
scripts/auto_landing_controller.gd   otomatik iniş otopilotu ve iptal kuralları
scripts/auto_landing_hud.gd          iniş teklifi, durum yazısı ve iki tuş
scripts/landing_zone_monitor.gd      iniş sırasında pist alanında engel arar
scripts/test_obstacle.gd             O tuşu: ana helipad'e deneme engeli
scripts/lidar_sensor.gd              kameranın konisini tarayan LiDAR
scripts/lidar_cluster_detector.gd    zemin ayırma ve noktalardan kümeleme
scripts/lidar_scan_input.gd          L tuşu: kısa bas / basılı tut
scripts/lidar_overlay.gd             tespiti tutar, dünyada tel kafes kutular
scripts/lidar_panel.gd               sol üstteki LiDAR nesne listesi
shaders/fpv_scanline.gdshader  scanline/gürültü ve sinyal bozulması efektleri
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

- Alçalmanın son metresinde pist alanına giren bir engel görülmeyebilir.
  Drone güvertenin ~1 m üstündeyken, merkezden 3,5 m yandaki bir araba dik
  aşağı bakan kameranın görüş alanının dışında kalır: üç çatı pistinde görülmez
  ve iniş tamamlanır (ana helipad'de görüldü). 2 m ve yukarısında gelen araba
  dört pistte de inişi durdurur.
- Otomatik inişte hedefi bulan ışın, dik yüzeyleri (duvar) reddeder ama **düz
  çatıları** reddedemez: çatı da yere paraleldir. Pist ile kamera arasında düz
  çatılı bir bina varsa tahmin "kullanılabilir" döner. Ölçülen örnek: (-38, 26,
  20) pozundan ışın Building4'ün çatısına düşer ve hedef pistin 28 m uzağında
  çıkar. Bunu yakalayan şey, hedefin bir anda kaymasını durduran iptal kuralı ve
  teklifin yalnızca pist kadrajdayken görünmesidir. Tek adımlık sınırın yanında
  kümülatif bir sınır da vardır: küçük adımlarla yürüyen bir hedef tek adım
  kuralını geçebilir, onaylanan noktadan toplam uzaklık kuralını geçemez.
- İrtifa göstergesi `y = 0` zemin düzlemine göredir; bir binanın üzerindeyken
  binanın çatısına olan yüksekliği değil, zemine olan yüksekliği gösterir.
- Ses ve hasar modeli yoktur; kapsam dışı bırakılmıştır. Menü olarak yalnızca
  `Tab` ile açılan ayarlar paneli vardır (tespit aralığı ve FPV çözünürlüğü);
  ses, grafik kalitesi veya tuş atama bölümleri yoktur.
- Yakalanan kareler diske hiç yazılmaz; yalnızca bellekte tutulur ve tespit
  servisine gönderilirken doğrudan istek gövdesine kopyalanır. Servisin adresi
  çalışma zamanında değiştirilemez (yalnızca `@export` varsayılanı).
- Tespit geçmişi yalnızca bellektedir: oyun içi panelde gösterilir, diske
  yazılmaz ve oyundan çıkınca kaybolur. Kalıcı olan tek şey `user://settings.cfg`
  içindeki iki ayardır. Liste `capacity` (varsayılan 50) kaydında sabittir;
  daha eski tespitler geri getirilemez.
- Yakalama, motorun görüntüyü geri okuyabilmesini gerektirir. Headless
  çalıştırmada `capture_now()` boş tampon döndürüp bir kez uyarır ve otomatik
  kadans durur; bu bir hata değil, kasıtlı davranıştır. Yetenek varsayımla değil,
  deneyerek belirlenir — bazı backend'lerde render cihazı `null` görünse de geri
  okuma çalışır.
- Panel, `reserved_left_px + panel_margin.x + panel_size.x + 2 × border_width`
  genişliğine sığmadığında kendini gizler. Varsayılanlarda bu eşik **844 piksel**
  (340 + 20 + 480 + 4): 843 ve altında panel görünmez, 844 ve üstünde görünür.
  Amaç hız göstergesinin üzerine binmemesi; `reserved_left_px` ile ayarlanabilir.
  Panel büyüdükçe eşik de büyür, bu yüzden `tests/fpv_scenario.gd` eşiği sabit
  bir listeden değil panelin kendi ayarlarından hesaplar.
- `FpvPanel.panel_size` ile `FpvCameraRig.fpv_resolution` farklı olabilir ve
  artık normalde farklıdır: ayarlar menüsü feed çözünürlüğünü değiştirirken
  panelin ekrandaki boyutu sabit kalır, görüntü de `KEEP_ASPECT_CENTERED` ile
  ölçeklenir. Bu beklenen davranıştır; başlangıçta bir kez bilgi satırı basılır.
- Sinyal kaybı efektinin ayrı bir açma/kapama anahtarı yoktur. `effect_enabled`
  yalnızca kozmetik scanline/gürültü katmanını kapatır; sinyal durumu tespit
  kapısının da okuduğu oynanış durumudur, ve panele özel bir geçersiz kılma
  görüntünün temiz görünüp tespitin ölü olduğu bir çelişki üretirdi. Efekti
  susturmanın yolu `FpvSignalLink`'i (örneğin `dropouts_enabled`) ayarlamaktır.
