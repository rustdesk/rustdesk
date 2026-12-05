#!/bin/bash
# Installation de RustDesk multi-curseurs (cabinet PYTHAGORE) sur Mac.
# Usage, dans le Terminal :
#   curl -fsSL https://raw.githubusercontent.com/PYTHAGORE-GE/rustdesk/multi-curseurs/pythagore/installer-mac.sh | bash

set -e
REPO="PYTHAGORE-GE/rustdesk"
TAG="nightly"
APP="/Applications/RustDesk.app"
BUNDLE="com.carriez.rustdesk"

echo ""
echo "=== Installation RustDesk multi-curseurs (PYTHAGORE) ==="
echo ""

# Mot de passe administrateur demande une seule fois
sudo -v < /dev/tty

# 1. Choisir le bon installateur (natif puce Apple s'il existe, sinon Intel)
ASSETS=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/tags/$TAG" | grep -o '"browser_download_url": *"[^"]*\.dmg"' | sed 's/.*"\(https[^"]*\)"/\1/')
URL=""
if [ "$(uname -m)" = "arm64" ]; then
  URL=$(echo "$ASSETS" | grep aarch64 | head -1 || true)
fi
[ -z "$URL" ] && URL=$(echo "$ASSETS" | grep x86_64 | head -1 || true)
if [ -z "$URL" ]; then
  echo "ERREUR : aucun installateur .dmg trouve sur https://github.com/$REPO/releases/tag/$TAG"
  exit 1
fi
echo "-> Telechargement : $(basename "$URL")"
TMP=$(mktemp -d)
curl -fL --progress-bar "$URL" -o "$TMP/rustdesk.dmg"

# 2. Rosetta si besoin (version Intel sur Mac puce Apple)
if [ "$(uname -m)" = "arm64" ] && echo "$URL" | grep -q x86_64; then
  if ! /usr/bin/pgrep -q oahd; then
    echo "-> Installation de Rosetta"
    sudo softwareupdate --install-rosetta --agree-to-license
  fi
fi

# 3. Arreter et remplacer l'ancienne version
echo "-> Arret de RustDesk s'il tourne"
sudo pkill -f RustDesk 2>/dev/null || true
sleep 1
echo "-> Copie dans Applications"
MOUNT=$(hdiutil attach -nobrowse "$TMP/rustdesk.dmg" | grep -o '/Volumes/.*' | head -1)
sudo rm -rf "$APP"
sudo cp -R "$MOUNT/RustDesk.app" /Applications/
hdiutil detach "$MOUNT" -quiet
rm -rf "$TMP"

# 4. Deblocage et signature locale
echo "-> Deblocage et signature locale"
sudo xattr -cr "$APP"
sudo codesign --force --deep --sign - "$APP"

# 5. Remise a zero des autorisations (elles dependent de la signature)
echo "-> Remise a zero des autorisations ecran et accessibilite"
tccutil reset ScreenCapture "$BUNDLE" >/dev/null 2>&1 || true
tccutil reset Accessibility "$BUNDLE" >/dev/null 2>&1 || true

# 6. Lancement
open "$APP"

echo ""
echo "Termine. Il reste a faire a la main :"
echo " 1. Reglages Systeme > Confidentialite et securite > Enregistrement de l'ecran : activer RustDesk"
echo " 2. Meme endroit > Accessibilite : activer RustDesk"
echo " 3. Quitter RustDesk (icone en haut de l'ecran > Quitter) puis le relancer"
echo " 4. Dans les parametres de RustDesk, desactiver la mise a jour automatique"
echo ""
