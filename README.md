# BelgeBul

Mac üzerinde belgelerin **dosya adlarını ve içindeki metni** arayan, çevrimdışı masaüstü uygulaması. Arayüz Türkçedir. Türkçe, Norveççe (Bokmål/Nynorsk) ve İngilizce metinleri arar.

Arayüz beyaz yan panel ve yumuşak gri vurgularla açık renk kullanır; macOS koyu modda olsa da açık görünüm korunur.

## Kullanım

1. `BelgeBul.app` uygulamasını açın. İsterseniz kendi Uygulamalar klasörünüze taşıyın.
2. **Klasör ekle** ile belgelerinizin bulunduğu klasörleri seçin. Alt klasörler de taranır. Kullanıcı ana klasörünüzü seçerek kapsamı genişletebilirsiniz; macOS erişim izinleri geçerlidir.
3. Arama kutusuna sözcük veya ifade yazın. **Birden fazla sözcük Google’daki gibi belgenin herhangi bir yerinde aranır ve en ilgili sonuçlar önce gelir.** Örneğin `pankreatit behandling`, bir paragrafta `pankreatitt`, birkaç paragraf sonra `Behandling` geçen belgeyi de bulur. Sıralama: önce tüm sözcükleri içeren belgeler; bunlar arasında sözcüklerin yan yana (ifade olarak), birbirine yakın veya aynı sayfada geçtiği belgeler öne çıkar. Sözcüklerin yalnızca bir kısmını içeren belgeler sonra gelir; nadir sözcüğü içerenler daha üsttedir ve sonuçta eksik sözcük “Eksik: …” olarak gösterilir. Üç veya daha uzun sözcükler ile son sözcük, sözcük başı olarak da eşleşir (`behandling` → `behandlingen`, `ikke medika` → `ikke medikamentelle`). Bir belgeden en fazla üç bölüm listelenir. Tam ifade aramak için çift tırnak kullanın: `"ikke medika"` veya `“ikke medika”` yalnızca bu tam ifadeyi aynı sırayla bulur. Satır sonları, sekmeler ve fazladan boşluklar ifadeyi bölmez; noktalama işaretleri yazıldığı gibi eşleşir. Tek sözcükte `rap` → `rapor`; `"rap"` ise yalnızca tam `rap` sözcüğünü arar. Büyük/küçük harf ve aksan toleransı korunur.
4. Sonucu seçin. **Dosya adları** bölümünde `2025` sorgusu `2025.odt`, `2025.docx` veya `Rapor 2025.docx` gibi dosyaları bulur. Dosya adına tıklamak tüm belgeyi açar: PDF özgün sayfalarıyla, Word/Writer ve diğer metin belgeleri tüm çıkarılan metniyle, PowerPoint tüm slayt metinleri sırasıyla gösterilir. **İçerik eşleşmeleri** bölümünde ise önceki gibi PDF ilgili gerçek sayfada, Word ve Writer eşleşmenin olduğu metin bölümünde açılır; eşleşmeler vurgulanır.
5. **Özgün dosyayı aç**, belgeyi macOS’ta varsayılan uygulamasında açar. `.odt` için LibreOffice Writer, `.docx` için Word veya Writer varsayılan olarak seçilebilir. Harici uygulamada otomatik sayfa/metin konumuna gitme bu sürümün özelliği değildir.
6. **Otomatik güncelleme açıktır.** Uygulama çalışırken seçilen klasörler ve alt klasörlerindeki yeni, değişen, taşınan veya silinen dosyalar otomatik olarak arama dizinine yansır. Toplu değişiklikler kısa bir beklemeden sonra birlikte taranır; değişmeyen belgelerin metni yeniden çıkarılmaz. Açık arama sonuçları da yenilenir.
7. Uygulama kapalıyken dosya takibi yapılmaz. Yeniden açıldığında seçili klasörler otomatik taranır. Mac uykudan uyandığında veya uygulamaya dönüldüğünde kaçırılmış değişiklikler kontrol edilir. Pencereyi küçülterek uygulamayı arka planda açık bırakabilirsiniz. **Tara / Güncelle** düğmesiyle istenildiğinde elle de taranabilir.

## Dosya adında arama ve tüm belge önizlemesi

Dosya adında arama, seçilen klasörlerde başarıyla dizine alınmış desteklenen belgeleri kapsar. Yazılan metin uzantı dahil dosya adının herhangi bir yerinde aranır; üst klasörün adı eşleşme sayılmaz. Büyük/küçük harf ve aksan toleransı korunur. Örneğin `.odt` yazarak Writer belgelerini bulabilirsiniz. Dosya adı sonuçları ve içerik sonuçları ayrı ayrı en fazla 200 kayıt gösterir.

Dosya adı sonucu seçildiğinde tam metin dosyadan yeniden okunur; uzun belgelerde yalnızca ilk arama bölümü gösterilmez ve bölümler arasındaki arama örtüşmeleri metni tekrar ettirmez. Yükleme sırasında başka sonuca geçilebilir. Silinmiş veya artık okunamayan dosya için önizleme hata mesajı gösterir.

**Özgün görünüm:** LibreOffice kuruluysa Word (DOCX/DOC), Writer (ODT), RTF ve PowerPoint (PPTX) belgeleri önizlemede biçimleri, tabloları ve resimleriyle sayfa sayfa gösterilir. İçerik sonucuna tıklayınca ilgili sayfa/slayt açılır ve eşleşmeler sarıyla işaretlenir; oklarla belgedeki tüm eşleşmeler arasında gezilebilir. Görünüm LibreOffice ile yerel olarak PDF’e dönüştürülür ve `~/Library/Caches/BelgeBul/Previews` altında (en fazla ~2 GB) saklanır. Tarama bittikten sonra Office belgeleri düşük öncelikle arka planda önceden hazırlanır (en son değişenler önce; önbellek %70 dolunca durur); arama sonuçlarının ilk sekizi sıranın başına alınır. Böylece çoğu belge tıklanınca anında açılır; henüz hazırlanmamış bir belgenin ilk açılışı birkaç saniye sürebilir. Belge değişince görünüm yeniden hazırlanır. PowerPoint konuşmacı notları bu görünümde yer almaz; notlardaki eşleşmede ilgili slayt açılır. LibreOffice yoksa veya dönüştürme başarısız olursa metin önizlemesi gösterilir.

## Option+S ve pencere

- **Option+S (⌥S)** BelgeBul’u açar ve kapatır: kapalıyken gösterir ve arama kutusuna odaklanır, açıkken gizler. Tekrar açınca arama, sonuçlar ve önizleme kaldığı yerden devam eder.
- Pencere, Oversetter gibi diğer pencerelerin ve tam ekran uygulamaların üzerinde görünür. **Dışarıda (başka bir uygulamada veya masaüstünde) bir yere tıklayınca gizlenir**; klasör seçme penceresi açıkken gizlenmez. Kısayol, imlecin bulunduğu monitörü kullanır.
- Kapatma düğmesi veya **⌘W** yalnızca paneli gizler. Arka plandaki klasör takibi ve kısayol çalışmaya devam eder. **⌥S** ya da menü çubuğundaki BelgeBul simgesiyle tekrar gösterilebilir.
- **⌘Q** veya menüde **BelgeBul’dan Çık**, uygulamayı tamamen kapatır. Bundan sonra kısayolun çalışması için uygulamayı yeniden açmak gerekir.
- Kısayol için Erişilebilirlik/Giriş İzleme izni istenmez. Option+S başka bir uygulama veya ikinci BelgeBul kopyasıyla çakışırsa yan panelde açıklama gösterilir.

## Dosya türleri ve konumlar

| Biçim | Arama ve önizleme |
|---|---|
| PDF | Gerçek PDF sayfa numarası; özgün sayfa görünümü ve eşleşme vurgusu |
| Taranmış PDF | OCR açıkken macOS Vision ile metin tanıma; sayfa ve metin bölgesi vurgusu |
| PPTX (PowerPoint / Impress) | Slayt metinleri ve konuşmacı notlarında arama, gerçek slayt sırası ve eşleşen metin önizlemesi; notlar slayt metninin altında “Notlar:” başlığıyla gösterilir |
| DOCX (Word) | Metin çıkarma; gövde, başlık, altbilgi ve notlar; eşleşen metne kaydırma |
| ODT (LibreOffice Writer) | Belge metni, başlıklar, tablolar içindeki metin; eşleşen metne kaydırma |
| DOC | macOS `textutil` dönüştürücüsünün okuyabildiği eski Word belgeleri |
| TXT, MD, RTF, HTML | Çıkarılan metinde arama ve vurgulu önizleme |

Word ve Writer belgelerinin özgün sayfa düzeni metin önizlemesinde korunmaz. Bu belgelerde sayfa numarası üretilmez. PDF sayfa numarası, PDF içindeki sıradır; belgenin basılı sayfa etiketi farklı olabilir.

## Diller

- Büyük/küçük harf ve aksan toleranslı arama; `I`, `İ`, `ı`, `i` eşdeğerdir.
- Norveççe `æ` ve `ø` korunur, büyük/küçük harf eşleşir. Aksan toleransı nedeniyle `å` ve `a` eşleşebilir.
- OCR dilleri bu Mac’te Türkçe, İngilizce, Bokmål ve Nynorsk için doğrulanmıştır. Başka bir Mac’te macOS’un kullanılabilir modelleri kontrol edilir ve eksik model bildirilir.
- OCR hatasız transkripsiyon garantisi vermez. OCR, PDF’nin yerleşik metni olmayan sayfalarında çalışır; metin ve resim karışık sayfalardaki tüm resimleri ayrıca okumaz.

## Kapsam ve yerel veriler

Belgeler ve aramalar internete gönderilmez. Dizin `~/Library/Application Support/BelgeBul/Library.sqlite` altında yerel olarak saklanır; parola ile şifrelenmez. Klasörü uygulamadan kaldırmak, onun arama kayıtlarını da kaldırır; özgün dosyalara dokunulmaz. Başka seçili bir klasörün kapsamında kalan dosyalar dizinde tutulur.

Yalnızca seçilen klasörlerdeki desteklenen biçimler taranır. Gizli dosyalar, uygulama paketleri ve sembolik bağlantılar takip edilmez. Buluta özel, indirilmemiş dosyalar önce yerel olarak kullanılabilir hale getirilmelidir. Okuma izni olmayan klasörler ve okunamayan belgeler tarama sorunlarında gösterilir.

Dosya boyutuna, Office arşivlerinin açılmış boyutuna veya çıkarılan metin miktarına sabit bir boyut sınırı uygulanmaz. Önceki sürümde boyutu nedeniyle atlanan belgeler sonraki taramada yeniden denenir.

Eski `.ppt` sunumları önce PowerPoint veya LibreOffice Impress ile `.pptx` olarak kaydedilmelidir. PPTX desteği slaytlarda saklanan metin kutularını, tablo metinlerini ve konuşmacı notlarını kapsar; ana slayttan miras kalan metinler, gömülü dosyalar ve slayt resimlerine OCR bu sürümde yoktur.

Word, Writer ve PowerPoint tablolarında her satır önizlemede tek satır olarak, hücreler ` │ ` ile ayrılarak gösterilir; iç içe tablolarda iç tablonun satırları `; ` ile ayrılır. Tamamen boş satırlar atlanır.

Pages, XLSX, e-posta arşivleri ve bağımsız resim dosyaları bu sürümde desteklenmez. Parolalı belgeler önce kullanıcı tarafından açılmalıdır. Sonuçlar ilk 200 metin bölümüyle sınırlıdır. Uzun metinler yaklaşık 8.000 karakterlik, kısa örtüşmeleri olan bölümlerde gösterilir.

## Derleme

Apple Silicon Mac için hazır `.app` teslim edilir. Kaynak kod macOS 13 ve üzerini hedefler; bu teslimat macOS 26 üzerinde doğrulanmıştır. Tam Xcode kurulumu gerekir; üçüncü taraf paket bağımlılığı yoktur.

```sh
cd BelgeBul
./scripts/build-app.sh
```

Testler:

```sh
CLANG_MODULE_CACHE_PATH=/tmp/belgebul-clang-cache \
SWIFTPM_MODULECACHE_OVERRIDE=/tmp/belgebul-swift-cache \
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcrun swift test --disable-sandbox
```

Uygulama yerel kullanım için ad-hoc imzalanır; Apple Developer ID/notarizasyon içermez.
