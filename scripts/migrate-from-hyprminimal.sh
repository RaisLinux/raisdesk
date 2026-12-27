#!/usr/bin/env bash
# Moves an installed hyprminimal over to its new name, raisdesk. Keeps your settings and keybinds.
#
#   ./scripts/migrate-from-hyprminimal.sh
#
# Run it as your normal user, in a terminal (it asks for sudo). The bar and popups restart; open windows
# stay. Safe to run again: it only moves what still has the old name.
set -euo pipefail

DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
OLD=hyprminimal NEW=raisdesk
SHARE="$HOME/.local/share" HYPR="$HOME/.config/hypr" KITTY="$HOME/.config/kitty/kitty.conf"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}" RUN="${XDG_RUNTIME_DIR:-/tmp}"

step() { printf '\n\e[1;34m==>\e[0m %s\n' "$*"; }
die()  { printf '\e[1;31m error:\e[0m %s\n' "$*" >&2; exit 1; }
move() {   # move OLDPATH NEWPATH: files already at the new place win
  [[ -e $1 || -L $1 ]] || return 0
  if [[ -d $1 && -d $2 ]]; then cp -an "$1/." "$2/" || true; rm -rf -- "$1"
  elif [[ -e $2 ]]; then return 0
  else mv -- "$1" "$2"; fi
  echo "  $1 -> $2"
}

[[ $EUID != 0 ]] || die "run as your normal user, not root (it uses sudo where needed)"
[[ ! -e /run/$OLD-hotspot ]] || die "the hotspot is on: turn it off in Settings first"
[[ -L $SHARE/$NEW || ! -e $SHARE/$NEW ]] || die "$SHARE/$NEW exists and is not a link"
sudo -v || die "sudo failed, nothing was changed"

# everything that can fail goes first, while the old shell still runs
step "Building"
"$DIR/bin/$NEW" build || die "build failed, nothing was changed"

step "Backing up your config"
bak="$SHARE/$NEW-migration-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$bak"
[[ ! -d $HYPR ]] || cp -a "$HYPR" "$bak/hypr"
[[ ! -f $KITTY ]] || cp -a "$KITTY" "$bak/"
echo "  $bak"

step "Stopping the old shell"
active=0; [[ ! -e $RUN/$OLD/active ]] || active=1
if (( active )); then
  pkill -u "$EUID" -f "/bin/$OLD watchdog" || true
  for p in waitpids panels waybar; do pkill -u "$EUID" -x "$p" || true; done
  if [[ -f $RUN/$OLD/caffeine.pid ]]; then kill "$(<"$RUN/$OLD/caffeine.pid")" 2>/dev/null || true; rm -f "$RUN/$OLD/caffeine.pid"; fi
  for _ in $(seq 40); do pgrep -u "$EUID" -x 'panels|waybar' >/dev/null || break; sleep 0.05; done
fi

step "Moving links, state and caches"
mkdir -p "$HOME/.local/bin" "$HOME/.config/fontconfig/conf.d"
ln -sfn "$DIR" "$SHARE/$NEW"
for b in "$DIR"/bin/*; do ln -sfn "$SHARE/$NEW/bin/${b##*/}" "$HOME/.local/bin/${b##*/}"; done
ln -sfn "$SHARE/$NEW/fontconfig/50-$NEW.conf" "$HOME/.config/fontconfig/conf.d/50-$NEW.conf"
move "$STATE/$OLD" "$STATE/$NEW"
move "$HOME/.cache/$OLD" "$HOME/.cache/$NEW"
# keeps startup.done: your startup commands don't run a second time in this session
move "$RUN/$OLD" "$RUN/$NEW"

step "Updating the Hyprland and kitty configs"
move "$HYPR/.$OLD" "$HYPR/.$NEW"
move "$HYPR/.pre-$OLD-backup" "$HYPR/.pre-$NEW-backup"
for f in "$HOME"/.config/hypr.pre-$OLD-* "$KITTY".pre-$OLD-*; do
  [[ ! -e $f ]] || move "$f" "${f/pre-$OLD/pre-$NEW}"
done
for f in "$HYPR"/*.lua "$HYPR"/Scripts/*.sh "$HYPR/.$NEW" "$KITTY" "$HOME/.bash_profile"; do
  if [[ -f $f ]] && grep -q "$OLD" "$f"; then sed -i --follow-symlinks "s/$OLD/$NEW/g" "$f"; echo "  $f"; fi
done

step "Applying settings"
rm -rf "$DIR/.generated/good"   # last working bar config: still calls the old commands; saved again once the bar runs
[[ ! -L $HYPR/hyprlock.conf ]] || ln -sfn "$DIR/.generated/hyprlock.conf" "$HYPR/hyprlock.conf"
"$DIR/bin/$NEW-settings" --apply || echo "  failed; it is retried at every start"

step "Removing the old links"
rm -f "$HOME/.config/fontconfig/conf.d/50-$OLD.conf"
for b in "$HOME/.local/bin/$OLD"*; do [[ ! -L $b ]] || rm -f "$b"; done
[[ ! -L $SHARE/$OLD ]] || rm -f "$SHARE/$OLD"
fc-cache -f >/dev/null 2>&1 || true
pkill -USR1 -u "$EUID" -x kitty || true

if [[ -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]]; then
  hyprctl reload >/dev/null || true
  if (( active )); then step "Starting $NEW"; "$DIR/bin/$NEW" start; fi
fi

step "Hotspot helper (root)"
if [[ -d /usr/local/lib/$OLD ]]; then
  sudo install -D -o root -g root -m 755 "$DIR/scripts/hotspot-iface" "/usr/local/lib/$NEW/hotspot-iface"
  r=/etc/polkit-1/rules.d
  if sudo test -f "$r/50-$OLD-hotspot.rules"; then
    sudo sed "s/$OLD/$NEW/g" "$r/50-$OLD-hotspot.rules" | sudo install -m 644 /dev/stdin "$r/50-$NEW-hotspot.rules"
    sudo rm -f "$r/50-$OLD-hotspot.rules"
  fi
  sudo rm -rf "/usr/local/lib/$OLD"; echo "  moved"
fi

step "Login screen (root)"
if [[ -d /usr/local/share/$OLD-greeter ]]; then
  # the old login screen is removed only after the new one is built and in greetd's config
  c=/etc/greetd/config.toml
  had=0
  if sudo test -f "$c.pre-$OLD-greeter"; then had=1; sudo cp -p "$c.pre-$OLD-greeter" "$c.pre-$NEW-greeter"; fi
  if sudo test -d "/var/cache/$OLD-greeter" && ! sudo test -e "/var/cache/$NEW-greeter"; then
    sudo cp -a "/var/cache/$OLD-greeter" "/var/cache/$NEW-greeter"
  fi
  sudo "$DIR/bin/$NEW-greeter" install || die "the new login screen could not be installed; the old one still works. Run this again after fixing it"
  # with no original config, install just backed up the old login screen's: not something to go back to
  (( had )) || sudo rm -f "$c.pre-$NEW-greeter"
  sudo rm -rf "/usr/local/share/$OLD-greeter" "/var/cache/$OLD-greeter" "$c.pre-$OLD-greeter"
fi

step "Done. The command is now: $NEW"
