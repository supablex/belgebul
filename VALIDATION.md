# Doğrulama — 22 Eylül 2026

## Ortam

macOS 26.6.2, Apple Silicon arm64; Swift 6.4, Xcode 27.0. Dağıtım uygulaması release derlemedir ve ad-hoc imza doğrulamasından geçmiştir. Minimum derleme hedefi macOS 13; diğer macOS sürümleri ve Intel işlemciler bu teslimatta çalıştırılarak test edilmedi.

## Otomatik testler

### 1.3.0 dosya adı araması ve tam belge önizlemesi

Mevcut içerik aramasına ek olarak başarıyla dizine alınmış desteklenen belgelerin dosya adlarında arama eklendi. Uzantı dahil normalleştirilmiş dosya adı içinde düz metin eşleşmesi yapılır; üst klasör adı eşleşme sayılmaz. Dosya ve içerik sonuçları ayrı bölümlerde, bağımsız 200 kayıt sınırıyla gösterilir. Dosya sonucunda tüm belge açılır; içerik sonucunda mevcut bölüm/sayfa ve eşleşme gezinmesi korunur. Veritabanı şeması değişmedi.

Word/Writer/metin belgelerinde tam metin bölümlenmeden önce korunur ve seçilen dosyadan asenkron okunur. Böylece 8.000 karakterlik arama bölümlerinin örtüşmeleri önizlemede tekrar oluşturmaz. PowerPoint tam metni özgün slayt sırasından oluşturulur; PDF dosya sonuçları doğrudan tüm PDF belgesini görüntüler. Seçim değişince metin yükleme iptal edilir; eski yükleme sonucu yeni seçime yazılmaz.

43 test çalıştırıldı: **40 başarılı, 3 ortam kısıtı nedeniyle atlandı, 0 başarısız**. Gerçek DOCX/ODT ZIP örneklerinde içerikte geçmeyen `2025` dosya adından bulundu; uzun Word/Writer önizlemelerinin tamamı özgün metinle eşit çıktı. Uzun PowerPoint slaydında örtüşmesiz tam metin ve sunum sırası doğrulandı. Unicode, uzantı, düz `%`/`*`, tırnaklar, dosya yeniden adlandırma/silme, klasör kaldırma ve içerik sonuçları 200'e ulaşırken bağımsız dosya araması kapsandı. Önceki ifade, OCR/PDF, büyük belge ve klasör takibi testleri korundu; atlananlar önceki iki FSEvents ve bir Vision testidir.

Astra plan ve son kod incelemesini yaptı. Bütünleştirmede eksik actor `await` çağrıları düzeltildi; release derlemesi ve kod imzası doğrulandı. Masaüstündeki uygulama 1.3.0 olarak yeniden açıldı; mevcut 649 belgeli dizin ve klasör seçimi korundu. Canlı `2025` sorgusu 43 dosya adı ve ilk 200 içerik sonucunu gösterdi. PDF dosya sonucu tüm sayfalarıyla açıldı; Word dosya sonucu tam metin önizlemesinde açılıp kaydırma çubuğunun sonuna ulaşıldı. `ikke medika` eski davranışıyla 6 içerik sonucu ve eşleşme gezinmesini korudu. Son durumda `2025` sorgusu ve bir Word dosyasının tam önizlemesi açık bırakıldı.

### 1.2.2 son sözcüğü tamamlamadan ifade araması

Tırnaksız çok sözcüklü sorguda yalnızca son sözcük başlangıç eşleşmesi kullanır: `ikke medika` → `ikke medikamentelle`. Önceki sözcükler, sıra ve bitişiklik korunur. Tırnaklı ifadeler ve son sözcükten sonra noktalama bulunan çok sözcüklü sorgular tam eşleşir. Eşleşen son sözcüğün tamamı vurgulanır. Mevcut dizin yapısı değişmedi.

36 test çalıştırıldı: **33 başarılı, 3 ortam kısıtı nedeniyle atlandı, 0 başarısız**. Kısmi son sözcük, önceki sözcüklerin tam olması, sıra/bitişiklik, tırnaklar, noktalama ve Unicode/UTF-16 doğrulandı. Astra planı ve uygulamayı inceledi; önemli bir bulgu kalmadı. Release derlemesi ve kod imzası başarılı.

Masaüstündeki uygulama 1.2.2 sürümüne güncellenip yeniden açıldı; mevcut 649 belgeli dizin korundu. Çalışan uygulamada `ikke medika` sorgusu 6 eşleşen bölüm, `ikke-medika` ise 55 eşleşen bölüm döndürdü. Arama alanında kullanıcının istediği `ikke medika` örneği bırakıldı.

### 1.2.1 ifade araması ve açık görünüm

Birden fazla sözcük artık varsayılan olarak aynı sırada, bitişik ifade olarak aranır. Tırnak zorunlu değildir; çift düz veya tipografik tırnakla çevrelenen ifadeler de desteklenir. Tek sözcükte önek eşleşmesi korunur; tırnaklı tek sözcük tam eşleşir. İfadenin tamamı özgün metindeki UTF-16 aralığıyla vurgulanır. Satır sonu/sekme/çoklu boşluk toleransı korunur; noktalama yazıldığı gibi doğrulanır. Sonuç sınırı, özgün metin doğrulamasından sonra uygulanır. Mevcut dizinin yeniden oluşturulması gerekmez.

Yan panel beyaza, vurgular yumuşak gri tonlarına çevrildi. Uygulama ve SwiftUI içeriği açık görünüm kullanır; PDF/Word gibi özgün belgelerin içeriği değiştirilmez.

35 test çalıştırıldı: **32 başarılı, 3 ortam kısıtı nedeniyle atlandı, 0 başarısız**. Yeni testler gerçek geçici dosyalardan arama dizini oluşturur; kullanıcının `ikke medikamentalle` örneğiyle doğru sıra/bitişiklik, ters sıra, araya sözcük girme, tek sözcüklü yanlış adaylar, sözcük uzantıları, tekrar eden sözcükler, tırnaklar, Unicode/UTF-16, satır sonları, noktalama ve sonuç sınırından önce doğrulamayı kapsar. 220 noktalama nedeniyle reddedilecek aday arasından doğru sonucu `limit: 1` ile bulma testi de geçti. Atlananlar önceki iki FSEvents ve bir Vision testidir.

Release derlemesi ve kod imzası doğrulandı. Astra son incelemesinde açık doğruluk engeli bulunmadı. SQLite sıralaması iptal edilebilir hale getirildi; çok büyük veri kümesinde sıralama sırasında iptal ayrıca yük testiyle denenmedi.

Masaüstündeki uygulama 1.2.1 sürümüne güncellendi ve yeniden açıldı. Beyaz yan panel ve açık gri görünüm görsel olarak doğrulandı (`BelgeBul-acik-tema.jpg`). Mevcut klasör seçimi ve 646 belgeli dizin korundu. Canlı aramada `ikke medikamentalle` için sonuç gelmedi; belgedeki gerçek yazım olan `ikke-medikamentalle` için bir bölüm ve tek bütün ifade vurgusu (`1 / 1`) bulundu. Kontrol sonunda arama alanı temizlendi.

### 1.2.0 global kısayol ve üstte kalan panel

Release derlemesi ve ad-hoc imza doğrulaması başarılı. 25 çekirdek testi yeniden çalıştırıldı: **22 başarılı, 3 ortam kısıtı nedeniyle atlandı, 0 başarısız**. Bu testler belge/dizin davranışını kapsar; pencere kontrolleri ayrıca çalışan uygulamada yapıldı.

Mimaride `/Applications/Oversetter.app` içindeki NSPanel, status-bar pencere düzeyi, tüm Spaces/tam ekran yardımcı pencere ve Carbon kısayol yaklaşımı referans alındı. macOS 13+ için [Apple’ın canJoinAllApplications davranışı](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/canjoinallapplications) da uygulanır. Tek panel doğrudan AppKit yaşam döngüsüyle tutulur; boş SwiftUI Settings penceresi oluşmaz. Astra incelemesindeki, panel gösteriminin aktivasyon bildirimi üretmemesi nedeniyle kaçabilecek dizin kontrolü düzeltildi.

Aynı release çalıştırılabilir dosyasını kullanan, ayrı bundle kimlikli test kopyasında:

- Option+G kaydı başarılı oldu ve arayüzde kısayol göstergesi belirdi.
- İlk açılışta arama alanına doğrudan yazılabildi.
- Safari’de boş bir pencere tam ekrana alındıktan sonra BelgeBul paneli açıldı; arama ve klasör seçiciyi açma/iptal etme çalıştı.
- Panel kapatılınca başka bir pencere açılmadı. Aynı gösterme yordamını kullanan ⌘F komutuyla geri getirildi; sorgu ve klavye odağı korundu.
- Küçültme ve geri gösterme, klasör seçici sonrası klavye odağı ve ⌘Q ile çıkış kontrol edildi.

Otomasyon aracı sistem genelinde tuş basımı üretemediğinden, başka uygulamadayken fiziksel Option+G ile uçtan uca kontrol yapılamadı. Global kayıt ile ortak gösterme yordamı ayrı ayrı doğrulandı. İkinci fiziksel monitör ve tüm tam ekran uygulamalar ayrıca denenmedi.

### 1.1.1 boyut sınırlarının kaldırılması

100 MB dosya sınırı ile DOCX/ODT/PPTX arşiv, XML ve metin boyutu kontrolleri kaldırıldı. Bozuk belge kontrolleri, iptal ve dönüştürücü zaman aşımı korunur. Önceki taramada boyut nedeniyle başarısız olan belgeler başarılı kayıt olarak önbelleğe alınmadığından, sonraki taramada tekrar denenir; bu değişiklik için dizinin silinmesi gerekmez.

25 test çalıştırıldı: **22 başarılı, 3 ortam kısıtı nedeniyle atlandı, 0 başarısız**. Atlanan testler önceki sürümdeki iki FSEvents ve bir Vision testidir. Yeni üç test geçici, gerçek DOCX arşivleri oluşturur ve arama dizininden sonucu doğrular:

- 101 MiB medya içeren, diskte 100 MiB’den büyük belge.
- 21 MiB’den fazla çıkarılabilir metin içeren sıkıştırılmış belge; metnin sonundaki benzersiz ifade bulundu.
- Açılmış medya boyutu 401 MiB olan sıkıştırılmış belge.

1.1.1 release derlemesi ve ad-hoc kod imzası doğrulaması başarılıdır. Büyük dosya testleri uygulamanın kullandığı aynı çıkarma/dizinleme modülünde çalıştırılmıştır; her dosya biçimi için büyük dosya arayüz testi yapılmamıştır.

### 1.1 otomatik güncelleme

1.1 sürümünde 22 test çalıştırıldı: **19 başarılı, 3 atlandı, 0 başarısız**. Yeni zamanlama testleri toplu olayların birleştirilmesini, sürekli değişikliklerde en fazla beş saniyelik beklemeyi, tarama sırasında gelen değişikliklerin sonraki taramaya aktarılmasını, iptali ve uykudan dönüşü kapsar.

Kapsanan davranışlar: Türkçe/Norveççe/İngilizce metin; Unicode ve UTF-16 vurguları; çok sözcüklü önek eşleşmesi; UTF-16 dosya kodlaması; uzun metindeki emoji sınırları; gerçek DOCX/ODT arşivleri ve büyük XML; bozuk arşiv/XML reddi; PDF’de gerçek üçüncü sayfa; PowerPoint slaytlarının sunumdaki sırası; kalıcı dizin, alt klasörler, değişiklik/silme/yeniden adlandırma/klasör kaldırma; iptal; artımlı taramada uyarıların korunması; okunamayan klasörün mevcut dizini silmemesi.

Kısıtlı komut/test ortamında Apple Vision OCR, `Foundation._GenericObjCError` döndürüyor. Bu test `BELGEBUL_SKIP_VISION_TEST=1` ile atlandı. Varsayılan test komutu OCR testini atlamaz. İki FSEvents entegrasyon testi, kısıtlı ortamda olay akışı başlatılamadığı için atlandı; gerçek olay takibi aşağıdaki çalışan uygulama kontrolüyle ayrıca doğrulandı.

```sh
BELGEBUL_SKIP_VISION_TEST=1 \
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
CLANG_MODULE_CACHE_PATH=/tmp/belgebul-clang-cache \
SWIFTPM_MODULECACHE_OVERRIDE=/tmp/belgebul-swift-cache \
xcrun swift test --disable-sandbox
```

## 1.1 otomatik güncelleme kontrolü

Masaüstünde kullanılan uygulama 1.1.0 sürümüne güncellendi; kod imzası doğrulandı. Önceden seçilmiş Desktop klasörü korundu ve açılış taraması tamamlandı. Uygulamada “Otomatik güncelleme açık” göstergesi görüldü.

Yalnızca bu kontrol için oluşturulan dosyalarda, **Tara / Güncelle düğmesine basılmadan** şu işlemler doğrulandı:

- Alt klasöre eklenen TXT belgesi arama sonucuna otomatik eklendi.
- Dosyanın içeriği değişince açık sonuç listesi ve metin önizlemesi otomatik yenilendi.
- Dosya yeniden adlandırılınca sonuçtaki ad ve yol güncellendi.
- İzleme başladıktan sonra oluşturulan yeni, iç içe alt klasörlerdeki ikinci belge de bulundu.
- İki test belgesi silinince sonuç sayısı kendiliğinden sıfıra düştü ve uygulama boşta kaldı.

Kullanıcının mevcut klasör seçimi değiştirilmedi. Test dosyaları ve alt klasörleri silindi; masaüstündeki boş `BelgeBul-Otomatik-Testi` kök klasörünü kaldırmak, verilen yazma izninin üst klasörü kapsamaması nedeniyle mümkün olmadı. Uyku/uyanma ve uzun süreli olay yükü gerçek cihazda ayrıca çalıştırılmadı; zamanlama davranışı birim testleri ve Astra incelemesiyle kontrol edildi.

## İlk sürümün çalışan uygulama kontrolü

Hazır `.app`, macOS arayüzünden açıldı. Yalnızca teslim edilen örnek belgeler kullanıldı; kişisel belge klasörleri taranmadı.

- Klasör seçimiyle tarama: TXT, DOCX, ODT, PDF ve PPTX dizine alındı.
- Uygulama yeniden başlatıldığında seçilen klasör ve dizin korundu.
- `istanbul` araması, `İstanbul` içeren belgeleri buldu.
- Yerleşik metin içeren PDF, **3. sayfada** açıldı ve eşleşme sarı işaretlendi.
- Writer `.odt` belgesi eşleşen metin önizlemesinde açıldı.
- PowerPoint `.pptx` sonucu doğru **2. slayt** etiketiyle vurgulu metin önizlemesinde açıldı.
- OCR açıkken gerçek raster PDF uygulama içinde başarıyla okundu; dizin 5 belgeden 6 belgeye (PowerPoint dahil) ulaştı ve OCR sonucu ilgili sayfada bölge vurgusuyla açıldı. Bu, test ortamındaki OCR erişim kısıtının normal uygulamada oluşmadığını doğrular.
- Arayüz ekran görüntüsü `BelgeBul-onizleme.jpg` dosyasında bulunur.

Astra mimari kararları ve son incelemeleri yaptı. Luna ajanları ortam/API araştırması, ilk uygulama ve test çalışmalarına katıldı; bütünleştirme sırasında bulunan hatalar giderildi.
