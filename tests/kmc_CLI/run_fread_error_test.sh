#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
test_dir=$(mktemp -d)
cleanup() {
    rm -rf -- "$test_dir"
}
trap cleanup EXIT

if [[ -n "${KMC_TEST_DYNAMIC_EXE:-}" ]]; then
    dynamic_kmc=$KMC_TEST_DYNAMIC_EXE
else
    # Build each runtime-dispatch variant with an explicit ISA ceiling. This
    # makes the dynamically linked test binary independent of build host defaults.
    common_flags=(-Wall -O3 -fsigned-char -m64 -pthread -std=c++14)
    g++ "${common_flags[@]}" -msse2 -mno-sse4 -mno-avx -mno-avx2 \
        -c "$repo_root/kmc_core/raduls_sse2.cpp" \
        -o "$repo_root/kmc_core/raduls_sse2.o"
    g++ "${common_flags[@]}" -msse4.1 -mno-avx -mno-avx2 \
        -c "$repo_root/kmc_core/raduls_sse41.cpp" \
        -o "$repo_root/kmc_core/raduls_sse41.o"
    g++ "${common_flags[@]}" -mavx -mno-avx2 \
        -c "$repo_root/kmc_core/raduls_avx.cpp" \
        -o "$repo_root/kmc_core/raduls_avx.o"
    g++ "${common_flags[@]}" -mavx2 \
        -c "$repo_root/kmc_core/raduls_avx2.cpp" \
        -o "$repo_root/kmc_core/raduls_avx2.o"
    ar rcs "$repo_root/bin/libkmc_core.a" \
        "$repo_root/kmc_core/raduls_sse2.o" \
        "$repo_root/kmc_core/raduls_sse41.o" \
        "$repo_root/kmc_core/raduls_avx.o" \
        "$repo_root/kmc_core/raduls_avx2.o"

    dynamic_kmc="$test_dir/kmc-dynamic"
    g++ -O3 -std=c++14 -o "$dynamic_kmc" \
        "$repo_root/kmc_CLI/kmc.o" \
        -Wl,--whole-archive "$repo_root/bin/libkmc_core.a" -Wl,--no-whole-archive \
        "$repo_root/3rd_party/cloudflare/libz.a" -lm -pthread
fi

fault_library="$test_dir/fread_error_injector.so"
gcc -Wall -Wextra -Werror -O2 -shared -fPIC \
    "$repo_root/tests/kmc_CLI/fread_error_injector.c" -ldl \
    -o "$fault_library"

input="$test_dir/fread-error-input.fq.gz"
gzip -c "$repo_root/tests/kmc_CLI/data/single_read.fq" > "$input"

mkdir "$test_dir/tmp"
KMC_FREAD_ERROR_MARKER=$(basename "$input") LD_PRELOAD="$fault_library" \
    "$dynamic_kmc" -k28 -ci1 -t2 -j"$test_dir/stats.json" \
    "$input" "$test_dir/recovered" "$test_dir/tmp"

test -s "$test_dir/recovered.kmc_pre"
test -s "$test_dir/recovered.kmc_suf"
grep -Eq '"#Total no\. of k-mers":[[:space:]]+70' "$test_dir/stats.json"

input_size=$(stat -c %s "$input")
head -c "$((input_size - 8))" "$input" > "$test_dir/truncated.fq.gz"

if "$dynamic_kmc" -k28 -ci1 -t2 \
    "$test_dir/truncated.fq.gz" "$test_dir/truncated" "$test_dir/tmp" \
    > "$test_dir/truncated.log" 2>&1; then
    echo "KMC accepted a truncated gzip input" >&2
    exit 1
fi
grep -q 'Unexpected end of gzip file' "$test_dir/truncated.log"
