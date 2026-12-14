#!/usr/bin/env bash
set -euo pipefail

revision=$1
[[ "$revision" =~ ^[0-9a-f]{40}$ ]]
flake="github:jmalexan/nix/$revision#nasa"
build_limits=(--max-jobs 1 --cores 8)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"

sudo nixos-rebuild build "${build_limits[@]}" --refresh --flake "$flake"

booted=/run/booted-system
if [[ ! -e "$booted/kernel" || ! -e result/kernel ]]; then
  echo 'Cannot compare the running and proposed NASA kernels.' >&2
  exit 1
fi

changed=()
for component in kernel kernel-modules initrd; do
  if [[ -e "$booted/$component" || -e "result/$component" ]]; then
    if [[ ! "$booted/$component" -ef "result/$component" ]]; then
      changed+=("$component")
    fi
  fi
done
if ! cmp -s "$booted/kernel-params" result/kernel-params; then
  changed+=(kernel-params)
fi

if (( ${#changed[@]} )); then
  echo "Boot components changed: ${changed[*]}"
  sudo nixos-rebuild boot "${build_limits[@]}" --flake "$flake"
  exit 75
fi

sudo nixos-rebuild switch "${build_limits[@]}" --flake "$flake"
