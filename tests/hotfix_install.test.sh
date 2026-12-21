#!/bin/bash
# shellcheck disable=SC2034 # Globals are used by the extracted installer functions.
set -e

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# Load only function definitions: never run the installer's host operations.
# shellcheck source=/dev/null
source <(awk '
    /^[a-zA-Z_][a-zA-Z_0-9]*\(\)$/ { capture = 1 }
    capture { print }
    capture && /^}$/ { capture = 0 }
' "$root/MobilityAgent/hotfix_install.sh")

temporary=$(mktemp -d)
trap 'rm -rf -- "$temporary"' EXIT
trace_log_message() { :; }
is_TrustedLaunch() { printf '%s\n' "$trusted_launch"; }

RHEL6_KVL=2.6.32
RHEL7_KVL=3.10.0
RHEL8_KVL=4.18.0
RHEL9_KVL=5.14.0
RHEL10_KVL=6.12.0

fixture()
{
    drivers_file_dir="$temporary/$1/package with spaces [x]/Drivers"
    ker_ver="$2"
    k_dir="$temporary/${1//-/}/lib/modules/$ker_ver/kernel/drivers/char"
    if [[ "$ker_ver" == *uek* ]]; then
        # The UEK selector reads the kernel from absolute-path component four.
        k_dir="$temporary/$ker_ver"
    fi
    mkdir -p -- "$drivers_file_dir" "$k_dir"
    OS="$3"
    VM_PLATFORM=Azure
    trusted_launch=false
}

assert_content()
{
    if [ "$(cat -- "$1")" != "$2" ]; then
        printf 'Unexpected content in %s\n' "$1" >&2
        exit 1
    fi
}

assert_copy_rejected()
{
    printf 'unchanged\n' > "$k_dir/involflt.ko"
    if copy_filter_driver "$1" "$k_dir/involflt.ko"; then
        printf 'Unexpectedly accepted %s\n' "$1" >&2
        exit 1
    fi
    assert_content "$k_dir/involflt.ko" unchanged
}

fixture exact 6.1.0-1-cloud-amd64 DEBIAN12-64
printf legacy > "$drivers_file_dir/involflt.ko.$ker_ver"
copy_driver_file
assert_content "$k_dir/involflt.ko" legacy
printf versioned > "$drivers_file_dir/involflt.ko.$ker_ver--version-1.2.3.4"
copy_driver_file
assert_content "$k_dir/involflt.ko" versioned
rm -- "$drivers_file_dir/involflt.ko.$ker_ver"
copy_driver_file
assert_content "$k_dir/involflt.ko" versioned
printf other > "$drivers_file_dir/involflt.ko.$ker_ver--version-1.2.3.5"
assert_copy_rejected "$drivers_file_dir/involflt.ko.$ker_ver"
if copy_driver_file; then
    printf 'Ambiguous exact-kernel drivers were accepted\n' >&2
    exit 1
fi

fixture missing 6.1.0-2-cloud-amd64 DEBIAN12-64
assert_copy_rejected "$drivers_file_dir/involflt.ko.$ker_ver"
for suffix in 1.2.3 1.2.3.4.extra invalid; do
    printf invalid > "$drivers_file_dir/involflt.ko.$ker_ver--version-$suffix"
done
assert_copy_rejected "$drivers_file_dir/involflt.ko.$ker_ver*"
printf legacy > "$drivers_file_dir/involflt.ko.$ker_ver"
copy_driver_file
assert_content "$k_dir/involflt.ko" legacy

fixture wildcard 5.14.0-427.1.el9.x86_64 RHEL9-64
printf one > "$drivers_file_dir/involflt.ko.5.14.0-427.el9.x86_64"
printf two > "$drivers_file_dir/involflt.ko.5.14.0-427.2.el9.x86_64"
assert_copy_rejected "$drivers_file_dir/involflt.ko.5.14.0-427*"
printf versioned > "$drivers_file_dir/involflt.ko.5.14.0-427.el9.x86_64--version-1.2.3.4"
copy_filter_driver "$drivers_file_dir/involflt.ko.5.14.0-427*" "$k_dir/involflt.ko"
assert_content "$k_dir/involflt.ko" versioned
printf other > "$drivers_file_dir/involflt.ko.5.14.0-427.el9.x86_64--version-1.2.3.5"
assert_copy_rejected "$drivers_file_dir/involflt.ko.5.14.0-427*"

for row in \
    'rhel7|3.10.0-693.el7.x86_64|RHEL7-64|3.10.0-693.el7.x86_64' \
    'rhel8|4.18.0-348.2.1.el8.x86_64|RHEL8-64|4.18.0-348.el8.x86_64' \
    'rhel9|5.14.0-427.1.el9.x86_64|RHEL9-64|5.14.0-427.el9.x86_64' \
    'rhel10|6.12.0-211.1.el10.x86_64|RHEL10-64|6.12.0-211.el10.x86_64' \
    'uek|5.15.0-300.el9uek.x86_64|OL9-64|5.15.0-300.el9uek.x86_64' \
    'ubuntu|6.8.0-1-azure|UBUNTU-24.04-64|6.8.0-1-azure'; do
    IFS='|' read -r name kernel distro token <<< "$row"
    for layout in legacy versioned mixed; do
        fixture "$name-$layout" "$kernel" "$distro"
        if [ "$layout" != versioned ]; then
            printf legacy > "$drivers_file_dir/involflt.ko.$token"
        fi
        expected=legacy
        if [ "$layout" != legacy ]; then
            printf versioned > "$drivers_file_dir/involflt.ko.$token--version-1.2.3.4"
            expected=versioned
        fi
        copy_driver_file
        assert_content "$k_dir/involflt.ko" "$expected"
    done
done

for trusted_launch_value in true false; do
    fixture "sles-$trusted_launch_value" 6.4.0-150600.8.1-azure SLES15-64
    trusted_launch="$trusted_launch_value"
    mkdir -- "$drivers_file_dir/Signed" "$drivers_file_dir/UnSigned"
    printf signed > "$drivers_file_dir/Signed/involflt.ko.$ker_ver--version-1.2.3.4"
    printf unsigned > "$drivers_file_dir/UnSigned/involflt.ko.$ker_ver--version-1.2.3.5"
    copy_driver_file
    if [ "$trusted_launch" = true ]; then
        assert_content "$k_dir/involflt.ko" signed
    else
        assert_content "$k_dir/involflt.ko" unsigned
    fi
done

rm -- "$drivers_file_dir/Signed/involflt.ko.$ker_ver--version-1.2.3.4"
trusted_launch=true
if copy_driver_file; then
    printf 'A signed driver must not fall back to the unsigned directory\n' >&2
    exit 1
fi

fixture uek-missing 5.15.0-300.el9uek.x86_64 OL9-64
if copy_driver_file; then
    printf 'UEK copy failure was suppressed\n' >&2
    exit 1
fi

fixture copy-failure 6.1.0-1-cloud-amd64 DEBIAN12-64
printf versioned > "$drivers_file_dir/involflt.ko.$ker_ver--version-1.2.3.4"
if copy_filter_driver "$drivers_file_dir/involflt.ko.$ker_ver" "$k_dir/missing/involflt.ko" 2>/dev/null; then
    printf 'Copy failure was suppressed\n' >&2
    exit 1
fi

printf 'hotfix_install driver compatibility tests passed\n'
