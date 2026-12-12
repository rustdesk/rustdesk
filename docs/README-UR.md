<p align="center">
  <img src="../res/logo-header.svg" alt="RustDesk - Your remote desktop"><br>
  <a href="#بلڈ-کے-بنیادی-مراحل">بلڈ</a> •
  <a href="#docker-سے-بلڈ-بنانے-کا-طریقہ">Docker</a> •
  <a href="#فائلوں-کی-ساخت">فائلوں کی ساخت</a> •
  <a href="#اسکرین-شاٹس">اسکرین شاٹس</a><br>
  [<a href="../README.md">English</a>] | [<a href="README-UA.md">Українська</a>] | [<a href="README-CS.md">česky</a>] | [<a href="README-ZH.md">中文</a>] | [<a href="README-HU.md">Magyar</a>] | [<a href="README-ES.md">Español</a>] | [<a href="README-FA.md">فارسی</a>] | [<a href="README-FR.md">Français</a>] | [<a href="README-DE.md">Deutsch</a>] | [<a href="README-PL.md">Polski</a>] | [<a href="README-ID.md">Indonesian</a>] | [<a href="README-FI.md">Suomi</a>] | [<a href="README-ML.md">മലയാളം</a>] | [<a href="README-BN.md">বাংলা</a>] | [<a href="README-JP.md">日本語</a>] | [<a href="README-NL.md">Nederlands</a>] | [<a href="README-IT.md">Italiano</a>] | [<a href="README-RU.md">Русский</a>] | [<a href="README-PTPT.md">Português (Portugal)</a>] | [<a href="README-PTBR.md">Português (Brasil)</a>] | [<a href="README-EO.md">Esperanto</a>] | [<a href="README-KR.md">한국어</a>] | [<a href="README-AR.md">العربي</a>] | [<a href="README-VN.md">Tiếng Việt</a>] | [<a href="README-DA.md">Dansk</a>] | [<a href="README-GR.md">Ελληνικά</a>] | [<a href="README-TR.md">Türkçe</a>] | [<a href="README-NO.md">Norsk</a>] | [<a href="README-RO.md">Română</a>] | [<a href="README-KA.md">ქართული</a>] | [<a href="README-HI.md">हिन्दी</a>] | [<a href="README-UR.md">اردو</a>]<br>
  <b>اس README، <a href="https://github.com/rustdesk/rustdesk/tree/master/src/lang">RustDesk کے انٹرفیس</a> اور <a href="https://github.com/rustdesk/doc.rustdesk.com">RustDesk کی دستاویزات</a> کا اپنی مادری زبان میں ترجمہ کرنے میں ہماری مدد کریں۔</b>
</p>

> [!Caution]
> **غلط استعمال سے متعلق تنبیہ:** <br>
> RustDesk بنانے والے اس سافٹ ویئر کے کسی بھی غیر اخلاقی یا غیر قانونی استعمال کی اجازت یا حمایت نہیں کرتے۔ بلا اجازت رسائی یا کنٹرول حاصل کرنا، یا کسی کی رازداری کی خلاف ورزی کرنا، ہماری ہدایات کے سخت خلاف ہے۔ ایپلیکیشن کے کسی بھی غلط استعمال کے ذمہ دار اس کے مصنفین نہیں ہیں۔


ہم سے رابطہ کریں: [Discord](https://discord.gg/nDceKgxnkV) | [Twitter](https://twitter.com/rustdesk) | [Reddit](https://www.reddit.com/r/rustdesk) | [YouTube](https://www.youtube.com/@rustdesk)

[![RustDesk Server Pro](https://img.shields.io/badge/RustDesk%20Server%20Pro-Advanced%20Features-blue)](https://rustdesk.com/pricing.html)

RustDesk، Rust میں لکھا گیا ریموٹ ڈیسک ٹاپ سافٹ ویئر ہے۔ یہ کسی اضافی ترتیب کے بغیر فوراً کام کرتا ہے۔ اپنے ڈیٹا پر آپ کا مکمل اختیار رہتا ہے اور اس کی سلامتی کے بارے میں فکرمند ہونے کی ضرورت نہیں رہتی۔ آپ رابطہ قائم کرنے اور ٹریفک آگے پہنچانے کے لیے ہمارا rendezvous/relay سرور استعمال کر سکتے ہیں، [اپنا سرور چلا سکتے ہیں](https://rustdesk.com/server)، یا [اپنا rendezvous/relay سرور لکھ سکتے ہیں](https://github.com/rustdesk/rustdesk-server-demo)۔

![image](https://user-images.githubusercontent.com/71636191/171661982-430285f0-2e12-4b1d-9957-4a58e375304d.png)

RustDesk ہر ایک کی شراکت کا خیرمقدم کرتا ہے۔ آغاز میں مدد کے لیے [CONTRIBUTING-UR.md](CONTRIBUTING-UR.md) دیکھیں۔

[**اکثر پوچھے جانے والے سوالات**](https://github.com/rustdesk/rustdesk/wiki/FAQ)

[**تیار بائنری ڈاؤن لوڈ کریں**](https://github.com/rustdesk/rustdesk/releases)

[**نائٹلی بلڈ**](https://github.com/rustdesk/rustdesk/releases/tag/nightly)

[<img src="https://f-droid.org/badge/get-it-on.png"
    alt="Get it on F-Droid"
    height="80">](https://f-droid.org/en/packages/com.carriez.flutter_hbb)
[<img src="https://flathub.org/api/badge?svg&locale=en"
    alt="Get it on Flathub"
    height="80">](https://flathub.org/apps/com.rustdesk.RustDesk)

## درکار پیکیجز

ڈیسک ٹاپ ورژن گرافیکل انٹرفیس کے لیے Flutter یا Sciter استعمال کرتے ہیں۔ Sciter کا استعمال متروک ہو چکا ہے، مگر یہاں صرف اسی کا طریقہ دیا گیا ہے کیونکہ اس سے آغاز کرنا آسان ہے۔ Flutter ورژن بنانے کے لیے ہمارا [CI ورک فلو](https://github.com/rustdesk/rustdesk/blob/master/.github/workflows/flutter-build.yml) دیکھیں۔

Sciter کی ڈائنامک لائبریری خود ڈاؤن لوڈ کریں۔

[Windows](https://raw.githubusercontent.com/c-smile/sciter-sdk/master/bin.win/x64/sciter.dll) |
[Linux](https://raw.githubusercontent.com/c-smile/sciter-sdk/master/bin.lnx/x64/libsciter-gtk.so) |
[macOS](https://raw.githubusercontent.com/c-smile/sciter-sdk/master/bin.osx/libsciter.dylib)

## بلڈ کے بنیادی مراحل

- Rust کا ڈیولپمنٹ ماحول اور C++ کا بلڈ ماحول تیار کریں۔

- [vcpkg](https://github.com/microsoft/vcpkg) انسٹال کریں اور ماحولیاتی متغیر `VCPKG_ROOT` کی درست قدر مقرر کریں۔

  - Windows: vcpkg install libvpx:x64-windows-static libyuv:x64-windows-static opus:x64-windows-static aom:x64-windows-static
  - Linux/macOS: vcpkg install libvpx libyuv opus aom

- `cargo run` چلائیں۔

## [بلڈ کی ہدایات](https://rustdesk.com/docs/en/dev/build/)

## Linux پر بلڈ بنانے کا طریقہ

### Ubuntu 18 (Debian 10)

```sh
sudo apt install -y zip g++ gcc git curl wget nasm yasm libgtk-3-dev clang libxcb-randr0-dev libxdo-dev \
        libxfixes-dev libxcb-shape0-dev libxcb-xfixes0-dev libasound2-dev libpulse-dev cmake make \
        libclang-dev ninja-build libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev
```

### openSUSE Tumbleweed

```sh
sudo zypper install gcc-c++ git curl wget nasm yasm gcc gtk3-devel clang libxcb-devel libXfixes-devel cmake alsa-lib-devel gstreamer-devel gstreamer-plugins-base-devel xdotool-devel
```

### Fedora 28 (CentOS 8)

```sh
sudo yum -y install gcc-c++ git curl wget nasm yasm gcc gtk3-devel clang libxcb-devel libxdo-devel libXfixes-devel pulseaudio-libs-devel cmake alsa-lib-devel gstreamer1-devel gstreamer1-plugins-base-devel
```

### Arch (Manjaro)

```sh
sudo pacman -Syu --needed unzip git cmake gcc curl wget yasm nasm zip make pkg-config clang gtk3 xdotool libxcb libxfixes alsa-lib pipewire
```

### vcpkg انسٹال کریں

```sh
git clone https://github.com/microsoft/vcpkg
cd vcpkg
git checkout 2023.04.15
cd ..
vcpkg/bootstrap-vcpkg.sh
export VCPKG_ROOT=$HOME/vcpkg
vcpkg/vcpkg install libvpx libyuv opus aom
```

### Fedora کے لیے libvpx کی اصلاح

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

### بلڈ بنائیں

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

## Docker سے بلڈ بنانے کا طریقہ

پہلے ریپوزٹری کلون کریں اور Docker کنٹینر کا بلڈ بنائیں:

```sh
git clone https://github.com/rustdesk/rustdesk
cd rustdesk
git submodule update --init --recursive
docker build -t "rustdesk-builder" .
```

اس کے بعد ہر بار ایپلیکیشن کا بلڈ بنانے کے لیے یہ کمانڈ چلائیں:

```sh
docker run --rm -it -v $PWD:/home/user/rustdesk -v rustdesk-git-cache:/home/user/.cargo/git -v rustdesk-registry-cache:/home/user/.cargo/registry -e PUID="$(id -u)" -e PGID="$(id -g)" rustdesk-builder
```

پہلی بار بلڈ بنانے میں زیادہ وقت لگ سکتا ہے، کیونکہ اس دوران درکار پیکیجز کیش میں محفوظ ہوتے ہیں۔ بعد کے بلڈ تیز ہوں گے۔ اگر آپ بلڈ کمانڈ کو اضافی آرگومنٹس دینا چاہیں تو انہیں کمانڈ کے آخر میں `<OPTIONAL-ARGS>` کی جگہ لکھیں۔ مثلاً بہتر کارکردگی کے لیے ریلیز بلڈ بنانا ہو تو اوپر دی گئی کمانڈ کے آخر میں `--release` لگائیں۔ تیار شدہ قابلِ اجرا فائل آپ کے سسٹم کی target ڈائریکٹری میں ہو گی۔ اسے یوں چلائیں:

```sh
target/debug/rustdesk
```

اگر آپ ریلیز کی قابلِ اجرا فائل چلانا چاہتے ہیں تو یہ کمانڈ استعمال کریں:

```sh
target/release/rustdesk
```

یہ کمانڈز RustDesk ریپوزٹری کی بنیادی ڈائریکٹری سے چلائیں، ورنہ ایپلیکیشن کو مطلوبہ وسائل نہیں مل پائیں گے۔ اس طریقے میں فی الحال Cargo کی دیگر ذیلی کمانڈز، مثلاً `install` یا `run`، معاونت یافتہ نہیں ہیں کیونکہ وہ پروگرام کو میزبان سسٹم کے بجائے کنٹینر کے اندر انسٹال یا چلا دیں گی۔

## فائلوں کی ساخت

- **[libs/hbb_common](https://github.com/rustdesk/hbb_common)**: کنفیگریشن، TCP/UDP ریپر اور چند دیگر معاون فنکشنز جو سرور کے ساتھ مشترک ہیں
- **[libs/base](https://github.com/rustdesk/rustdesk/tree/master/libs/base)**: protobuf، فائلوں کی منتقلی کے لیے فائل سسٹم کے فنکشنز، اور کی بورڈ اور پلیٹ فارم کا کوڈ جو صرف یہ ایپ استعمال کرتی ہے
- **[libs/scrap](https://github.com/rustdesk/rustdesk/tree/master/libs/scrap)**: اسکرین کیپچر اور ویڈیو کوڈیکس
- **[libs/enigo](https://github.com/rustdesk/rustdesk/tree/master/libs/enigo)**: ہر پلیٹ فارم پر کی بورڈ اور ماؤس کو کنٹرول کرنے کا کوڈ
- **[libs/clipboard](https://github.com/rustdesk/rustdesk/tree/master/libs/clipboard)**: Windows، Linux اور macOS میں فائلیں کاپی اور پیسٹ کرنے کا کوڈ
- **[src/ui](https://github.com/rustdesk/rustdesk/tree/master/src/ui)**: Sciter کا پرانا، متروک انٹرفیس
- **[src/server](https://github.com/rustdesk/rustdesk/tree/master/src/server)**: آڈیو، کلپ بورڈ، اِن پٹ اور ویڈیو کی خدمات، نیز نیٹ ورک کنکشنز
- **[src/client.rs](https://github.com/rustdesk/rustdesk/tree/master/src/client.rs)**: دوسرے کمپیوٹر سے کنکشن شروع کرتا ہے
- **[src/rendezvous_mediator.rs](https://github.com/rustdesk/rustdesk/tree/master/src/rendezvous_mediator.rs)**: [rustdesk-server](https://github.com/rustdesk/rustdesk-server) سے رابطہ کرتا ہے اور براہِ راست ریموٹ کنکشن (TCP hole punching) یا ریلے کے ذریعے کنکشن کا انتظار کرتا ہے
- **[src/platform](https://github.com/rustdesk/rustdesk/tree/master/src/platform)**: ہر پلیٹ فارم کے لیے مخصوص کوڈ
- **[flutter](https://github.com/rustdesk/rustdesk/tree/master/flutter)**: ڈیسک ٹاپ اور موبائل کے لیے Flutter کوڈ

## اسکرین شاٹس

![Connection Manager](https://github.com/rustdesk/rustdesk/assets/28412477/db82d4e7-c4bc-4823-8e6f-6af7eadf7651)

![Connected to a Windows PC](https://github.com/rustdesk/rustdesk/assets/28412477/9baa91e9-3362-4d06-aa1a-7518edcbd7ea)

![File Transfer](https://github.com/rustdesk/rustdesk/assets/28412477/39511ad3-aa9a-4f8c-8947-1cce286a46ad)

![TCP Tunneling](https://github.com/rustdesk/rustdesk/assets/28412477/78e8708f-e87e-4570-8373-1360033ea6c5)

