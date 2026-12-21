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

action_script="${CR_ACTION_SCRIPT:-$(git rev-parse --show-toplevel)/cr.sh}"
test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export RUNNER_TOOL_CACHE="$test_root/cache"
export CR_TEST_TRACE="$test_root/trace"
export CR_TEST_API="$test_root/api"
export GITHUB_API_URL=https://api.example.invalid
install_dir="$RUNNER_TOOL_CACHE/cr"
stub_dir="$test_root/bin"
mkdir -p "$install_dir" "$stub_dir" "$CR_TEST_API" "$test_root/repo/charts/example"

cat > "$install_dir/cr" <<'CLI'
#!/usr/bin/env bash
set -euo pipefail
command="$1"
shift
if [[ "$command" == package ]]; then
  fixture_dir=$(mktemp -d)
  mkdir -p "$fixture_dir/example"
  cp "$1/Chart.yaml" "$fixture_dir/example/Chart.yaml"
  date +%s%N > "$fixture_dir/example/packaged-at"
  tar -czf "$3/example-1.0.0.tgz" -C "$fixture_dir" example
  echo fresh > "$3/example-1.0.0.tgz.prov"
  rm -rf "$fixture_dir"
  exit
fi
package_path=.cr-release-packages
while [[ $# -gt 0 ]]; do
  [[ "$1" != --package-path ]] || package_path="$2"
  shift
done
printf '%s %s\n' "$command" "$(cksum < "$package_path/example-1.0.0.tgz")" >> "$CR_TEST_TRACE"
if [[ -f "$package_path/example-1.0.0.tgz.prov" ]]; then
  printf '%s prov %s\n' "$command" "$(cat "$package_path/example-1.0.0.tgz.prov")" >> "$CR_TEST_TRACE"
fi
CLI
chmod +x "$install_dir/cr"

cat > "$stub_dir/curl" <<'CURL'
#!/usr/bin/env bash
set -euo pipefail
output= write_out= url=
while [[ $# -gt 0 ]]; do
  case "$1" in
  -o) output="$2"; shift ;;
  -w) write_out="$2"; shift ;;
  -H) shift ;;
  http*) url="$1" ;;
  esac
  shift
done
echo "curl $url" >> "$CR_TEST_TRACE"
path="${url#"$GITHUB_API_URL"/repos/test/fixtures/}"
case "$path" in
releases/tags/*)
  file="$CR_TEST_API/release-${path#releases/tags/}.json"
  if [[ -f "$file" ]]; then
    cat "$file"
    code=200
  else
    echo '{"message":"Not Found"}'
    code=404
  fi
  [[ -z "$write_out" ]] || printf '\n%s' "$code"
  ;;
releases/assets/*)
  cp "$CR_TEST_API/asset-${path#releases/assets/}" "$output"
  ;;
*)
  exit 22
  ;;
esac
CURL
chmod +x "$stub_dir/curl"
export PATH="$stub_dir:$PATH"

cd "$test_root/repo"
git init -q -b main
git config user.name test
git config user.email test@example.invalid
git config commit.gpgsign false
printf 'apiVersion: v2\nname: example\nversion: 1.0.0\n' > charts/example/Chart.yaml
git add charts
git commit -qm 'Add chart'
git init -q --bare "$test_root/origin.git"
git remote add origin "$test_root/origin.git"
git push -q origin HEAD:refs/heads/main
unset CR_SKIP_EXISTING CR_REPLACE_EXISTING CR_RELEASE_NAME_TEMPLATE

released_dir="$test_root/released"
mkdir -p "$released_dir/example"
cp charts/example/Chart.yaml "$released_dir/example/Chart.yaml"
echo released > "$released_dir/example/packaged-at"
tar -czf "$CR_TEST_API/asset-11" -C "$released_dir" example
echo released > "$CR_TEST_API/asset-12"
released_cksum=$(cksum < "$CR_TEST_API/asset-11")

run_action() {
  : > "$CR_TEST_TRACE"
  CR_TOKEN=fake bash "$action_script" --owner test --repo fixtures --install-dir "$install_dir" \
    --charts charts/example --oci-registry-url oci://registry.example.invalid/charts "$@"
}

assert_published() {
  local expected="$1"
  local command
  for command in upload push index; do
    grep -qxF "$command $expected" "$CR_TEST_TRACE"
  done
}

cat > "$CR_TEST_API/release-example-1.0.0.json" <<'JSON'
{"tag_name":"example-1.0.0","assets":[{"id":11,"name":"example-1.0.0.tgz"},{"id":12,"name":"example-1.0.0.tgz.prov"}]}
JSON
run_action --skip-existing true
assert_published "$released_cksum"
for command in upload push index; do
  grep -qxF "$command prov released" "$CR_TEST_TRACE"
done
echo 'PASS: skip_existing reuses the package and provenance of an existing release.'

run_action
if grep -q '^curl ' "$CR_TEST_TRACE" || grep -qxF "upload $released_cksum" "$CR_TEST_TRACE"; then
  echo 'Existing releases must not be looked up without skip_existing' >&2
  exit 1
fi
echo 'PASS: releases are not looked up without skip_existing.'

printf '{"tag_name":"example-1.0.0","assets":[]}\n' > "$CR_TEST_API/release-example-1.0.0.json"
run_action --skip-existing true
grep -qxF 'upload prov fresh' "$CR_TEST_TRACE"
if grep -qxF "upload $released_cksum" "$CR_TEST_TRACE"; then
  echo 'A release without the package must keep the new package' >&2
  exit 1
fi
echo 'PASS: releases without the package keep the new package.'

rm -f "$CR_TEST_API/release-example-1.0.0.json"
cat > "$CR_TEST_API/release-v1.0.0-example.json" <<'JSON'
{"tag_name":"v1.0.0-example","assets":[{"id":11,"name":"example-1.0.0.tgz"}]}
JSON
CR_RELEASE_NAME_TEMPLATE='v{{ .Version }}-{{ .Name }}' run_action --skip-existing true
assert_published "$released_cksum"
if grep -q '^upload prov' "$CR_TEST_TRACE"; then
  echo 'Provenance missing from the release must not be published' >&2
  exit 1
fi
echo 'PASS: the release name template locates the existing release.'

CR_REPLACE_EXISTING=true run_action --skip-existing true
if grep -q '^curl ' "$CR_TEST_TRACE"; then
  echo 'Existing releases must not be looked up when replacement is enabled' >&2
  exit 1
fi
echo 'PASS: replacement disables package reuse.'

rm -f "$CR_TEST_API"/release-*.json
run_action --skip-existing true
grep -q '^curl .*/releases/tags/example-1.0.0$' "$CR_TEST_TRACE"
grep -qxF 'upload prov fresh' "$CR_TEST_TRACE"
echo 'PASS: new releases use the new package.'
