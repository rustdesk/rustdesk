<p align="center">
  <img src="../res/logo-header.svg" alt="RustDesk - आपका रिमोट डेस्कटॉप"><br>
  <a href="#बिल्ड-करने-के-कच्चे-चरण">बिल्ड</a> •
  <a href="#डॉकर-का-उपयोग-करके-बिल्ड-कैसे-करें">Docker</a> •
  <a href="#फ़ाइल-संरचना">संरचना</a> •
  <a href="#स्क्रीनशॉट">स्क्रीनशॉट</a><br>
  [<a href="../README.md">English</a>] | [<a href="README-UA.md">Українська</a>] | [<a href="README-CS.md">česky</a>] | [<a href="README-ZH.md">中文</a>] | [<a href="README-HU.md">Magyar</a>] | [<a href="README-ES.md">Español</a>] | [<a href="README-FA.md">فارسی</a>] | [<a href="README-FR.md">Français</a>] | [<a href="README-DE.md">Deutsch</a>] | [<a href="README-PL.md">Polski</a>] | [<a href="README-ID.md">Indonesian</a>] | [<a href="README-FI.md">Suomi</a>] | [<a href="README-ML.md">മലയാളം</a>] | [<a href="README-BN.md">বাংলা</a>] | [<a href="README-JP.md">日本語</a>] | [<a href="README-NL.md">Nederlands</a>] | [<a href="README-IT.md">Italiano</a>] | [<a href="README-RU.md">Русский</a>] | [<a href="README-PTPT.md">Português (Portugal)</a>] | [<a href="README-PTBR.md">Português (Brasil)</a>] | [<a href="README-EO.md">Esperanto</a>] | [<a href="README-KR.md">한국어</a>] | [<a href="README-AR.md">العربي</a>] | [<a href="README-VN.md">Tiếng Việt</a>] | [<a href="README-DA.md">Dansk</a>] | [<a href="README-GR.md">Ελληνικά</a>] | [<a href="README-TR.md">Türkçe</a>] | [<a href="README-NO.md">Norsk</a>] | [<a href="README-RO.md">Română</a>] | [<a href="README-KA.md">ქართული</a>] | [<a href="README-UR.md">اردو</a>]<br>
  <b>हमें इस README, <a href="https://github.com/rustdesk/rustdesk/tree/master/src/lang">RustDesk UI</a> और <a href="https://github.com/rustdesk/doc.rustdesk.com">RustDesk डॉक</a> को आपकी मातृभाषा में अनुवाद करने में आपकी मदद चाहिए</b>
</p>

> [!Caution]
> **दुरुपयोग चेतावनी:** <br>
> RustDesk के डेवलपर्स इस सॉफ़्टवेयर के किसी भी अनैतिक या अवैध उपयोग का समर्थन या प्रोत्साहन नहीं करते हैं। अनुमति के बिना किसी और के कंप्यूटर में प्रवेश, नियंत्रण या निजता का उल्लंघन करना हमारे दिशानिर्देशों के पूरी तरह विरुद्ध है। इस एप्लिकेशन के किसी भी दुरुपयोग के लिए इसके निर्माता ज़िम्मेदार नहीं हैं।



 [Discord](https://discord.gg/nDceKgxnkV) | [Twitter](https://twitter.com/rustdesk) | [Reddit](https://www.reddit.com/r/rustdesk) | [YouTube](https://www.youtube.com/@rustdesk)

[![RustDesk Server Pro](https://img.shields.io/badge/RustDesk%20Server%20Pro-Advanced%20Features-blue)](https://rustdesk.com/pricing.html)

फिर एक और रिमोट डेस्कटॉप समाधान, रस्ट में लिखा गया। बिना किसी कॉन्फ़िगरेशन के बॉक्स से बाहर काम करता है। आपके डेटा पर आपका पूरा नियंत्रण है, सुरक्षा के बारे में कोई चिंता नहीं है। आप हमारे रेंडेज़वस/रिले सर्वर का उपयोग कर सकते हैं, [अपना सर्वर सेट करें](https://rustdesk.com/server), या [अपना रेंडेज़वस/रिले सर्वर लिखें](https://github.com/rustdesk/rustdesk-server-demo)।

![image](https://user-images.githubusercontent.com/71636191/171661982-430285f0-2e12-4b1d-9957-4a58e375304d.png)

RustDesk सभी का योगदान स्वागत करता है। प्रारंभ करने में सहायता के लिए [CONTRIBUTING-HI.md](CONTRIBUTING-HI.md) देखें।

[**सामान्य प्रश्न (FAQ)**](https://github.com/rustdesk/rustdesk/wiki/FAQ)

[**बाइनरी डाउनलोड**](https://github.com/rustdesk/rustdesk/releases)

[**नाइटली बिल्ड**](https://github.com/rustdesk/rustdesk/releases/tag/nightly)

[<img src="https://f-droid.org/badge/get-it-on.png"
    alt="F-Droid से प्राप्त करें"
    height="80">](https://f-droid.org/en/packages/com.carriez.flutter_hbb)
[<img src="https://flathub.org/api/badge?svg&locale=en"
    alt="Flathub से प्राप्त करें"
    height="80">](https://flathub.org/apps/com.rustdesk.RustDesk)

## निर्भरताएँ

डेस्कटॉप संस्करण GUI के लिए फ़्लटर या स्किटर (अप्रचलित) का उपयोग करते हैं। यह ट्यूटोरियल केवल स्किटर के लिए है, क्योंकि इसे शुरू करना आसान और अधिक अनुकूल है। फ़्लटर संस्करण बनाने के लिए हमारी [CI](https://github.com/rustdesk/rustdesk/blob/master/.github/workflows/flutter-build.yml) देखें।

कृपया स्किटर डायनामिक लाइब्रेरी स्वयं डाउनलोड करें।

[Windows](https://raw.githubusercontent.com/c-smile/sciter-sdk/master/bin.win/x64/sciter.dll) |
[Linux](https://raw.githubusercontent.com/c-smile/sciter-sdk/master/bin.lnx/x64/libsciter-gtk.so) |
[macOS](https://raw.githubusercontent.com/c-smile/sciter-sdk/master/bin.osx/libsciter.dylib)

## बिल्ड करने के कच्चे चरण

- अपना रस्ट डेवलपमेंट एनवी और सी++ बिल्ड एनवी तैयार करें

- [vcpkg](https://github.com/microsoft/vcpkg) इंस्टॉल करें, और `VCPKG_ROOT` एनवी चर सही तरीके से सेट करें

  - विंडोज़: vcpkg install libvpx:x64-windows-static libyuv:x64-windows-static opus:x64-windows-static aom:x64-windows-static
  - लिनक्स/मैकओएस: vcpkg install libvpx libyuv opus aom

- `cargo run` कमांड चलाएं

## [बिल्ड](https://rustdesk.com/docs/en/dev/build/)

## लिनक्स पर बिल्ड कैसे करें

### उबंटू 18 (डेबियन 10)

```sh
sudo apt install -y zip g++ gcc git curl wget nasm yasm libgtk-3-dev clang libxcb-randr0-dev libxdo-dev \
        libxfixes-dev libxcb-shape0-dev libxcb-xfixes0-dev libasound2-dev libpulse-dev cmake make \
        libclang-dev ninja-build libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev
```

### ओपनएसयूएसई टम्बलवीड

```sh
sudo zypper install gcc-c++ git curl wget nasm yasm gcc gtk3-devel clang libxcb-devel libXfixes-devel cmake alsa-lib-devel gstreamer-devel gstreamer-plugins-base-devel xdotool-devel
```

### फ़ेडोरा 28 (सेंटोस 8)

```sh
sudo yum -y install gcc-c++ git curl wget nasm yasm gcc gtk3-devel clang libxcb-devel libxdo-devel libXfixes-devel pulseaudio-libs-devel cmake alsa-lib-devel gstreamer1-devel gstreamer1-plugins-base-devel
```

### आर्च (मंजरो)

```sh
sudo pacman -Syu --needed unzip git cmake gcc curl wget yasm nasm zip make pkg-config clang gtk3 xdotool libxcb libxfixes alsa-lib pipewire
```

### वीसीपीकेजी इंस्टॉल करें

```sh
git clone https://github.com/microsoft/vcpkg
cd vcpkg
git checkout 2023.04.15
cd ..
vcpkg/bootstrap-vcpkg.sh
export VCPKG_ROOT=$HOME/vcpkg
vcpkg/vcpkg install libvpx libyuv opus aom
```

### फेडोरा के लिए लिबवीपीएक्स की समस्या का समाधान

```sh
cd vcpkg/buildtrees/libvpx/src
cd *
./configure
sed -i 's/CFLAGS+=-I/CFLAGS+=-fPIC -I/g' Makefile
sed -i 's/CXXFLAGS+=-I/CXXFLAGS+=-fPIC -I/g' Makefile
make
cp libvpx.a $HOME/vcpkg/installed/x64-linux/lib/
cd
```

### बिल्ड करें

```sh
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
source $HOME/.cargo/env
git clone --recurse-submodules https://github.com/rustdesk/rustdesk
cd rustdesk
mkdir -p target/debug
wget https://raw.githubusercontent.com/c-smile/sciter-sdk/master/bin.lnx/x64/libsciter-gtk.so
mv libsciter-gtk.so target/debug
VCPKG_ROOT=$HOME/vcpkg cargo run
```

## डॉकर का उपयोग करके बिल्ड कैसे करें

शुरुआत में रिपॉजिटरी को क्लोन करें और डॉकर कंटेनर बनाएं:

```sh
git clone https://github.com/rustdesk/rustdesk
cd rustdesk
git submodule update --init --recursive
docker build -t "rustdesk-builder" .
```

फिर, जब भी आपको बिल्ड करने की आवश्यकता हो, निम्नलिखित कमांड चलाएं:

```sh
docker run --rm -it -v $PWD:/home/user/rustdesk -v rustdesk-git-cache:/home/user/.cargo/git -v rustdesk-registry-cache:/home/user/.cargo/registry -e PUID="$(id -u)" -e PGID="$(id -g)" rustdesk-builder
```

ध्यान दें कि पहला बिल्ड निर्भरताओं के कैश होने से पहले अधिक समय ले सकता है, बाद के बिल्ड तेज़ होंगे। इसके अतिरिक्त, यदि आप बिल्ड कमांड को अलग तर्क निर्दिष्ट करने की आवश्यकता है, तो आप `<OPTIONAL-ARGS>` स्थिति में अंत में ऐसा कर सकते हैं। उदाहरण के लिए, यदि आप एक अनुकूलित रिलीज़ संस्करण बनाना चाहते हैं, तो आप उपरोक्त कमांड के बाद `--release` चला सकते हैं। परिणामी निष्पादन योग्य आपकी प्रणाली पर लक्ष्य फ़ोल्डर में उपलब्ध होगा, और इसे चला सकते हैं:

```sh
target/debug/rustdesk
```

या, यदि आप एक रिलीज़ निष्पादन योग्य चला रहे हैं:

```sh
target/release/rustdesk
```

कृपया सुनिश्चित करें कि आप इन कमांडों को रस्टडस्क रिपॉजिटरी की मूल निर्देशिका से चलाएं, अन्यथा एप्लिकेशन को आवश्यक संसाधन नहीं मिल सकते हैं। साथ ही ध्यान दें कि अन्य कार्गो उपकमांड जैसे `install` या `run` वर्तमान में इस विधि के माध्यम से समर्थित नहीं हैं क्योंकि वे कार्यक्रम को होस्ट के बजाय कंटेनर के अंदर इंस्टॉल या चलाएंगे।

## फ़ाइल संरचना

- **[libs/hbb_common](https://github.com/rustdesk/hbb_common)**: कॉन्फिग, टीसीपी/यूडीपी रैपर, और सर्वर के साथ साझा किए गए कुछ अन्य उपयोगिता कार्य
- **[libs/base](https://github.com/rustdesk/rustdesk/tree/master/libs/base)**: प्रोटोबफ, फ़ाइल स्थानांतरण के लिए एफ़एस कार्य, केवल इस ऐप द्वारा उपयोग किया जाने वाला कीबोर्ड और प्लेटफ़ॉर्म कोड
- **[libs/scrap](https://github.com/rustdesk/rustdesk/tree/master/libs/scrap)**: स्क्रीन कैप्चर और वीडियो कोडेक
- **[libs/enigo](https://github.com/rustdesk/rustdesk/tree/master/libs/enigo)**: प्लेटफ़ॉर्म-विशिष्ट कीबोर्ड/माउस नियंत्रण
- **[libs/clipboard](https://github.com/rustdesk/rustdesk/tree/master/libs/clipboard)**: विंडोज़, लिनक्स, मैकओएस के लिए फ़ाइल कॉपी और पेस्ट कार्यान्वयन
- **[src/ui](https://github.com/rustdesk/rustdesk/tree/master/src/ui)**: अप्रचलित स्किटर यूआई
- **[src/server](https://github.com/rustdesk/rustdesk/tree/master/src/server)**: ऑडियो/क्लिपबोर्ड/इनपुट/वीडियो सेवाएँ, और नेटवर्क कनेक्शन
- **[src/client.rs](https://github.com/rustdesk/rustdesk/tree/master/src/client.rs)**: एक पीयर कनेक्शन शुरू करें
- **[src/rendezvous_mediator.rs](https://github.com/rustdesk/rustdesk/tree/master/src/rendezvous_mediator.rs)**: [RustDesk सर्वर](https://github.com/rustdesk/rustdesk-server) के साथ संवाद करें, रिमोट डायरेक्ट (टीसीपी होल पंचिंग) या रिले कनेक्शन की प्रतीक्षा करें
- **[src/platform](https://github.com/rustdesk/rustdesk/tree/master/src/platform)**: प्लेटफ़ॉर्म-विशिष्ट कोड
- **[flutter](https://github.com/rustdesk/rustdesk/tree/master/flutter)**: डेस्कटॉप और मोबाइल के लिए फ़्लटर कोड

## स्क्रीनशॉट

![कनेक्शन प्रबंधक](https://github.com/rustdesk/rustdesk/assets/28412477/db82d4e7-c4bc-4823-8e6f-6af7eadf7651)

![विंडोज़ पीसी से जुड़ा](https://github.com/rustdesk/rustdesk/assets/28412477/9baa91e9-3362-4d06-aa1a-7518edcbd7ea)

![फ़ाइल स्थानांतरण](https://github.com/rustdesk/rustdesk/assets/28412477/39511ad3-aa9a-4f8c-8947-1cce286a46ad)

![टीसीपी टनलिंग](https://github.com/rustdesk/rustdesk/assets/28412477/78e8708f-e87e-4570-8373-1360033ea6c5)
