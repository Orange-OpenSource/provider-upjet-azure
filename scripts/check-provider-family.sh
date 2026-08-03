#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

expect_contains() {
  local file="$1"
  local pattern="$2"
  grep -Fq -- "${pattern}" "${file}" || fail "${file} is missing expected pattern: ${pattern}"
}

canonical_family="$(sed -n 's/^FAMILY_PROVIDER_NAME := //p' Makefile | head -n1)"
family_package="$(sed -n 's/^FAMILY_PROVIDER_PACKAGE_NAME := //p' Makefile | head -n1)"
[[ -n "${canonical_family}" ]] || fail "FAMILY_PROVIDER_NAME is empty in Makefile"
[[ -n "${family_package}" ]] || fail "FAMILY_PROVIDER_PACKAGE_NAME is empty in Makefile"

legacy_hits="$(rg -n "provider-family-bleu-azure" Makefile package cluster .github cmd internal build config -g '!**/*.md' || true)"
unexpected_hits="$(printf '%s\n' "${legacy_hits}" | grep -v "${family_package}" || true)"
[[ -z "${unexpected_hits}" ]] || fail "unexpected legacy provider family name references still exist in source:\n${unexpected_hits}"
wrong_order_hits="$(rg -n "provider-bleu-family-azure" Makefile package cluster .github cmd internal build config -g '!**/*.md' || true)"
[[ -z "${wrong_order_hits}" ]] || fail "wrong ordered family package name still exists in source:\n${wrong_order_hits}"

expect_contains "Makefile" "FAMILY_PROVIDER_NAME := ${canonical_family}"
expect_contains "Makefile" "FAMILY_PROVIDER_PACKAGE_NAME := ${family_package}"
expect_contains "Makefile" "export FAMILY_PROVIDER_NAME"
expect_contains "Makefile" "export FAMILY_PROVIDER_PACKAGE_NAME"
expect_contains "package/crossplane.yaml.tmpl" "pkg.crossplane.io/provider-family: {{ .FamilyProviderName }}"
expect_contains "package/crossplane.yaml.tmpl" "- provider: {{ .XpkgRegOrg }}/{{ .FamilyPackageName }}"
expect_contains "cluster/images/provider-bleu-azure/Makefile" "--package-repo-override monolith=\$(PROJECT_NAME) --package-repo-override config=\$(FAMILY_PROVIDER_PACKAGE_NAME)"
expect_contains "cluster/images/provider-bleu-azure/Makefile" "--template-var FamilyPackageName=\$(FAMILY_PROVIDER_PACKAGE_NAME)"
expect_contains "cluster/images/provider-bleu-azure/Makefile" "--template-var FamilyProviderName=\$(FAMILY_PROVIDER_NAME)"

echo "Canonical provider family: ${canonical_family}"
echo "Family package name: ${family_package}"

while IFS= read -r pkg; do
  [[ -n "${pkg}" ]] || continue
  if [[ "${pkg}" == "config" ]]; then
    echo "PASS ${pkg} family=${canonical_family} type=family"
  else
    echo "PASS ${pkg} family=${canonical_family} type=subprovider"
  fi
done < <(find cmd/provider -maxdepth 1 -mindepth 1 -type d -exec basename {} \; | sort | grep -vxE 'azure|monolith')
