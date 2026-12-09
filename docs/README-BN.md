<p align="center">
  <img src="../res/logo-header.svg" alt="RustDesk — আপনার রিমোট ডেস্কটপ"><br>
  <a href="#বিল্ড-করার-মূল-ধাপগুলো">বিল্ড</a> •
  <a href="#docker-ব্যবহার-করে-বিল্ড-করার-পদ্ধতি">Docker</a> •
  <a href="#ফাইলের-কাঠামো">ফাইলের কাঠামো</a> •
  <a href="#স্ক্রিনশট">স্ক্রিনশট</a><br>
  [<a href="README-UA.md">Українська</a>] | [<a href="README-CS.md">česky</a>] | [<a href="README-ZH.md">中文</a>] | [<a href="README-HU.md">Magyar</a>] | [<a href="README-ES.md">Español</a>] | [<a href="README-FA.md">فارسی</a>] | [<a href="README-FR.md">Français</a>] | [<a href="README-DE.md">Deutsch</a>] | [<a href="README-PL.md">Polski</a>] | [<a href="README-ID.md">Indonesian</a>] | [<a href="README-FI.md">Suomi</a>] | [<a href="README-ML.md">മലയാളം</a>] | [<a href="../README.md">English</a>] | [<a href="README-JP.md">日本語</a>] | [<a href="README-NL.md">Nederlands</a>] | [<a href="README-IT.md">Italiano</a>] | [<a href="README-RU.md">Русский</a>] | [<a href="README-PTPT.md">Português (Portugal)</a>] | [<a href="README-PTBR.md">Português (Brasil)</a>] | [<a href="README-EO.md">Esperanto</a>] | [<a href="README-KR.md">한국어</a>] | [<a href="README-AR.md">العربي</a>] | [<a href="README-VN.md">Tiếng Việt</a>] | [<a href="README-DA.md">Dansk</a>] | [<a href="README-GR.md">Ελληνικά</a>] | [<a href="README-TR.md">Türkçe</a>] | [<a href="README-NO.md">Norsk</a>] | [<a href="README-RO.md">Română</a>] | [<a href="README-KA.md">ქართული</a>]<br>
  <b>এই README, <a href="https://github.com/rustdesk/rustdesk/tree/master/src/lang">RustDesk-এর ইউজার ইন্টারফেস</a> এবং <a href="https://github.com/rustdesk/doc.rustdesk.com">ডকুমেন্টেশন</a> আপনার মাতৃভাষায় অনুবাদ করতে আমাদের সাহায্য করুন।</b>
</p>

> [!Caution]
> **অপব্যবহার সংক্রান্ত সতর্কীকরণ:** <br>
> RustDesk-এর ডেভেলপাররা এই সফটওয়্যারের কোনো অনৈতিক বা বেআইনি ব্যবহার অনুমোদন বা সমর্থন করেন না। অনুমতি ছাড়া অন্যের কম্পিউটারে প্রবেশ, নিয়ন্ত্রণ গ্রহণ কিংবা ব্যক্তিগত গোপনীয়তা লঙ্ঘন করা আমাদের নির্দেশিকার সম্পূর্ণ পরিপন্থী। এই অ্যাপ্লিকেশনের কোনো অপব্যবহারের জন্য এর নির্মাতারা দায়ী নন।


আমাদের সঙ্গে যোগাযোগ করুন: [Discord](https://discord.gg/nDceKgxnkV) | [Twitter](https://twitter.com/rustdesk) | [Reddit](https://www.reddit.com/r/rustdesk) | [YouTube](https://www.youtube.com/@rustdesk)

[![RustDesk Server Pro](https://img.shields.io/badge/RustDesk%20Server%20Pro-Advanced%20Features-blue)](https://rustdesk.com/pricing.html)

RustDesk হলো Rust প্রোগ্রামিং ভাষায় তৈরি একটি রিমোট ডেস্কটপ সফটওয়্যার। কোনো অতিরিক্ত কনফিগারেশন ছাড়াই এটি সরাসরি ব্যবহার করা যায়। আপনার তথ্যের সম্পূর্ণ নিয়ন্ত্রণ আপনার নিজের হাতেই থাকে, যা আপনাকে তথ্যের নিরাপত্তা বজায় রাখতে সাহায্য করে।

আপনি আমাদের Rendezvous ও Relay সার্ভার ব্যবহার করতে পারেন, [নিজের সার্ভার স্থাপন করতে পারেন](https://rustdesk.com/server) অথবা [নিজেই Rendezvous ও Relay সার্ভার তৈরি করতে পারেন](https://github.com/rustdesk/rustdesk-server-demo)।

![RustDesk-এর ইউজার ইন্টারফেস](https://user-images.githubusercontent.com/71636191/171661982-430285f0-2e12-4b1d-9957-4a58e375304d.png)

RustDesk-এ সবার অংশগ্রহণ একান্ত কাম্য। কীভাবে অংশগ্রহণ করবেন, তা জানতে [CONTRIBUTING.md](CONTRIBUTING.md) দেখুন।

[**সচরাচর জিজ্ঞাসিত প্রশ্ন (FAQ)**](https://github.com/rustdesk/rustdesk/wiki/FAQ)

[**বাইনারি ডাউনলোড (Binary Download)**](https://github.com/rustdesk/rustdesk/releases)

[**নাইটলি বিল্ড (Nightly Build)**](https://github.com/rustdesk/rustdesk/releases/tag/nightly)

[<img src="https://f-droid.org/badge/get-it-on.png"
    alt="F-Droid থেকে সংগ্রহ করুন"
    height="80">](https://f-droid.org/en/packages/com.carriez.flutter_hbb)
[<img src="https://flathub.org/api/badge?svg&locale=en"
    alt="Flathub থেকে সংগ্রহ করুন"
    height="80">](https://flathub.org/apps/com.rustdesk.RustDesk)

## প্রয়োজনীয় লাইব্রেরি ও টুলস (Dependencies)

ডেস্কটপ সংস্করণের গ্রাফিক্যাল ইউজার ইন্টারফেস (GUI) তৈরিতে Flutter অথবা Sciter ব্যবহৃত হয়। তবে Sciter এখন পুরোনো এবং এর ব্যবহার নিরুৎসাহিত করা হয়।

Sciter দিয়ে শুরু করা তুলনামূলক সহজ হওয়ায় এই নির্দেশিকায় শুধু Sciter ব্যবহার করে বিল্ড করার পদ্ধতি দেখানো হয়েছে।

Flutter সংস্করণ বিল্ড করার জন্য আমাদের [CI ওয়ার্কফ্লো](https://github.com/rustdesk/rustdesk/blob/master/.github/workflows/flutter-build.yml) দেখুন।

Sciter-এর ডায়নামিক লাইব্রেরি নিজে ডাউনলোড করুন।

[Windows](https://raw.githubusercontent.com/c-smile/sciter-sdk/master/bin.win/x64/sciter.dll) |
[Linux](https://raw.githubusercontent.com/c-smile/sciter-sdk/master/bin.lnx/x64/libsciter-gtk.so) |
[macOS](https://raw.githubusercontent.com/c-smile/sciter-sdk/master/bin.osx/libsciter.dylib)

## বিল্ড করার মূল ধাপগুলো

- Rust ডেভেলপমেন্ট পরিবেশ এবং C++ বিল্ড পরিবেশ প্রস্তুত করুন।

- [vcpkg](https://github.com/microsoft/vcpkg) ইনস্টল করুন এবং `VCPKG_ROOT` এনভায়রনমেন্ট ভেরিয়েবল সঠিকভাবে সেট করুন। আপনার অপারেটিং সিস্টেম অনুযায়ী প্রয়োজনীয় লাইব্রেরিগুলো ইনস্টল করুন।

  - Windows: vcpkg install libvpx:x64-windows-static libyuv:x64-windows-static opus:x64-windows-static aom:x64-windows-static
  - Linux/macOS: vcpkg install libvpx libyuv opus aom

- `cargo run` কমান্ড চালান।

## [বিল্ড](https://rustdesk.com/docs/en/dev/build/)

## Linux-এ বিল্ড করার পদ্ধতি

নিচের Linux ডিস্ট্রিবিউশনগুলোর জন্য নির্ধারিত কমান্ড ব্যবহার করে প্রয়োজনীয় প্যাকেজ ইনস্টল করুন।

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

### vcpkg ইনস্টল করুন

```sh
git clone https://github.com/microsoft/vcpkg
cd vcpkg
git checkout 2023.04.15
cd ..
vcpkg/bootstrap-vcpkg.sh
export VCPKG_ROOT=$HOME/vcpkg
vcpkg/vcpkg install libvpx libyuv opus aom
```

### libvpx-এর সমস্যা সমাধান (Fedora-এর জন্য)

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

### বিল্ড করুন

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

## Docker ব্যবহার করে বিল্ড করার পদ্ধতি

প্রথমে রিপোজিটরিটি ক্লোন করুন এবং Docker ইমেজ বিল্ড করুন।

```sh
git clone https://github.com/rustdesk/rustdesk
cd rustdesk
git submodule update --init --recursive
docker build -t "rustdesk-builder" .
```

এরপর যখনই অ্যাপ্লিকেশনটি বিল্ড করার প্রয়োজন হবে, নির্ধারিত Docker কমান্ডটি চালান।

```sh
docker run --rm -it -v $PWD:/home/user/rustdesk -v rustdesk-git-cache:/home/user/.cargo/git -v rustdesk-registry-cache:/home/user/.cargo/registry -e PUID="$(id -u)" -e PGID="$(id -g)" rustdesk-builder
```

প্রয়োজনীয় ডিপেন্ডেন্সিগুলো প্রথমবার ক্যাশে জমা না হওয়া পর্যন্ত বিল্ড করতে কিছুটা বেশি সময় লাগতে পারে। পরবর্তী বিল্ডগুলো তুলনামূলক দ্রুত হবে।

বিল্ড কমান্ডে অতিরিক্ত আর্গুমেন্ট দেওয়ার প্রয়োজন হলে কমান্ডের শেষে `<OPTIONAL-ARGS>` নির্ধারিত স্থানে সেগুলো যোগ করতে পারেন।

উদাহরণস্বরূপ, একটি অপ্টিমাইজ করা রিলিজ সংস্করণ বিল্ড করতে কমান্ডের শেষে `--release` যোগ করুন।

বিল্ড সম্পন্ন হলে তৈরি হওয়া এক্সিকিউটেবল ফাইলটি আপনার সিস্টেমের `target` ফোল্ডারে পাওয়া যাবে।

ডিবাগ সংস্করণ চালাতে:

```sh
target/debug/rustdesk
```

অথবা রিলিজ সংস্করণ চালাতে:

```sh
target/release/rustdesk
```

কমান্ডগুলো অবশ্যই RustDesk রিপোজিটরির মূল ডিরেক্টরি থেকে চালাতে হবে। অন্যথায় অ্যাপ্লিকেশনটি প্রয়োজনীয় রিসোর্স খুঁজে নাও পেতে পারে।

মনে রাখবেন, `install` অথবা `run`-এর মতো অন্যান্য Cargo সাবকমান্ড বর্তমানে এই পদ্ধতিতে সমর্থিত নয়। কারণ সেগুলো আপনার হোস্ট সিস্টেমের পরিবর্তে Docker কন্টেইনারের ভেতরে প্রোগ্রামটি ইনস্টল বা চালাবে।

## ফাইলের কাঠামো

- **[libs/hbb_common](https://github.com/rustdesk/hbb_common)**: কনফিগারেশন, TCP/UDP র‍্যাপার এবং সার্ভারের সঙ্গে যৌথভাবে ব্যবহৃত অন্যান্য ইউটিলিটি ফাংশন।
- **[libs/base](https://github.com/rustdesk/rustdesk/tree/master/libs/base)**: Protocol Buffers (Protobuf), ফাইল স্থানান্তরের জন্য ফাইল সিস্টেম ফাংশন, কিবোর্ড এবং প্ল্যাটফর্ম-সংক্রান্ত কোড, যা শুধু এই অ্যাপ্লিকেশনে ব্যবহৃত হয়।
- **[libs/scrap](https://github.com/rustdesk/rustdesk/tree/master/libs/scrap)**: স্ক্রিন ক্যাপচার এবং ভিডিও কোডেক।
- **[libs/enigo](https://github.com/rustdesk/rustdesk/tree/master/libs/enigo)**: অপারেটিং সিস্টেম অনুযায়ী কিবোর্ড ও মাউস নিয়ন্ত্রণ।
- **[libs/clipboard](https://github.com/rustdesk/rustdesk/tree/master/libs/clipboard)**: Windows, Linux এবং macOS-এ ফাইল কপি ও পেস্ট করার ব্যবস্থা।
- **[src/ui](https://github.com/rustdesk/rustdesk/tree/master/src/ui)**: পুরোনো Sciter ইউজার ইন্টারফেস, যার ব্যবহার বর্তমানে নিরুৎসাহিত করা হয়।
- **[src/server](https://github.com/rustdesk/rustdesk/tree/master/src/server)**: অডিও, ক্লিপবোর্ড, ইনপুট, ভিডিও পরিষেবা এবং নেটওয়ার্ক সংযোগ।
- **[src/client.rs](https://github.com/rustdesk/rustdesk/tree/master/src/client.rs)**: পিয়ার সংযোগ স্থাপন শুরু করে।
- **[src/rendezvous_mediator.rs](https://github.com/rustdesk/rustdesk/tree/master/src/rendezvous_mediator.rs)**: [rustdesk-server](https://github.com/rustdesk/rustdesk-server)-এর সঙ্গে যোগাযোগ করে এবং সরাসরি TCP Hole Punching অথবা Relay সংযোগের জন্য অপেক্ষা করে।
- **[src/platform](https://github.com/rustdesk/rustdesk/tree/master/src/platform)**: বিভিন্ন প্ল্যাটফর্মের জন্য নির্দিষ্ট কোড।
- **[flutter](https://github.com/rustdesk/rustdesk/tree/master/flutter)**: ডেস্কটপ ও মোবাইল অ্যাপ্লিকেশনের Flutter কোড।

## স্ক্রিনশট

![সংযোগ ব্যবস্থাপক (Connection Manager)](https://github.com/rustdesk/rustdesk/assets/28412477/db82d4e7-c4bc-4823-8e6f-6af7eadf7651)

![Windows কম্পিউটারের সঙ্গে সংযুক্ত অবস্থায়](https://github.com/rustdesk/rustdesk/assets/28412477/9baa91e9-3362-4d06-aa1a-7518edcbd7ea)

![ফাইল স্থানান্তর (File Transfer)](https://github.com/rustdesk/rustdesk/assets/28412477/39511ad3-aa9a-4f8c-8947-1cce286a46ad)

![TCP টানেলিং (TCP Tunneling)](https://github.com/rustdesk/rustdesk/assets/28412477/78e8708f-e87e-4570-8373-1360033ea6c5)

