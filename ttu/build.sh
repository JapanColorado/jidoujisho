#!/usr/bin/env bash
# Rebuild the bundled ッツ Ebook Reader (yuuna/assets/ttu-ebook-reader/) from
# upstream source plus jidoujisho's patches in ttu/patches/.
#
#   ttu/build.sh            # clone the pinned commit, patch, build, copy in
#   TTU_WORKDIR=dir ttu/build.sh   # reuse/keep a work tree
#
# Needs pixi (node and pnpm come from `pixi exec`). Commit the refreshed
# assets afterwards; CI doesn't build ttsu.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/.." && pwd)"
# shellcheck source=/dev/null
source "$here/UPSTREAM"

work="${TTU_WORKDIR:-$(mktemp -d)}"
src="$work/ebook-reader"

if [[ ! -d "$src/.git" ]]; then
  git clone --filter=blob:none "$TTU_REPO" "$src"
fi
git -C "$src" fetch --quiet origin "$TTU_COMMIT" || true
git -C "$src" checkout --quiet --force "$TTU_COMMIT"
git -C "$src" clean -fdq -e node_modules

for patch in "$here"/patches/*.patch; do
  echo "Applying $(basename "$patch")"
  git -C "$src" apply --whitespace=nowarn "$patch"
done

run() { (cd "$1" && shift && pixi exec -s "nodejs=22" -s pnpm -- "$@"); }
run "$src" pnpm install --frozen-lockfile
run "$src/apps/web" pnpm build

dest="$repo/yuuna/assets/ttu-ebook-reader"
rsync -a --delete "$src/apps/web/build/" "$dest/"
echo "Copied build into $dest"

# Flutter needs every asset directory listed in pubspec.yaml.
missing=0
while IFS= read -r dir; do
  rel="assets/ttu-ebook-reader/${dir#"$dest"/}/"
  [[ "$dir" == "$dest" ]] && rel="assets/ttu-ebook-reader/"
  if ! grep -qF -- "- $rel" "$repo/yuuna/pubspec.yaml"; then
    echo "pubspec.yaml is missing asset directory: $rel"
    missing=1
  fi
done < <(find "$dest" -type d)
exit "$missing"
