source $HOME/w/src/lib/common.sh
# Crash repair for unloaded effects: does org.kde.KWin.reconfigure load the configured effects again?
E='qdbus6 org.kde.KWin /Effects org.kde.kwin.Effects'
st() { echo "-- $1: $(shot kde-r-$1 | sed 's/.*mean=//')"; }
state() { for fx in overview windowview tileseditor; do echo -n "$fx=$(sess "$E.isEffectLoaded $fx") "; done; echo; }
echo "before: $(state)"; st before
for fx in overview windowview tileseditor; do sess "$E.unloadEffect $fx"; done
echo "unloaded: $(state)"
sess 'kwriteconfig6 --file kwinrc --group Plugins --key tileseditorEnabled false'
sess 'qdbus6 org.kde.KWin /KWin org.kde.KWin.reconfigure'; sleep 3
echo "after reconfigure (tileseditor disabled in kwinrc): $(state)"; st after
sess 'kwriteconfig6 --file kwinrc --group Plugins --key tileseditorEnabled --delete; qdbus6 org.kde.KWin /KWin org.kde.KWin.reconfigure'; sleep 3
echo "after restoring kwinrc: $(state)"
sess "$E.loadedEffects" | tr '\n' ' '; echo
