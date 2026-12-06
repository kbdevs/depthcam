#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd)
upstream="$project/.work/upstream"
revision=aa389cbb0b74341664ed663a0966c859905cd6c0

if [[ ! -d "$upstream/.git" ]]; then
    git init "$upstream"
    git -C "$upstream" fetch --depth 1 https://github.com/apple-aiml-research/ml-depth-pro-2.git "$revision"
    git -C "$upstream" checkout --detach FETCH_HEAD
fi
if [[ "$(git -C "$upstream" rev-parse HEAD)" != "$revision" ]]; then
    echo "The Depth Pro 2 checkout must be at $revision." >&2
    exit 1
fi

cd "$upstream"
TORCH_HOME="$project/.work/torch" PYTHONPATH="$upstream" \
    uv run --python 3.12 --extra coreml python "$project/Scripts/build_models.py"

mkdir -p "$project/Model"
target="$project/Model/DepthPro2.mlpackage"
stage=$(mktemp -d "$project/Model/.depthpro2.XXXXXX")
cleanup() {
    if [[ ! -e "$target" && -e "$stage/previous.mlpackage" ]]; then
        mv "$stage/previous.mlpackage" "$target"
    fi
    rm -rf "$stage"
}
trap cleanup EXIT

cp -R "$project/.work/models/DepthPro2-FP32.mlpackage" "$stage/next.mlpackage"
if [[ -e "$target" ]]; then
    mv "$target" "$stage/previous.mlpackage"
fi
mv "$stage/next.mlpackage" "$target"
cp "$upstream/LICENSE_MODEL" "$project/Model/LICENSE_MODEL.txt"
