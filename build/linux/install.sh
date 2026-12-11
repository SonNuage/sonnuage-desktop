#!/bin/sh
# Installation de SonNuage pour l'utilisateur, depuis l'archive SonNuage-<version>-linux-x64.tar.gz (toute
# distribution ; Debian et Ubuntu ont aussi le .deb). Sans droits d'administration :
#   ~/.local/opt/sonnuage                         appli (exécutable et pages)
#   ~/.local/bin/sonnuage                         commande
#   ~/.local/share/applications/sonnuage.desktop  lanceur (menu des applications)
#   ~/.local/share/icons/hicolor/256x256/apps     icône
# Vérifie les bibliothèques dont l'appli a besoin (WebKitGTK 4.1, GTK 3 ; AppIndicator pour l'icône de la barre
# système) et propose de les installer avec le gestionnaire de paquets de la distribution.
#
#   ./install.sh                  installe (ou met à jour) et vérifie les dépendances
#   ./install.sh --uninstall      retire l'appli (les comptes et réglages restent dans ~/.config/SonNuage)
# Utilisé par l'appli pour ses mises à jour : --quiet (aucune question), --wait <pid> (attend qu'elle se ferme),
# --relaunch (la relance ensuite).
set -eu

SRC="$(cd "$(dirname "$0")" && pwd)"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
APPDIR="$HOME/.local/opt/sonnuage"
BIN="$HOME/.local/bin/sonnuage"
DESKTOP="$DATA/applications/sonnuage.desktop"
ICON="$DATA/icons/hicolor/256x256/apps/sonnuage.png"

QUIET=0
WAIT=""
RELAUNCH=0
UNINSTALL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --quiet) QUIET=1 ;;
    --wait) WAIT="$2"; shift ;;
    --relaunch) RELAUNCH=1 ;;
    --uninstall) UNINSTALL=1 ;;
    *) echo "Option inconnue : $1" >&2; exit 2 ;;
  esac
  shift
done

say() { [ "$QUIET" = 1 ] || echo "$@"; }

refresh_menus() {
  command -v update-desktop-database > /dev/null 2>&1 && update-desktop-database -q "$DATA/applications" 2> /dev/null || true
  command -v gtk-update-icon-cache > /dev/null 2>&1 && gtk-update-icon-cache -q -t "$DATA/icons/hicolor" 2> /dev/null || true
}

if [ "$UNINSTALL" = 1 ]; then
  rm -rf "$APPDIR"
  rm -f "$BIN" "$DESKTOP" "$ICON"
  refresh_menus
  say "SonNuage est désinstallé (comptes et réglages gardés dans ~/.config/SonNuage)."
  exit 0
fi

if [ ! -x "$SRC/SonNuage" ]; then
  echo "SonNuage introuvable à côté de install.sh : lancez le script depuis l'archive décompressée." >&2
  exit 1
fi

# Mise à jour depuis l'appli : ses fichiers ne sont remplacés qu'une fois qu'elle s'est arrêtée.
if [ -n "$WAIT" ]; then
  i=0
  while kill -0 "$WAIT" 2> /dev/null && [ $i -lt 60 ]; do sleep 0.5; i=$((i + 1)); done
fi

# --- Dépendances --------------------------------------------------------------------------------------------------
has_lib() {
  for ldconfig in ldconfig /sbin/ldconfig /usr/sbin/ldconfig; do
    if command -v "$ldconfig" > /dev/null 2>&1; then
      "$ldconfig" -p 2> /dev/null | grep -q "$1" && return 0
      return 1
    fi
  done
  # Sans ldconfig : recherche dans les dossiers habituels.
  ls /usr/lib/*/"$1"* /usr/lib64/"$1"* /usr/lib/"$1"* > /dev/null 2>&1
}

DISTRO="$( (. /etc/os-release 2> /dev/null && echo "$ID ${ID_LIKE:-}") || echo unknown)"
packages() {
  # $1 : webkit, gtk ou tray
  case "$DISTRO" in
    *debian*|*ubuntu*) case "$1" in webkit) echo libwebkit2gtk-4.1-0 ;; gtk) echo libgtk-3-0 ;; tray) echo libayatana-appindicator3-1 ;; esac ;;
    *fedora*|*rhel*) case "$1" in webkit) echo webkit2gtk4.1 ;; gtk) echo gtk3 ;; tray) echo libayatana-appindicator-gtk3 ;; esac ;;
    *arch*) case "$1" in webkit) echo webkit2gtk-4.1 ;; gtk) echo gtk3 ;; tray) echo libayatana-appindicator ;; esac ;;
    *suse*) case "$1" in webkit) echo libwebkit2gtk-4_1-0 ;; gtk) echo libgtk-3-0 ;; tray) echo libayatana-appindicator3-1 ;; esac ;;
  esac
}
install_command() {
  case "$DISTRO" in
    *debian*|*ubuntu*) echo "sudo apt-get install -y $*" ;;
    *fedora*|*rhel*) echo "sudo dnf install -y $*" ;;
    *arch*) echo "sudo pacman -S --needed --noconfirm $*" ;;
    *suse*) echo "sudo zypper install -y $*" ;;
  esac
}

MISSING=""
has_lib libwebkit2gtk-4.1.so.0 || MISSING="$MISSING webkit"
has_lib libgtk-3.so.0 || MISSING="$MISSING gtk"
OPTIONAL=""
has_lib libayatana-appindicator3.so.1 || has_lib libappindicator3.so.1 || OPTIONAL="tray"

if [ -n "$MISSING$OPTIONAL" ]; then
  PKGS=""
  for d in $MISSING $OPTIONAL; do PKGS="$PKGS $(packages "$d")"; done
  CMD="$(install_command $PKGS)"
  [ -n "$MISSING" ] && say "Bibliothèques nécessaires absentes :$MISSING (WebKitGTK 4.1 et GTK 3 affichent l'appli)."
  [ -n "$OPTIONAL" ] && say "Bibliothèque conseillée absente : AppIndicator (icône dans la barre système)."
  if [ -z "$(echo "$PKGS" | tr -d ' ')" ] || [ -z "$CMD" ]; then
    say "Installez-les avec le gestionnaire de paquets de votre distribution."
  elif [ "$QUIET" = 0 ] && [ -t 0 ]; then
    printf "Les installer maintenant (%s) ? [O/n] " "$CMD"
    read -r answer || answer=n
    case "$answer" in
      n*|N*) say "Installation des dépendances ignorée." ;;
      *) sh -c "$CMD" || say "Échec : lancez vous-même « $CMD »." ;;
    esac
  else
    say "Pour les installer : $CMD"
  fi
fi

# --- Fichiers -----------------------------------------------------------------------------------------------------
mkdir -p "$HOME/.local/opt" "$(dirname "$BIN")" "$(dirname "$DESKTOP")" "$(dirname "$ICON")"
# Copie à côté puis échange : une version à moitié copiée ne remplace jamais celle qui marche.
rm -rf "$APPDIR.new"
mkdir "$APPDIR.new"
cp -r "$SRC/." "$APPDIR.new/"
rm -f "$APPDIR.new/sonnuage.desktop"
chmod 755 "$APPDIR.new/SonNuage" "$APPDIR.new/install.sh"
rm -rf "$APPDIR.old"
[ -d "$APPDIR" ] && mv "$APPDIR" "$APPDIR.old"
mv "$APPDIR.new" "$APPDIR"
rm -rf "$APPDIR.old"

ln -sf "$APPDIR/SonNuage" "$BIN"
cp "$APPDIR/wwwroot/icons/sonnuage.png" "$ICON"
cat > "$DESKTOP" << EOF
[Desktop Entry]
Type=Application
Name=SonNuage
Comment=Lecteur de musique SonNuage
Exec=$APPDIR/SonNuage
Icon=sonnuage
Categories=AudioVideo;Audio;Player;
StartupWMClass=SonNuage
EOF
refresh_menus

say "SonNuage est installé : menu des applications, ou commande « sonnuage »."
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) say "(~/.local/bin n'est pas dans le PATH : la commande « sonnuage » n'y sera qu'après reconnexion.)" ;;
esac

if [ "$RELAUNCH" = 1 ]; then
  nohup "$APPDIR/SonNuage" > /dev/null 2>&1 &
fi
