#!/usr/bin/env bash
# Capture actual CLI output. Requires macOS (APFS), VHS and JetBrainsMono Nerd Font.
#
# The home directory is a temporary example: its files are APFS clones of two
# base files, so it reports realistic sizes while using about 1 GB of disk.
# Locations outside the home directory are the real ones on this machine.
#
#   scripts/screenshots.sh            capture every screenshot
#   scripts/screenshots.sh --shell    build the example home and open a shell in it
set -euo pipefail
repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
demo_dir="$(mktemp -d)"
trap 'rm -rf "$demo_dir"' EXIT
home="$demo_dir/home"
mkdir -p "$home"
dd if=/dev/zero of="$demo_dir/base-1g" bs=1m count=1024 status=none
dd if=/dev/zero of="$demo_dir/base-50m" bs=1m count=50 status=none

# fill <dir> <megabytes>: put about that much, as clones, into <dir>.
fill() {
  local dir="$home/$1" mb="$2" i=0
  mkdir -p "$dir"
  while [ "$mb" -ge 1024 ]; do cp -c "$demo_dir/base-1g" "$dir/blob-$i"; mb=$((mb - 1024)); i=$((i + 1)); done
  while [ "$mb" -ge 50 ]; do cp -c "$demo_dir/base-50m" "$dir/part-$i"; mb=$((mb - 50)); i=$((i + 1)); done
}

fill .npm/_cacache 3200
fill Library/pnpm/store/v10 6100
fill .bun/install/cache 2100
fill Library/Caches/ms-playwright/chromium-1255 400
fill Library/Caches/ms-playwright/firefox-1495 250
fill Library/Caches/ms-playwright/webkit-2215 300
fill .cargo/registry/cache 1100
fill .cargo/registry/src 2300
fill .rustup/toolchains/stable-aarch64-apple-darwin 3100
fill .rustup/toolchains/nightly-2026-11-02-aarch64-apple-darwin 1500
fill go/pkg/mod/github.com 1600
fill Library/Caches/go-build 2400
fill .gradle/caches/modules-2 4200
fill .gradle/wrapper/dists/gradle-9.9.4-all 800
fill .m2/repository 1900
fill Library/Developer/Xcode/DerivedData/Fieldscan-bkqzvwhyxtndjfcsmrpa 6200
fill Library/Developer/Xcode/DerivedData/Notes-gtrmxlqpwcyzhbdvnsfk 3100
fill Library/Developer/Xcode/DerivedData/ModuleCache.noindex 2000
fill "Library/Developer/Xcode/iOS DeviceSupport/iPhone17,1 26.1 (23B85)" 5200
fill Library/Developer/Xcode/Archives/2026-10-04 1200
fill Library/Developer/CoreSimulator/Devices/4F1C2A7E-9D3B-4E55-8A10-6B2C7D9E0F31 4800
fill Library/Developer/CoreSimulator/Devices/A93B1D52-0C6E-47F8-B2A4-1E5F8C7D3A60 3600
fill Library/Android/sdk/system-images/android-36 6100
fill Library/Android/sdk/ndk/28.2.13676358 2700
fill .android/avd/Pixel_9.avd 7300
fill .cache/huggingface/hub/models--mistralai--Mistral-7B-Instruct-v0.3 9400
fill .cache/huggingface/hub/models--openai--whisper-large-v3 3000
fill .ollama/models/blobs 14200
fill Library/Caches/JetBrains/IntelliJIdea2026.3 3300
fill Library/Caches/JetBrains/PhpStorm2026.3 1700
fill "Library/Application Support/Code/User/workspaceStorage" 1200
fill .colima/_lima/colima 18400
fill .colima/_lima/_disks/colima 4100
fill "Library/Application Support/Google/Chrome/Default/IndexedDB" 900
fill Library/Caches/Google/Chrome/Default/Cache 1300
fill Library/Caches/com.spotify.client/Data 2200
fill "Library/Application Support/Slack/Cache" 700
fill Library/Caches/Homebrew/downloads 4100
fill Library/Caches/pip 1300
fill Library/Caches/com.example.Sketchpad 600
fill Downloads/ubuntu-26.10-desktop-arm64 5100
fill Downloads/Xcode_26.2 3100
fill .Trash 2600

# Projects for `diskfull ~/code`.
project() { mkdir -p "$home/code/$1"; (cd "$home/code/$1" && git init -q -b main); }
aged() { touch -t "$2" "$home/code/$1/.git/HEAD" "$home/code/$1/.git"; }
project api;      printf '[package]\n' > "$home/code/api/Cargo.toml"
fill code/api/target/debug 7400; fill code/api/target/release 1900
project web;      printf '{}\n' > "$home/code/web/package.json"
fill code/web/node_modules/.pnpm 1300; fill code/web/.next/cache 800
project mobile;   printf 'name: mobile\n' > "$home/code/mobile/pubspec.yaml"
fill code/mobile/build/ios 3300; fill code/mobile/.dart_tool 250
project ml-notebooks
fill code/ml-notebooks/.venv/lib 2600; printf 'home = /usr/bin\n' > "$home/code/ml-notebooks/.venv/pyvenv.cfg"
project old-shop; printf '{}\n' > "$home/code/old-shop/composer.json"
fill code/old-shop/vendor/laravel 350; printf '<?php\n' > "$home/code/old-shop/vendor/autoload.php"
printf '{}\n' > "$home/code/old-shop/package.json"; fill code/old-shop/node_modules/webpack 900
project thesis;   printf '[package]\n' > "$home/code/thesis/Cargo.toml"
fill code/thesis/target/debug 4100
aged mobile 202611200900; aged ml-notebooks 202608010900
aged old-shop 202404010900; aged thesis 202502010900

# A bare environment: tool variables such as NVM_DIR or CARGO_HOME would
# otherwise point the catalog at the real home directory.
clean_env=(env -i HOME="$home" PATH="$repo_dir/bin:/usr/bin:/bin" TERM="${TERM:-xterm-256color}" LANG=en_US.UTF-8)

if [ "${1:-}" = "--shell" ]; then
  cd "$home"
  "${clean_env[@]}" PS1='$ ' bash --norc --noprofile
  exit 0
fi

"${clean_env[@]}" diskfull -r > /dev/null 2>&1   # fill the scan cache so every capture is instant

capture() {
  local name="$1" height="$2" command_text="$3"
  cat > "$demo_dir/$name.tape" <<TAPE
Set Shell "bash"
Set FontFamily "JetBrainsMono Nerd Font"
Set FontSize 18
Set Width 1500
Set Height $height
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 0ms
Hide
Type "export PS1='$ ' HOME='$home'; cd; diskfull() { env -i HOME='$home' PATH='$repo_dir/bin:/usr/bin:/bin' TERM=xterm-256color LANG=en_US.UTF-8 diskfull \$*; }; clear"
Enter
Sleep 500ms
Show
Type "$command_text"
Enter
Sleep 4s
Screenshot "$repo_dir/assets/screenshots/$name.png"
Sleep 1s
TAPE
  vhs "$demo_dir/$name.tape"
}
capture overview 570 'diskfull -L 1'
capture locations 370 'diskfull -c mobile,container -n 3'
capture info 640 'diskfull -c js --info -L 3'
capture safe 420 'diskfull --flat --safe -m 3G'
capture projects 440 'diskfull ~/code'
capture older 250 'diskfull ~/code --older 180 --safe'
capture plain 400 'diskfull -c lang -L 3 --no-icons --no-color'
