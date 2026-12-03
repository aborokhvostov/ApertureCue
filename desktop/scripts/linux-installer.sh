#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 || ! -f "$1/ApertureCue" || -e "$2" ]]; then
  printf 'Usage: bash linux-installer.sh PACKAGE_DIRECTORY NEW_DEB\n' >&2
  exit 2
fi

staging=$(mktemp -d)
trap 'rm -rf -- "$staging"' EXIT
install -d "$staging/DEBIAN" "$staging/opt/aperturecue" "$staging/usr/bin" "$staging/usr/share/applications"
cp -a --no-preserve=ownership "$1/." "$staging/opt/aperturecue/"
chmod 4755 "$staging/opt/aperturecue/chrome-sandbox"
ln -s /opt/aperturecue/ApertureCue "$staging/usr/bin/aperturecue"
cat > "$staging/DEBIAN/control" <<'EOF'
Package: aperturecue
Version: 0.1.0~stage10.preview4
Architecture: amd64
Maintainer: ApertureCue contributors
Section: video
Priority: optional
Depends: libasound2t64, libatk-bridge2.0-0t64, libatomic1, libc6, libdbus-1-3, libgbm1, libgtk-3-0t64, libicu74, libnspr4, libnss3, libstdc++6, libx11-6, libxcb1, libxcomposite1, libxdamage1, libxext6, libxfixes3, libxkbcommon0, libxrandr2
Suggests: ffmpeg
Homepage: https://github.com/aborokhvostov/ApertureCue
Description: Projection mapping and show editing
 Compose projection surfaces, time scenes, and play portable shows.
EOF
cat > "$staging/usr/share/applications/aperturecue.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=ApertureCue
Comment=Projection mapping and show editing
Exec=aperturecue
Terminal=false
Categories=AudioVideo;Video;
EOF
dpkg-deb --root-owner-group --build "$staging" "$2"
