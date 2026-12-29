# RustDesk'e katkıda bulunmak

RustDesk herkesin katkısına açıktır. Katkıda bulunmak için aşağıdaki adımları izleyebilirsiniz.

## Katkılar

RustDesk'e veya bağımlılıklarına yapacağınız katkıları GitHub üzerinden bir çekme isteği (PR) açarak gönderin. Değişiklikleri birleştirme yetkisi olan bir ekip üyesi PR'ınızı inceler ve ana dala birleştirir ya da sizden gerekli düzenlemeleri ister. Çekirdek ekip üyeleri de aynı süreci izler.

Bir GitHub kaydı üzerinde çalışmak istiyorsanız önce ilgili kayda yorum yazarak işi üstlenmek istediğinizi belirtin. Böylece birden fazla kişi aynı iş için emek harcamaz.

## Değişikliğe başlamadan önce

- Yeni bir özellik veya iyileştirme için kod yazmaya başlamadan önce GitHub Discussions üzerinden proje yöneticilerinden onay alın. [Özellik onayı kurallarını](https://github.com/rustdesk/rustdesk/discussions/17223) inceleyin.
- Uygulamanın çalışmasını etkileyen değişiklikleri, etkilenen her platformda gerçek cihazlarla uçtan uca test etmeyi planlayın. Bir hatayı düzeltiyorsanız önce aynı cihazlarda hatayı `master` dalında yeniden üretin, ardından düzeltmenin işe yaradığını doğrulayın. Derleme, birim testleri ve sürekli entegrasyon (CI) bu testlerin yerini tutmaz. [Gerçek cihazlarda test kurallarını](https://github.com/rustdesk/rustdesk/discussions/17225) inceleyin.
- PR'ınızı hazırlamadan önce [PR şablonunu](../.github/pull_request_template.md) okuyun. Şablonda test sonuçlarını nasıl belgeleyeceğiniz, arayüz değişiklikleri için gereken ekran görüntüleri veya videolar, yapay zekâ modelleriyle çapraz inceleme ve değişiklikten etkilenebilecek işlevler açıklanır. Yalnızca çeviri, belgelendirme veya CI değişikliği içeren PR'larda test, yapay zekâ ile çapraz inceleme ve regresyon bölümlerini atlayabilirsiniz.

## PR kontrol listesi

- Master dalından dallandırın ve gerekiyorsa pull isteğinizi göndermeden önce mevcut master dalına rebase yapın. Eğer master ile temiz bir şekilde birleşmezse, değişikliklerinizi rebase yapmanız istenebilir.

- Her bir commit mümkün olduğunca küçük olmalıdır, ancak her commit'in bağımsız olarak doğru olduğundan emin olun (örneğin, her commit derlenebilir ve testleri geçmelidir).

- Her commit'e `git commit -s` ile [Developer Certificate of Origin (DCO)](https://developercertificate.org) onayını ekleyin. Bu onay, sizin ve varsa işvereninizin [proje lisansının](../LICENCE) koşullarını kabul ettiğini gösterir.
- PR'ınız incelenmediyse veya belirli bir kişinin incelemesini istiyorsanız PR açıklamasında ya da bir yorumda ilgili kişiyi `@kullanıcıadı` ile etiketleyin. [E-posta](mailto:info@rustdesk.com) ile de inceleme isteyebilirsiniz.
- Düzelttiğiniz hatayı veya eklediğiniz özelliği kapsayan testler ekleyin.

Daha spesifik git talimatları için, [GitHub iş akışı 101](https://github.com/servo/servo/wiki/GitHub-workflow)'e bakınız.

## Davranış

https://github.com/rustdesk/rustdesk/blob/master/docs/CODE_OF_CONDUCT-TR.md

## İletişim

RustDesk katkı sağlayıcıları, [Discord](https://discord.gg/nDceKgxnkV) kanalını sık sık ziyaret ederler.
