# Opens the next version record and carries the listing text over from the version before it.
#
# App Store Connect's own website copies the description, keywords and URLs forward when you start a new
# version; the API does not, so a version created here would otherwise go up with empty text in both
# languages. This reads the newest existing version, creates the one named on the command line, and writes
# each localisation back with WHATS_NEW in place of the old release note.
#
#   uv run --with "pyjwt[crypto]" python newversion.py 1.1
import sys
from asc import call, app_id

VERSION = sys.argv[1]

# What changed in this release, in the words the store shows. One line per fix, in the order a user
# would notice them.
WHATS_NEW = {
    "en-US": (
        '• The coding tab ("Features") is no longer hidden. It sat fourth or fifth of up to eight tabs, which on most phones put it under the tab bar\'s "More" overflow; it now sits right after Live. Reading stays open to everyone, changing a setting still needs Pro mode.\n• Module scan: the car\'s model is now worked out from the firmware of all the control units that answered, not one part number at a time. The banner says how many answers it compared, and says plainly when the firmware fits several models or none — the fingerprint list covers mostly 2016 and newer.\n• Older cars, a new read: "CAN listen" reads the frames the car\'s own control units broadcast — wheel speeds, steering angle, pedals, gear, doors — and decodes them with the open opendbc catalogues. Nothing is sent to the car. It works where the powertrain CAN reaches the OBD socket, roughly 2005-2015 Toyota, Honda, Hyundai/Kia, Nissan, Subaru, Mazda, Ford, GM and VW PQ. On a car with a central gateway it hears nothing, and says so rather than looking broken.\n• A session no longer ends with "another vehicle answers on this adapter" when one control unit goes quiet. On a BMW G20 the engine module said it was busy and stopped answering while the gearbox and brakes kept going; the app compared the whole set, decided the car had changed, and ended the session. It now compares control unit by control unit. Bytes the car sends unasked reach the traffic log too, instead of leaving a gap.\n• The connection log stays readable: the same adapter error repeated 213 times in a row is now one line and a count, not 213 lines burying everything else.'
    ),
    "tr": (
        '• Kodlama sekmesi ("Özellikler") artık saklanmıyor. Sekiz sekmenin dördüncü–beşincisiydi, yani çoğu telefonda sekme çubuğunun "Daha fazla" kutusunun altına düşüyordu; artık Canlı\'nın hemen ardında. Okumak herkese açık, bir ayarı değiştirmek yine Pro modu istiyor.\n• Modül taraması: aracın modeli artık tek tek parça numarasından değil, cevap veren bütün kumanda ünitelerinin yazılımından çıkarılıyor. Banner kaç cevabı karşılaştırdığını yazıyor, ve yazılım birden fazla modele uyduğunda ya da hiçbirine uymadığında bunu açıkça söylüyor — parmak izi listesi ağırlıklı olarak 2016 ve sonrasını kapsıyor.\n• Eski araçlar için yeni bir okuma: "CAN dinle", aracın kendi kumanda ünitelerinin yayınladığı çerçeveleri — tekerlek hızları, direksiyon açısı, pedallar, vites, kapılar — dinleyip açık kaynak opendbc kataloglarıyla çözüyor. Araca hiçbir şey gönderilmiyor. Motor CAN hattı OBD soketine geliyorsa çalışıyor: kabaca 2005-2015 Toyota, Honda, Hyundai/Kia, Nissan, Subaru, Mazda, Ford, GM ve VW PQ. Merkezi gateway\'i olan araçta hiçbir şey duymuyor, ve bozukmuş gibi görünmek yerine bunu söylüyor.\n• Bir kumanda ünitesi sustuğu için oturum artık "bu adaptörde başka bir araç cevap veriyor" diye bitmiyor. Bir BMW G20\'de motor beyni meşgul deyip susarken şanzıman ve frenler cevap vermeye devam ediyordu; uygulama bütün tabloyu karşılaştırıp aracın değiştiğine karar verdi ve oturumu bitirdi. Artık ünite ünite karşılaştırıyor. Aracın istenmeden gönderdiği byte\'lar da boşluk bırakmak yerine trafik günlüğüne giriyor.\n• Bağlantı günlüğü okunur kalıyor: art arda 213 kez gelen aynı adaptör hatası artık 213 satır değil, tek satır ve bir sayı.'
    ),
}

# Fields that belong to the listing rather than to one release: these are carried over unchanged.
CARRIED = ["description", "keywords", "marketingUrl", "promotionalText", "supportUrl"]

aid = app_id()
prev = call("GET", f"/v1/apps/{aid}/appStoreVersions?limit=1")["data"][0]
print(f"carrying text over from {prev['attributes']['versionString']}")
old = {l["attributes"]["locale"]: l["attributes"]
       for l in call("GET", f"/v1/appStoreVersions/{prev['id']}/appStoreVersionLocalizations")["data"]}

vid = call("POST", "/v1/appStoreVersions", {"data": {
    "type": "appStoreVersions",
    "attributes": {"platform": "IOS", "versionString": VERSION, "releaseType": "AFTER_APPROVAL"},
    "relationships": {"app": {"data": {"type": "apps", "id": aid}}}}})["data"]["id"]
print(f"created {VERSION}: {vid}")

# Creating the version gives it one localisation, for the app's primary language; the rest are ours to add.
have = {l["attributes"]["locale"]: l["id"]
        for l in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]}

for locale, text in old.items():
    attrs = {k: text[k] for k in CARRIED}
    attrs["whatsNew"] = WHATS_NEW[locale]
    if locale in have:
        call("PATCH", f"/v1/appStoreVersionLocalizations/{have[locale]}", {"data": {
            "type": "appStoreVersionLocalizations", "id": have[locale], "attributes": attrs}})
        print(f"  {locale}: filled in")
    else:
        attrs["locale"] = locale
        call("POST", "/v1/appStoreVersionLocalizations", {"data": {
            "type": "appStoreVersionLocalizations", "attributes": attrs,
            "relationships": {"appStoreVersion": {"data": {
                "type": "appStoreVersions", "id": vid}}}}})
        print(f"  {locale}: added")
print("done")
