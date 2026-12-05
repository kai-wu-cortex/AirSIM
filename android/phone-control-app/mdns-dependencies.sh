#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DEPS="$ROOT/build/dependencies"
mkdir -p "$DEPS"
verified() {
  name=$1; url=$2; expected=$3
  file="$DEPS/$name"
  if [ ! -f "$file" ]; then curl -fsSL "$url" -o "$file"; fi
  actual=$(shasum -a 256 "$file" | awk '{print $1}')
  if [ "$actual" != "$expected" ]; then
    echo "mDNS dependency checksum mismatch: $name" >&2; exit 1
  fi
  printf '%s\n' "$file"
}
verified jmdns-3.5.10.jar https://repo.maven.apache.org/maven2/org/jmdns/jmdns/3.5.10/jmdns-3.5.10.jar 4805ccf49419b570f98a8b3129132fa3760b085b01be9cd0780f863b69e4ee5f
verified slf4j-api-2.0.7.jar https://repo.maven.apache.org/maven2/org/slf4j/slf4j-api/2.0.7/slf4j-api-2.0.7.jar 5d6298b93a1905c32cda6478808ac14c2d4a47e91535e53c41f7feeb85d946f4

