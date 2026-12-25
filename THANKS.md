# Thanks

**English** | [Türkçe](#teşekkürler)

People who gave their time to this project, and what each pull request did.

### [@YangZhou91](https://github.com/YangZhou91)

**[#3](https://github.com/new-green/VoodooHDA-SOF/pull/3): Release the device lock on suspend and resume reset failures** (merged 2026-12-24, released in 3.6.9-sof6)

- **The fix:** if the controller reset failed on suspend or resume, the driver kept its device lock, and the next caller could hang on it. The lock is now released on both paths.
- **The test:** ran the stress test on a second HP ProBook 440 G9 (i5-1240P, `103c:8979`), the first laptop other than ours: 59 recordings with the raw microphone, none failed. After the merge it ran again with noise reduction on: 179 recordings, none failed. That laptop now has its own profile.
- **The find:** pointed out that `stress.sh` had the microphone numbers of our laptop hard-coded. It now asks the driver instead.

This was the first pull request to this project. Thank you!

---

The projects this driver is built on are listed in [Licences and credits](README.md#licences-and-credits). Want to help? See [CONTRIBUTING.md](CONTRIBUTING.md).

# Teşekkürler

[English](#thanks) | **Türkçe**

Bu projeye zamanını verenler ve her pull request'in ne yaptığı.

### [@YangZhou91](https://github.com/YangZhou91)

**[#3](https://github.com/new-green/VoodooHDA-SOF/pull/3): Uykuya geçişte ve uyanışta reset başarısız olursa cihaz kilidini bırak** (24.12.2026'da birleştirildi, 3.6.9-sof6 ile yayınlandı)

- **Düzeltme:** uykuya geçerken ya da uyanırken denetleyici reseti başarısız olursa sürücü cihaz kilidini bırakmıyordu ve kilidi sonra isteyen takılabiliyordu. Kilit artık iki yolda da bırakılıyor.
- **Test:** stres testini ikinci bir HP ProBook 440 G9'da (i5-1240P, `103c:8979`) çalıştırdı. Bizimki dışında denenen ilk laptop bu: ham mikrofonla 59 kayıt, hiçbiri başarısız olmadı. Birleştirmeden sonra gürültü azaltma açıkken tekrarladı: 179 kayıt, yine sıfır hata. O laptopun artık kendi profili var.
- **Bulgu:** `stress.sh` içinde mikrofon numaralarının bizim laptopa göre sabit yazıldığını fark etti. Script artık bunu sürücüye soruyor.

Bu, projeye gelen ilk pull request'ti. Eline sağlık!

---

Bu sürücünün temelindeki projeler [Lisanslar ve emeği geçenler](README.tr.md#lisanslar-ve-emeği-geçenler) bölümünde. Yardım etmek ister misin? Bkz. [CONTRIBUTING.tr.md](CONTRIBUTING.tr.md).
