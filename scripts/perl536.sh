#!/bin/bash
set -e
perl -e 'exit($] >= 5.036 ? 0 : 1)' && exit 0
features='use v5.34; use warnings; use feature qw(bitwise isa signatures); no warnings qw(experimental::isa experimental::signatures);'

replace() {
  local pattern=$1 new=$2
  shift 2
  grep -rlIE "$pattern" "$@" | while read -r file; do
    sed -i -E "s/$pattern/$new/" "$file"
    echo "$file"
  done
}

replace '^use v5\.36(\.0)?;' "$features" "$@"
replace "^use feature 'signatures';" "use feature 'signatures'; no warnings 'experimental::signatures';" "$@"
replace "^no warnings 'experimental::for_list';" '' "$@"
grep -rlIF '(?[' "$@" | while read -r file; do
  sed -i "s/^use warnings;/use warnings; no warnings 'experimental::regex_sets';/" "$file"
  echo "$file"
done
