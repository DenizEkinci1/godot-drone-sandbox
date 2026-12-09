# HUD tasarım sistemi

Bu belge yeni bir tasarım yönü değildir. Drone simülatörünün HUD'unda kodda
zaten tanımlı olan görsel dili ve yerleşim kurallarını yazar, böylece yeni bir
panel onu tahmin ederek değil buradan okuyarak eklenir. Kaynak: Faz 1 (LiDAR),
plan v10 bölümü (kullanıcı kararı: "hafif arayüz kapanışı"). Bu fazdaki yerleşim hatalarının
çoğu aşağıdaki kurallardan biri yazılı olmadığı için yaşandı; her kuralın
yanında bedelinin ödendiği bulgu var.

## Konsept

Uçuş aletinin üstüne konmuş sakin bir gösterge katmanı. 3B dünya ekranın
sahibidir; HUD onun kenarlarına çekilir, koyu yarı saydam paneller içinde açık
gri metinle konuşur, dikkat isteyen tek şeyi - otomatik iniş teklifini - sarıyla
söyler. Süs yok: gradyan, gölge, bulanık cam, animasyon yok.

## Renkler

Merkezi bir tema dosyası yoktur. Her panel rengini kendi `@export` bloğunda
tutar ve bu değerler paneller arasında birebir aynıdır; yeni panel aynısını
kullanır. Değerler Godot `Color(r, g, b, a)` olarak; hex yalnızca okumak için.

| Rol | Değer | Hex | Nerede |
| --- | --- | --- | --- |
| Panel zemini | `Color(0.05, 0.06, 0.08, 0.72)` | #0D0F14 %72 | geçmiş paneli, LiDAR paneli |
| Teklif zemini | `Color(0.05, 0.06, 0.08, 0.78)` | #0D0F14 %78 | iniş teklifi / durum satırı |
| Modal zemini | `Color(0.05, 0.06, 0.08, 0.88)` | #0D0F14 %88 | ayar menüsü |
| Metin | `Color(0.878431, 0.898039, 0.921569, 1.0)` | #E0E5EB | panel başlık ve satırları, ipucu, menü |
| Panel kenarlığı | metin rengi %50 | #E0E5EB %50 | geçmiş paneli, LiDAR paneli, teklif |
| Vurgulu kenarlık | metin rengi %85 | #E0E5EB %85 | FPV paneli, ayar menüsü |
| İkincil metin (boş durum) | metin rengi %80 | #E0E5EB %80 | LiDAR paneli boş durumu |
| Gösterge metni | `Color(1, 1, 1, 1)` | #FFFFFF | hız/irtifa, teklifin durum metni |
| İstem (cevap bekleyen) | `Color(1.0, 0.847059, 0.360784)` | #FFD85C | iniş teklifi |
| Uyarı | `Color(1.0, 0.541176, 0.396078)` | #FF8A65 | iniş iptal edildi |
| Dünyadaki LiDAR kutuları | `Color(0.35, 0.85, 1.0, 0.9)` | #59D9FF %90 | tel kafes kutular (gölgesiz) |
| Tespit kutusu ve etiketi | `Color(1.0, 0.290196, 0.290196)` (kutu %95) | #FF4A4A | FPV görüntüsündeki helipad tespitleri (18 px) |
| Bağlantı yok yazısı | `Color(0.9, 0.9, 0.9, 0.9)` | #E6E6E6 %90 | FPV görüntüsündeki "Sinyal yok" |
| Metin dış çizgisi | `Color(0, 0, 0, 0.75)`, kalınlık 5 | #000000 %75 | zeminsiz, dünyanın üstündeki yazılar |

Kural: dünyanın üstüne zeminsiz yazı konmaz; ya panel zemini ya da dış çizgi
vardır. (Bilinen sapma: FPV görüntüsündeki tespit etiketleri ikisini de taşımaz;
aşağıya bakın.)

## Tipografi

- Font aileleri: projenin kendi yazı tipi yoktur; Godot'nun varsayılan tema yazı tipi kullanılır. Yeni bir yazı tipi ailesi eklenmez.
- Boyut ölçeği (px): 22 gösterge (hız/irtifa) · 20 modal başlığı · 18 iniş teklifi · 16 ipucu ve modal etiketleri · 14 panel başlığı · 13 panel satırı.
- Panel başlıkları büyük harfle yazılır ("LIDAR NESNELERİ", "TESPİT GEÇMİŞİ").
- Satırlar tek satırdır ve sarılmaz; panelin genişliği en uzun gerçek satırı taşır.

## Boşluk ve biçim

- Ekran kenarından yatayda 20 px, dikeyde 16 px (gösterge ve FPV paneli üstten,
  ipucu alttan 16 px).
- Üst üste paneller arasında 8 px.
- Panel içi dolgu yatay 10 px, dikey 6 px; kenarlık 1 px (FPV paneli, iniş
  teklifi ve ayar menüsü 2 px).
- Köşe yuvarlaklığı yok, gölge yok.

## Yerleşim (1280×720 tasarım boyutu)

```
x:  20                 422          776                    1260
y:  16  Hız/irtifa (300×74)          FPV paneli (484×274)
    98  LiDAR paneli (402×208)       298 Tespit geçmişi (484×190)
                                       
   610        [ iniş teklifi / durum satırı: ortada, alttan 64 px ]
   676  ipucu satırı (x 20–1131; genişliği metnine göre büyür)
            ayar menüsü: 420×210, ekranın ortasında (x 430–850, y 255–465)
```

- **Sol sütun** (x 20'den): gösterge, altında LiDAR paneli.
- **Sağ sütun** (x = W − 504'ten): FPV paneli, altında tespit geçmişi; 484 px genişlik.
- **Alt bant** (y ≥ H − 110): yalnızca ipucu ve iniş teklifinindir. Teklif satırı
  ortalanır ve genişliği metnine göre büyür (pist sayısıyla); onun altına ya da
  üstüne panel konmaz. (R2-01: sağ alttaki LiDAR paneli pist tuşlarını örtüyordu.)
- **Ayar menüsü** ortada bir modaldır ve sahnede panellerden SONRA gelir, böylece
  açıkken panellerin üstüne çizilir (iniş satırı istisna; aşağıdaki bilinen
  sapmalara bakın). Tasarım boyutunda açık menüyle kasıtsız çakışma
  olmaz; kabul edilmiş çakışmalar adıyla listelenir (`tests/final_polish_scenario.gd`
  `INTENDED_OVERLAPS`: FPV paneli, geçmiş paneli ve tespit kutusu katmanı - kullanıcı
  kararı). (Kayıt #62: 484 px'lik LiDAR paneli menüyle 74×51 px çakışıyordu; panel
  402 px'e daraltıldı.)

## Bileşen kuralları

**Panel.** Dış kenarlık (`ColorRect`, tam dikdörtgen) + 1 px içeriden zemin
(`ColorRect`) + dolgu içinde dikey sütun (`VBoxContainer`): başlık, boş durum
yazısı, satırlar. Fare olaylarını yok sayar (`MOUSE_FILTER_IGNORE`).

- **Boyunu içeriğinden ölçer.** Panelin yüksekliği başlık ve gösterebileceği
  bütün satırlar gerçek yazı boyutlarıyla yerleştirilerek ölçülür; dışa açılan
  yükseklik yalnızca alt sınırdır. (R3-01: 160 px sabit yükseklik 8 satırın ~6'sını
  taşıyordu, son satırlar gökyüzüne taştı.)
- **Sığmıyorsa gizlenir, örtüşmez.** Pencere, paneli komşularından (sağ sütun,
  alt bant) ayrı tutamayacak kadar darsa veya kısaysa panel görünmez. LiDAR paneli
  934×424 ve üstünde görünür.
- **Satırlar geri dönüştürülür.** Satır sayısı sınırlıdır; etiketler bir kez
  yaratılır, yalnız metni ve görünürlüğü değişir.
- **Boş durum** her zaman bir şey söyler ("Tarama için L", "Henüz tespit yok") ve
  panel boyunu korur; satır gelince zıplamaz.

**Durum satırı (iniş teklifi).** Ortada, alttan 64 px; metni istem renginde
(cevap bekleyen), uyarı renginde (iptal) veya beyaz (süren iniş). Yalnızca
söyleyecek bir şey varken görünür.

**Dünyadaki işaretler.** Tel kafes kutular gölgesiz ve ışıksız çizilir
(unshaded), düz bir yüz düz dikdörtgen olarak kalır; şişirilmez.

## Hareket

HUD'da animasyon yok: paneller belirmez, kaymaz, solmaz; değişiklik bir sonraki
karede görünür. Azaltılmış hareket tercihi bu yüzden ayrı bir yol gerektirmez.
FPV görüntüsündeki sinyal paraziti bir bağlantı göstergesidir, süs hareketi
değildir.

## Erişilebilirlik

- Kontrast hedefi: metin için en az 4,5:1, en kötü gerçekçi zemine karşı (panel
  zemini parlak gökyüzünün önünde). Ölçülen (1280×720, gerçek render): panel
  zemini #464A50; satır metni 7,04:1; LiDAR panelinin boş durum yazısı %80 ile
  5,19:1 (saf beyaz gökyüzü önünde 4,61:1).
- Tespit geçmişi panelinin boş durum yazısı 3,36:1'dir; aşağıdaki bilinen
  sapmalara bakın.
- Bütün HUD eylemleri klavyeyle yapılır (tuşlar README'de); paneller fareyle
  etkileşmez, odak almaz.

## Bilinen sapmalar

Önceki fazlardan gelir; bu belge yazıldığında vardı ve bu fazda değiştirilmedi.
Yeni panel bunları örnek almaz.

- **Tespit geçmişi paneli sabit yüksekliklidir** (484×190) ve satır sayısını bu
  yükseklikten türetir; "boyunu içeriğinden ölçer" kuralından önce yazıldı.
- **Tespit geçmişi panelinin boş durum yazısı** ("Henüz tespit yok") metin
  renginin %55'idir: panel zemini gökyüzünün önündeyken 3,36:1, 4,5:1'in altında.
- **FPV görüntüsündeki tespit etiketleri** (kırmızı, 18 px) zeminsiz ve dış
  çizgisizdir; kamera görüntüsünün üstüne doğrudan yazılır.
- **İniş satırı sahnede ayar menüsünden sonra gelir** (`AutoLandingHud`), yani
  menü açıkken onun altında değil üstünde kalır. 1280×720'de ikisi kesişmez
  (satır y ≥ 610, menü y 255–465), bu yüzden bugün görünür bir etkisi yok.

## Token dosyaları

- Token dosyaları: yok - merkezi tema kaynağı bulunmaz; renk ve boyutlar her panelin `@export` bloğundadır (yukarıdaki tablo bunların listesidir).

## Yasak varsayılanlar

- Gradyan, bulanık cam (backdrop blur), gölge, parlama.
- Köşe yuvarlaklığı ve "kart" görünümü.
- Panellere renkli vurgu zemini; istem ve uyarı renkleri yalnız metindir.
- Zeminsiz ya da dış çizgisiz yazının 3B dünyanın üstüne konması.
- Panelin girişte/çıkışta animasyonla belirmesi.
- Alt bandın (ipucu + iniş teklifi) içine veya ekranın ortasına panel konması;
  ortada yalnızca modal olur.
- Yeni yazı tipi ailesi; emoji ikonlar.
- Sabit yükseklikli ve içeriği ölçülmemiş panel.

## Sürüm

- v1 (Faz 1, LiDAR, plan v10): ilk yazım; mevcut HUD dili + bu fazın yerleşim
  dersleri (R2-01, R3-01, R3-02, kayıt #62) + boş durum kontrastı (Adım 13).
- v1.1 (plan v13, inceleme tur 7 / R7-01): dikey kenar 16 px, FPV kenarlığı 2 px,
  tespit renkleri tabloya eklendi, önceki fazlardan gelen dört sapma adıyla
  listelendi.
- v1.2 (Faz 2, iniş bölgesi güvenliği, Adım 5): ipucu satırına `O  test obstacle`
  eklendi; 1280×720'de satır x 20–1131'e uzadı (ölçüm kaydı #113).
