#!/usr/bin/env bash

# Copyright The Helm Authors
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

script="$(git rev-parse --show-toplevel)/cr.sh"
test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT
export HOME="$test_root" GIT_CONFIG_NOSYSTEM=1
cd "$test_root"
git init -q -b main src
git -C src config user.name Test
git -C src config user.email test@example.invalid
git -C src commit --allow-empty -qm first
git -C src tag demo-1
git -C src commit --allow-empty -qm second
git -C src tag demo-2
git -C src commit --allow-empty -qm third
git clone -q --depth 1 "file://$HOME/src" shallow
cd shallow
# shellcheck source=/dev/null
source "$script"
match_tags='demo-*'
head_before=$(git rev-parse HEAD)
[[ $(lookup_latest_tag) == demo-2 ]] || exit 1
[[ $(git rev-parse HEAD) == "$head_before" ]] || exit 1
[[ $(git rev-parse --is-shallow-repository) == false ]] || exit 1
match_tags='demo-1'
[[ $(lookup_latest_tag) == demo-1 ]] || exit 1
echo 'PASS tag discovery'
