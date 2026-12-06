#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
    command -v bash >/dev/null 2>&1 || {
        printf '%s\n' 'Install Bash to run the Dots Cloud setup.' >&2
        exit 2
    }
    exec bash "$0" "$@"
fi
set -euo pipefail

github_archive='https://github.com/Ocvira/Dots-Cloud/releases/latest/download/dots-cloud.tar.gz'
service_name='dots-cloud.service'
unit_path=/etc/systemd/system/$service_name
release_files=(en.json install-runtime.mjs package.json package-lock.json LICENSE README.md)
site_files=(index.html assets/favicon.ico assets/ChatGPT.cmd)
required_files=("${release_files[@]}" src/main.cjs runtime/manifest.json
    "${site_files[@]/#/public/}" public/panel.html public/setup.html public/panel-assets/app.mjs)
# Earlier releases served everything from app/public and copied install.sh into app/.
managed_entries=(src web public runtime "${release_files[@]}" node_modules .dots-cloud-release install.sh)
uploaded_entries=(src runtime "${release_files[@]}" node_modules update.sh)
change_requested=75
guided_stop=76

fail() {
    printf '%s\n' "$1" >&2
    exit 2
}

exists() {
    [[ -e "$1" || -L "$1" ]]
}

run_as_account() {
    if [[ "$account_uid" = "$EUID" ]]; then
        "$@"
    elif (( EUID == 0 )); then
        runuser -u "$account" -- "$@"
    else
        sudo -H -u "#$account_uid" -- "$@"
    fi
}

check_release_location() {
    local site=$1 directory=$2 work
    work=$site/.dots-cloud-install
    case "$directory/" in
        "$site/"|"$site/public/"*|"$site/app/"*|"$site/data/"*|"$work/"*)
            fail 'Use a separate release directory outside public/, app/, data/ and the installer working directory.'
            ;;
    esac
}

missing_release_file() {
    local directory=$1 file
    for file in "${required_files[@]}"; do
        if [[ ! -f "$directory/$file" || ! -r "$directory/$file" ]]; then
            printf '%s\n' "$file"
            return 0
        fi
    done
    return 1
}

menu_terminal() {
    [[ -t 0 && -t 1 && -n "${TERM:-}" && "$TERM" != dumb ]]
}

screen_title() {
    if menu_terminal; then
        printf '\033[H\033[2J\033[1m%s\033[0m\n\n' "$1"
    else
        printf '\n%s\n\n' "$1"
    fi
}

wait_for_menu() {
    if [[ -t 0 && -t 1 ]]; then
        printf '\nEnter to continue '
        IFS= read -r _ || return 0
    fi
}

print_menu_options() {
    local index
    for index in "${!menu_labels[@]}"; do
        if (( index == menu_index )); then
            printf '\033[2K\r\033[7m > %s \033[0m\n' "${menu_labels[index]}"
        else
            printf '\033[2K\r   %s\n' "${menu_labels[index]}"
        fi
    done
}

read_menu_keys() {
    local key prefix direction
    printf '%s\n' 'Up/Down  Move    Enter  Select    Esc  Back'
    print_menu_options
    while IFS= read -rsn1 key; do
        if [[ -z "$key" ]]; then
            return 0
        fi
        [[ "$key" = $'\e' ]] || continue
        IFS= read -rsn1 -t 0.15 prefix || return 1
        [[ "$prefix" = '[' || "$prefix" = O ]] || continue
        IFS= read -rsn1 -t 0.15 direction || continue
        case "$direction" in
            A) menu_index=$(( (menu_index + ${#menu_labels[@]} - 1) % ${#menu_labels[@]} )) ;;
            B) menu_index=$(( (menu_index + 1) % ${#menu_labels[@]} )) ;;
            *) continue ;;
        esac
        printf '\033[%dA' "${#menu_labels[@]}"
        print_menu_options
    done
    return 1
}

read_menu_numbers() {
    local index answer
    for index in "${!menu_labels[@]}"; do
        printf '  %d. %s\n' "$((index + 1))" "${menu_labels[index]}"
    done
    while true; do
        printf 'Choose [%d]: ' "$((menu_index + 1))"
        IFS= read -r answer || return 1
        [[ -n "$answer" ]] || return 0
        for index in "${!menu_labels[@]}"; do
            if [[ "$answer" = "$((index + 1))" || "${answer,,}" = "${menu_actions[index]}" ]]; then
                menu_index=$index
                return 0
            fi
        done
    done
}

choose_menu() {
    local title=$1 default=$2 index=0 menu_index=0 size rows columns width=44
    local -a menu_labels=() menu_actions=()
    shift 2
    while (( $# >= 2 )); do
        menu_actions+=("$1")
        menu_labels+=("$2")
        if [[ "$1" = "$default" ]]; then
            menu_index=$index
        fi
        if (( ${#2} + 4 > width )); then
            width=$(( ${#2} + 4 ))
        fi
        index=$((index + 1))
        shift 2
    done

    menu_choice=''
    printf '\n'
    if [[ -n "$title" ]]; then
        printf '%s\n' "$title"
    fi
    if menu_terminal &&
        size=$(stty size 2>/dev/null) && read -r rows columns <<< "$size" &&
        (( rows > ${#menu_labels[@]} + 2 && columns > width )); then
        read_menu_keys || return 1
    else
        read_menu_numbers || return 1
    fi
    menu_choice=${menu_actions[menu_index]}
}

read_release_version() {
    "${2:-node}" -e '
        const version = require(process.argv[1]).version;
        if (typeof version !== "string" || !version || /[\u0000-\u001f\u007f]/.test(version)) {
            throw new Error("Missing or invalid version in package.json.");
        }
        console.log(version);
    ' "$1/package.json"
}

release_version_label() {
    if command -v node >/dev/null && [[ -r "$1/package.json" ]]; then
        read_release_version "$1" || printf '%s\n' 'Unknown version'
    else
        printf '%s\n' 'Version unavailable'
    fi
}

restore_download() {
    if exists "$download_work/previous"; then
        if ! exists "$local_release"; then
            mv -T -- "$download_work/previous" "$local_release" || return 1
            printf 'Previous release restored at %s\n' "$local_release"
        elif exists "$download_work/next"; then
            printf 'Cannot restore the previous release because %s already exists.\n' "$local_release" >&2
            return 1
        fi
    fi
    rm -rf -- "$download_work/next" "$download_work/previous" || return 1
    rm -f -- "$download_work/dots-cloud.tar.gz" "$download_work/action" || return 1
    rmdir -- "$download_work"
}

finish_download() {
    local result=$?
    if ! restore_download; then
        printf 'Release working files are in %s. Choose Download release again to recover them.\n' "$download_work" >&2
        if (( result == 0 )); then
            result=2
        fi
    fi
    exit "$result"
}

download_release() {
    local site=$1 missing
    check_release_location "$site" "$local_release"
    check_release_location "$site" "$download_work"
    exec {release_fd}<"$manager_dir"
    flock -n "$release_fd" || fail 'The release is currently in use by another Cloud operation.'
    if exists "$local_release"; then
        check_owner_directory "$local_release"
        [[ "$(stat -c '%d' -- "$local_release")" = "$(stat -c '%d' -- "$manager_dir")" ]] ||
            fail "The release and its working directory must be on the same filesystem: $local_release"
    fi
    if exists "$download_work"; then
        check_owner_directory "$download_work"
        if directory_has_entries "$download_work"; then
            [[ -f "$download_work/action" && ! -L "$download_work/action" &&
                "$(< "$download_work/action")" = download ]] ||
                fail "Unrecognized release working files in $download_work."
        fi
        if exists "$download_work/previous"; then
            check_owner_directory "$download_work/previous"
        fi
        screen_title 'Recover release'
        printf '%-16s%s\n' 'Destination' "$local_release"
        if choose_menu 'Recover the release download?' back recover 'Recover release' back 'Back' &&
            [[ "$menu_choice" = recover ]]; then
            restore_download
        fi
        return 0
    fi

    command -v curl >/dev/null || fail 'Install curl to download the GitHub release.'
    command -v tar >/dev/null || fail 'Install tar to extract the GitHub release.'
    screen_title 'Download release'
    printf '%-16s%s\n' 'Source' 'GitHub Releases' 'Destination' "$local_release"
    if ! choose_menu '' back download 'Download release' back 'Back' ||
        [[ "$menu_choice" != download ]]; then
        return 0
    fi

    mkdir -m 700 -- "$download_work"
    trap finish_download EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    printf '%s\n' download > "$download_work/action"
    mkdir -m 755 -- "$download_work/next"
    curl --disable --fail --location --proto '=https' --proto-redir '=https' \
        --output "$download_work/dots-cloud.tar.gz" "$github_archive" ||
        fail 'Could not download dots-cloud.tar.gz from GitHub Releases.'
    (
        umask 022
        tar -xzf "$download_work/dots-cloud.tar.gz" -C "$download_work/next" --no-same-owner --no-same-permissions
    )
    if missing=$(missing_release_file "$download_work/next"); then
        fail "The downloaded release does not contain $missing."
    fi
    if command -v node >/dev/null; then
        read_release_version "$download_work/next" >/dev/null ||
            fail 'Could not read the downloaded release version.'
    fi

    if exists "$local_release"; then
        check_owner_directory "$local_release"
        printf 'Current release: %s\nDownloaded release: %s\n' \
            "$(release_version_label "$local_release")" "$(release_version_label "$download_work/next")"
        if ! choose_menu 'Replace the local release files?' back replace 'Replace local release' back 'Keep local files' ||
            [[ "$menu_choice" != replace ]]; then
            return 0
        fi
        mv -T -- "$local_release" "$download_work/previous"
    fi
    mv -nT -- "$download_work/next" "$local_release"
    if exists "$download_work/next"; then
        fail "The release destination is already occupied: $local_release"
    fi
    printf 'Release ready in %s\n' "$local_release"
}

check_owner_directory() {
    local directory=$1
    [[ -d "$directory" && ! -L "$directory" ]] || fail "Expected a directory: $directory"
    [[ "$(stat -c '%u' -- "$directory")" = "$EUID" && -r "$directory" && -w "$directory" && -x "$directory" ]] ||
        fail "The current user must own and have full access to $directory"
}

set_site_paths() {
    app=$site/app
    data=$site/data
    database=$data/cloud.sqlite
    logs=$data/logs
    public_root=$site/public
    work=$site/.dots-cloud-install
    next=$work/next
    clean_backup=$work/backup
    fresh_data=$work/new-data
}

check_site_directory() {
    [[ "$1" != / && "$1" != *[[:cntrl:]]* ]] || fail 'Invalid site directory.'
}

check_app_directory() {
    local directory=$1
    check_owner_directory "$directory"
    [[ "$(stat -c '%d' -- "$directory")" = "$(stat -c '%d' -- "$site")" ]] ||
        fail "The application and its working directory must be on the same filesystem: $directory"
}

read_installed_version() {
    local directory=$1
    [[ -f "$directory/.dots-cloud-release" && ! -L "$directory/.dots-cloud-release" ]] ||
        fail "Missing or invalid installation record in $directory"
    IFS= read -r installed_version < "$directory/.dots-cloud-release" ||
        fail "Cannot read the installed version in $directory"
    [[ -n "$installed_version" && "$installed_version" != *[[:cntrl:]]* ]] ||
        fail "Invalid installed version in $directory"
}

check_dependencies() {
    local tool
    missing=0
    node_binary=''
    for tool in node npm tar unzip sha256sum df; do
        if ! command -v "$tool" >/dev/null; then
            printf 'Required to prepare Cloud: %s\n' "$tool"
            missing=1
        fi
    done
    if node_binary=$(command -v node); then
        if ! "$node_binary" -e '
            const requirement = require(process.argv[1]).engines.node;
            let minimum = /^>=(\d+)\.(\d+)\.(\d+)$/.exec(requirement);
            if (!minimum) {
                throw new Error("Unrecognized Node.js requirement in package.json: " + requirement);
            }
            let required = minimum.slice(1).map(Number),
                current = process.versions.node.split(".").map(Number),
                difference = current.findIndex((value, index) => value !== required[index]);
            if (difference !== -1 && current[difference] < required[difference]) {
                console.error("Node.js " + requirement + " is required. Found " + process.versions.node + ".");
                process.exitCode = 1;
            }
        ' "$release_dir/package.json"; then
            missing=1
        fi
    fi
}

managed_entry() {
    local entry
    for entry in "${managed_entries[@]}"; do
        if [[ "$1" = "$entry" ]]; then
            return 0
        fi
    done
    return 1
}

directory_has_entries() (
    shopt -s dotglob nullglob
    set -- "$1"/*
    (( $# > 0 ))
)

check_recovery() {
    local directory
    check_owner_directory "$work"
    interrupted_action=''
    if exists "$work/action"; then
        [[ -f "$work/action" && ! -L "$work/action" ]] || fail "Invalid recovery data in $work"
        interrupted_action=$(< "$work/action")
        case "$interrupted_action" in
            clean)
                for directory in "$clean_backup" "$clean_backup/app" "$clean_backup/data" "$fresh_data"; do
                    if exists "$directory"; then
                        check_app_directory "$directory"
                    fi
                done
                if exists "$clean_backup"; then
                    [[ -f "$work/backup-name" && ! -L "$work/backup-name" ]] ||
                        fail "Invalid backup record in $work"
                    read_backup_path
                fi
                ;;
            install|update|remove) ;;
            '')
                if exists "$work/next" || exists "$work/previous" || exists "$work/uploaded"; then
                    fail "Incomplete recovery data in $work"
                fi
                ;;
            *) fail "Unrecognized recovery data in $work" ;;
        esac
    elif directory_has_entries "$work"; then
        fail "Unrecognized working directory: $work"
    fi
    if exists "$work/previous"; then
        check_app_directory "$work/previous"
    fi
    if exists "$work/uploaded"; then
        check_owner_directory "$work/uploaded"
    fi
}

read_backup_path() {
    local name
    name=$(< "$work/backup-name") || fail "Cannot read the backup record in $work"
    [[ "$name" =~ ^dots-cloud-backup-[0-9]{8}-[0-9]{6}Z-[0-9]+$ ]] ||
        fail "Invalid backup name in $work"
    backup=$site/$name
}

check_release() {
    local file
    if file=$(missing_release_file "$release_dir"); then
        fail "Missing or unreadable release file: $release_dir/$file"
    fi
    [[ ! -L "$release_dir/public/panel-assets" ]] ||
        fail "Expected a panel assets directory in $release_dir/public"
    check_dependencies
    (( missing == 0 )) || fail 'Install the requirements listed above, then run this script again.'
    release_version=$(read_release_version "$release_dir" "$node_binary") || fail 'Invalid release version.'
    ffmpeg_sha256=$("$node_binary" -p 'require(process.argv[1]).ffmpeg?.sha256 || ""' "$release_dir/runtime/manifest.json")
    [[ "$ffmpeg_sha256" =~ ^[0-9a-f]{64}$ ]] || fail 'This release needs a valid FFmpeg SHA-256 in runtime/manifest.json.'
}

check_public_paths() {
    local directory file
    for directory in "$public_root" "$public_root/assets"; do
        if exists "$directory"; then
            [[ -d "$directory" && ! -L "$directory" ]] || fail "Expected a public directory: $directory"
        fi
    done
    for file in "${site_files[@]}"; do
        if exists "$public_root/$file" && [[ ! -f "$public_root/$file" ]]; then
            fail "Expected a public file: $public_root/$file"
        fi
    done
}

check_data_paths() {
    check_public_paths
    if exists "$data"; then
        check_owner_directory "$data"
    fi
    if exists "$logs"; then
        check_owner_directory "$logs"
    fi
    if exists "$database"; then
        [[ -f "$database" && ! -L "$database" && -r "$database" && -w "$database" ]] ||
            fail "Expected a database file writable by the current user: $database"
        [[ "$(stat -c '%u' -- "$database")" = "$EUID" ]] || fail "The current user must own $database"
    fi
}

print_size() {
    local directory=$site available
    if [[ ! -d "$directory" ]]; then
        directory=$(dirname -- "$directory")
    fi
    available=$(df -Pk -- "$directory" | awk 'END {print $4}')
    [[ "$available" =~ ^[0-9]+$ ]] || fail "Could not read free disk space for $directory"
    "$node_binary" -e '
        const mib = 1024 ** 2,
            gib = 1024 ** 3;
        let size = require(process.argv[1]).installSize,
            available = Number(process.argv[2]) * 1024,
            display = bytes => bytes >= gib ? (bytes / gib).toFixed(1) + " GiB" : (bytes / mib).toFixed(1) + " MiB";

        console.log("Disk free       " + display(available));
        if (size === undefined) {
            console.log("Disk needed     Not measured");
        } else {
            if (!size || !Number.isSafeInteger(size.installedBytes) || size.installedBytes <= 0 ||
                !Number.isSafeInteger(size.requiredBytes) || size.requiredBytes < size.installedBytes) {
                throw new Error("Invalid installation sizes in runtime/manifest.json.");
            }
            console.log("Disk needed     " + display(size.requiredBytes) + " during setup");
            console.log("Installed size  " + display(size.installedBytes));
            if (available < size.requiredBytes) {
                console.error("Not enough disk space for this release.");
                process.exitCode = 2;
            }
        }
    ' "$release_dir/runtime/manifest.json" "$available"
}

show_plan() {
    local operation=$1 version="${release_version:-${installed_version:-}}" database_action='keep' heading="${1^}"
    if [[ "$operation" = clean ]]; then
        heading='Clean install'
    fi
    screen_title "$heading Dots Cloud${version:+ $version}"
    printf '%-16s%s\n' 'Site' "$site" 'Run as' "$(id -un)"
    case "$action" in
        install|update|clean)
            if [[ "$action" = clean ]]; then
                database_action='replace'
            elif ! exists "$database"; then
                database_action='create'
            fi
            if [[ "$action" != install ]]; then
                printf '%-16s%s\n' 'Installed' "$installed_version"
            fi
            printf '\n'
            printf '%-16s%s\n' 'Web root' "${public_root#"$site/"}/ (index.html, assets/)" \
                'Application' "${app#"$site/"}/" 'Database' "${database#"$site/"} ($database_action)" \
                'Logs' "${logs#"$site/"}/"
            if [[ "$action" = clean ]]; then
                printf '%-16s%s\n' 'Backup' "${backup#"$site/"}/ (previous app and data)"
            fi
            printf '\n'
            print_size
            ;;
        remove)
            printf '\nRemove Cloud files from %s/.\nKeep %s/, %s/ and personal files.\n' \
                "${app#"$site/"}" "${public_root#"$site/"}" "${data#"$site/"}"
            ;;
        recover)
            if [[ "$interrupted_action" = clean ]] && exists "$clean_backup"; then
                printf 'Recover the interrupted clean installation. Previous files are kept in %s until recovery is complete.\n' "$work"
                if clean_committed; then
                    printf 'Keep the new installation and move the previous app and data to %s\n' "$backup"
                else
                    printf 'Restore the previous app and data to %s\n' "$site"
                fi
            fi
            if [[ -d "$work/previous" ]] && ! exists "$app"; then
                printf 'Restore the previous application to %s\n' "$app"
            fi
            if [[ -d "$work/uploaded" && ! -f "$app/.dots-cloud-release" ]]; then
                printf 'Restore the unpacked release files to %s\n' "$site"
            fi
            printf 'Clear the interrupted operation in %s\n' "$work"
            ;;
    esac
    if [[ "$action" != install ]]; then
        printf '\nStop Cloud before continuing.\n'
    fi
}

lock_site() {
    exec {lock_fd}<"$site"
    flock -n "$lock_fd" || fail "Another Cloud operation is using $site"
}

lock_release() {
    if [[ "$site" != "$manager_dir" ]]; then
        exec {release_fd}<"$manager_dir"
        flock -sn "$release_fd" || fail 'The release is currently being downloaded.'
    fi
    if exists "$download_work"; then
        fail "Use Download release to finish recovery of $download_work before installing."
    fi
}

require_cloud_stopped() {
    local configured_directory active_state
    if [[ "$action" = install || ! -d /run/systemd/system ]] || ! command -v systemctl >/dev/null; then
        return 0
    fi
    if configured_directory=$(systemctl show --property=WorkingDirectory --value "$service_name" 2>/dev/null) &&
        [[ "$configured_directory" = "$app" ]]; then
        active_state=$(systemctl show --property=ActiveState --value "$service_name")
        case "$active_state" in
            inactive|failed) ;;
            *) fail "Stop $service_name for this site before continuing." ;;
        esac
    fi
}

copy_personal_files() (
    shopt -s dotglob nullglob
    local entry
    for entry in "$app"/*; do
        if ! managed_entry "${entry##*/}"; then
            cp -a -- "$entry" "$next/"
        fi
    done
)

prepare_release() (
    local ffmpeg file previous_runtime checksum
    previous_runtime=${1:-"$release_dir/runtime"}
    printf 'Preparing Dots Cloud %s ...\n' "$release_version"
    tar -C "$release_dir" --exclude=node_modules --exclude=package-lock.json -cf - src |
        tar -C "$next" -xf -
    mkdir -m 700 -- "$next/web"
    cp -a -- "$release_dir/public/panel.html" "$release_dir/public/setup.html" "$release_dir/public/panel-assets" "$next/web/"
    for file in "${release_files[@]}"; do
        cp -- "$release_dir/$file" "$next/"
    done
    mkdir -m 700 -- "$next/runtime" "$work/tmp"
    cp -- "$release_dir/runtime/manifest.json" "$next/runtime/"
    cd -- "$next"
    export TMPDIR="$work/tmp"
    export npm_config_cache="$work/npm"
    export XDG_CACHE_HOME="$work/cache"
    unset FFMPEG_BIN FFMPEG_BINARY_RELEASE FFMPEG_BINARIES_URL
    printf '%s\n' 'Installing npm dependencies ...'
    npm ci --omit=dev --ignore-scripts --no-audit --no-fund
    ffmpeg=$next/node_modules/ffmpeg-static/ffmpeg
    if [[ ! -x "$ffmpeg" ]]; then
        npm rebuild ffmpeg-static --ignore-scripts=false
        [[ -x "$ffmpeg" ]] || fail 'The FFmpeg executable was not installed.'
    fi
    checksum=$(sha256sum < "$ffmpeg")
    [[ "${checksum%% *}" = "$ffmpeg_sha256" ]] || fail 'FFmpeg SHA-256 does not match the release.'
    "$ffmpeg" -version >/dev/null
    printf '%s\n' 'Preparing the Cloud runtime ...'
    "$node_binary" --use-env-proxy install-runtime.mjs "$previous_runtime"
    printf '%s\n' "$release_version" > "$next/.dots-cloud-release"
)

publish_site_files() (
    local directory file source
    umask 022
    check_public_paths
    for directory in "$public_root" "$public_root/assets"; do
        if ! exists "$directory"; then
            mkdir -m 755 -- "$directory"
        fi
    done
    for file in "${site_files[@]}"; do
        if ! exists "$public_root/$file"; then
            source=$release_dir/public/$file
            if [[ "$file" = index.html && -f "$app/content/home/index.html" && ! -L "$app/content/home/index.html" ]]; then
                source=$app/content/home/index.html
            fi
            install -m 644 -- "$source" "$work/site-file"
            cp -nT -- "$work/site-file" "$public_root/$file"
        fi
        [[ -f "$public_root/$file" ]] || fail "Public file is missing: $public_root/$file"
    done
)

prepare_site_data() {
    if ! exists "$data"; then
        mkdir -m 700 -- "$data"
    else
        chmod 700 -- "$data"
    fi
    if ! exists "$logs"; then
        mkdir -m 700 -- "$logs"
    fi
    if exists "$database"; then
        chmod 600 -- "$database"
    else
        setup_code=$("$node_binary" "$next/src/main.cjs" setup-code "$database")
    fi
}

clean_committed() {
    [[ -d "$clean_backup/app" && -d "$clean_backup/data" &&
        -f "$app/.dots-cloud-release" && -f "$database" ]] &&
        ! exists "$next" && ! exists "$fresh_data"
}

publish_backup() {
    if exists "$backup"; then
        printf 'The backup destination already exists: %s\n' "$backup" >&2
        return 1
    fi
    mv -nT -- "$clean_backup" "$backup" || return 1
    if exists "$clean_backup"; then
        printf 'Could not move the previous files to %s\n' "$backup" >&2
        return 1
    fi
    printf 'Previous application and data: %s\n' "$backup"
}

restore_clean() {
    if clean_committed; then
        publish_backup
        return
    fi
    if exists "$clean_backup/data"; then
        if exists "$data"; then
            if exists "$fresh_data"; then
                printf 'Cannot restore previous data because %s already exists.\n' "$data" >&2
                return 1
            fi
            mv -T -- "$data" "$fresh_data" || return 1
        fi
        mv -T -- "$clean_backup/data" "$data" || return 1
    fi
    if exists "$clean_backup/app"; then
        if exists "$app"; then
            printf 'Cannot restore the previous application because %s already exists.\n' "$app" >&2
            return 1
        fi
        mv -T -- "$clean_backup/app" "$app" || return 1
        printf 'Previous installation restored at %s\n' "$site"
    fi
}

restore_previous() {
    local entry
    if [[ "$interrupted_action" = clean ]]; then
        restore_clean
        return
    fi
    if [[ -d "$work/previous" ]]; then
        if ! exists "$app"; then
            mv -T -- "$work/previous" "$app" || return 1
            printf 'Previous application restored at %s\n' "$app"
        elif exists "$next"; then
            printf 'Cannot restore %s because %s already exists.\n' "$work/previous" "$app" >&2
            return 1
        fi
    fi
    if [[ -d "$work/uploaded" && ! -f "$app/.dots-cloud-release" ]]; then
        for entry in "${uploaded_entries[@]}"; do
            if exists "$work/uploaded/$entry"; then
                if exists "$site/$entry"; then
                    printf 'Cannot restore %s because it already exists.\n' "$site/$entry" >&2
                    return 1
                fi
                mv -T -- "$work/uploaded/$entry" "$site/$entry" || return 1
            fi
        done
    fi
}

clear_work() {
    if [[ "$interrupted_action" = clean ]]; then
        if exists "$clean_backup"; then
            rmdir -- "$clean_backup" || return 1
        fi
        rm -rf -- "$fresh_data" || return 1
        rm -f -- "$work/backup-name" || return 1
    fi
    rm -rf -- "$work/next" "$work/previous" "$work/tmp" "$work/npm" "$work/cache" "$work/uploaded" || return 1
    rm -f -- "$work/action" "$work/site-file" || return 1
    rmdir -- "$work"
}

finish_on_error() {
    local result=$?
    if (( result != 0 )); then
        printf 'Cloud %s stopped during %s.\n' "$action" "$step" >&2
        if ! restore_previous || ! clear_work; then
            printf 'Run sh dots-cloud.sh recover for this site to finish recovery in %s.\n' "$work" >&2
        fi
    fi
    if (( result == change_requested || result == guided_stop )); then
        result=2
    fi
    exit "$result"
}

apply_plan() {
    if [[ "$action" = recover ]]; then
        restore_previous
        clear_work
        printf '%s\n' 'Recovery complete.'
        return "$guided_stop"
    fi

    mkdir -m 700 -- "$work"
    interrupted_action=$action
    step='preparation'
    trap finish_on_error EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    printf '%s\n' "$action" > "$work/action"
    mkdir -m 700 -- "$next"
    case "$action" in
        install)
            step='dependency installation'
            prepare_release
            ;;
        update|clean)
            step='dependency installation'
            prepare_release "$app/runtime"
            ;;
    esac
    if [[ "$action" != remove ]]; then
        step='publishing site files'
        publish_site_files
    fi
    if [[ "$action" = clean ]]; then
        step='preparing a new database'
        printf '%s\n' "${backup##*/}" > "$work/backup-name"
        mkdir -m 700 -- "$clean_backup" "$fresh_data" "$fresh_data/logs"
        setup_code=$("$node_binary" "$next/src/main.cjs" setup-code "$fresh_data/cloud.sqlite")
        chmod 600 -- "$fresh_data/cloud.sqlite"
        step='replacing the application and data'
        require_cloud_stopped
        mv -T -- "$app" "$clean_backup/app"
        mv -T -- "$data" "$clean_backup/data"
        mv -T -- "$fresh_data" "$data"
        mv -T -- "$next" "$app"
        step='saving the previous installation'
        publish_backup
    else
        step='copying personal files'
        copy_personal_files
        if [[ "$action" = install ]]; then
            step='data preparation'
            prepare_site_data
        fi
        step='application replacement'
        if [[ "$action" = update ]]; then
            require_cloud_stopped
        fi
        if exists "$app"; then
            mv -T -- "$app" "$work/previous"
        fi
        mv -T -- "$next" "$app"
    fi
    trap - EXIT INT TERM
    clear_work || fail "The application was replaced. Run sh dots-cloud.sh recover for this site to clear $work."

    if [[ "$action" = remove ]]; then
        printf 'Cloud application removed. Database: %s\nLogs: %s\n' "$database" "$logs"
        return
    fi
    screen_title "Dots Cloud $release_version installed"
    printf '%-16s%s\n' 'Site' "$site" 'Web root' "${public_root#"$site/"}/" 'Database' "${database#"$site/"}"
    if [[ "$action" = install || "$action" = clean ]]; then
        if [[ -n "$setup_code" ]]; then
            printf '%-16s%s\n' 'Setup code' "$setup_code"
        else
            printf '%s\n' 'Existing settings kept.'
        fi
    fi
}

review_operation() {
    local parent entry operation apply_label
    local -a choices
    action=$1
    operation=$action
    case "$action" in
        install|update|remove|recover) ;;
        *) fail 'Invalid Cloud operation.' ;;
    esac
    site=$(realpath -m -- "$2")
    check_site_directory "$site"
    set_site_paths
    release_dir=$3
    setup_code=''
    interrupted_action=''
    backup=''

    if exists "$site"; then
        check_owner_directory "$site"
        lock_site
    elif [[ "$action" = install ]]; then
        parent=$(dirname -- "$site")
        [[ -d "$parent" && -w "$parent" && -x "$parent" ]] ||
            fail "Use a site directory under a writable parent: $parent"
    fi
    if exists "$app"; then
        check_app_directory "$app"
    fi

    if exists "$work"; then
        check_recovery
        action=recover
        operation=recover
    elif [[ "$action" = recover ]]; then
        printf 'No interrupted Cloud operation was found in %s.\n' "$site"
        return "$guided_stop"
    elif [[ "$action" = install ]]; then
        if exists "$app/.dots-cloud-release"; then
            read_installed_version "$app"
            screen_title 'Install Dots Cloud'
            printf '%-16s%s\n' 'Site' "$site" 'Installed' "$installed_version"
            choose_menu '' back \
                keep 'Reinstall and keep data' clean 'Clean installation' \
                change 'Change site or user' back 'Back' || return "$guided_stop"
            case "$menu_choice" in
                keep) action=update; operation=reinstall ;;
                clean) action=clean; operation=clean ;;
                change) return "$change_requested" ;;
                back) return "$guided_stop" ;;
            esac
        else
            for entry in "${managed_entries[@]}"; do
                if exists "$app/$entry"; then
                    fail "An existing application file would be replaced: $app/$entry"
                fi
            done
        fi
    elif [[ "$action" = update ]] && ! exists "$app/.dots-cloud-release"; then
        printf 'No Dots Cloud installation was found in %s. Choose install or another site directory.\n' "$site" >&2
        return "$change_requested"
    else
        read_installed_version "$app"
    fi

    if [[ "$action" = install || "$action" = update || "$action" = clean ]]; then
        lock_release
        release_dir=$(realpath -m -- "$release_dir")
        check_release_location "$site" "$release_dir"
        check_release
        check_data_paths
        if [[ "$action" != install && ! -f "$database" ]]; then
            fail "Database not found: $database"
        fi
        if [[ "$action" = clean ]]; then
            check_app_directory "$data"
            backup=$site/dots-cloud-backup-$(date -u +%Y%m%d-%H%M%SZ)-$$
            ! exists "$backup" || fail "The backup destination already exists: $backup"
        fi
    fi
    show_plan "$operation"
    case "$operation" in
        clean) apply_label='Install with a new database' ;;
        reinstall) apply_label='Reinstall and keep data' ;;
        *) apply_label="${operation^}" ;;
    esac
    choices=(ok "$apply_label")
    case "$operation" in
        install|reinstall|clean) choices+=(change 'Change site or user') ;;
    esac
    choose_menu '' back "${choices[@]}" back 'Back' || return "$guided_stop"
    case "$menu_choice" in
        change) return "$change_requested" ;;
        back) return "$guided_stop" ;;
    esac
    require_cloud_stopped
    if [[ -z "${lock_fd:-}" ]]; then
        mkdir -m 755 -- "$site" || fail "Could not create the planned site directory: $site"
        lock_site
    fi
    apply_plan
}

site_state() {
    local site=$1 node_binary=''
    set_site_paths
    if ! exists "$site"; then
        printf '%s\n' empty
    elif [[ ! -d "$site" || ! -O "$site" || ! -r "$site" || ! -x "$site" ]]; then
        printf '%s\n' unavailable
    elif exists "$work"; then
        printf '%s\n' pending
    elif [[ -L "$app" || -L "$data" ]]; then
        printf '%s\n' unavailable
    elif ! exists "$app/.dots-cloud-release"; then
        printf '%s\n' empty
    else
        read_installed_version "$app"
        if [[ ! -d "$app" || ! -O "$app" || ! -f "$app/src/main.cjs" ||
            ! -f "$database" || ! -O "$database" || -L "$database" ]]; then
            printf '%s\n' incomplete "$installed_version"
            return
        fi
        if node_binary=$(type -P node); then
            node_binary=$(realpath -e -- "$node_binary") || node_binary=''
        fi
        printf '%s\n' installed "$installed_version" "$node_binary"
    fi
}

service_node() {
    local site=$1 node_binary
    [[ ! -e "$site/.dots-cloud-install" && ! -L "$site/.dots-cloud-install" ]] ||
        fail 'Run sh dots-cloud.sh recover to finish the interrupted operation before configuring autostart.'
    [[ -d "$site/app" && -O "$site/app" && ! -L "$site/app" &&
        -f "$site/app/.dots-cloud-release" && -f "$site/app/src/main.cjs" &&
        -f "$site/data/cloud.sqlite" && -O "$site/data/cloud.sqlite" && ! -L "$site/data/cloud.sqlite" ]] ||
        fail "No Dots Cloud installation owned by this account was found in $site."
    node_binary=$(type -P node) || fail 'Node.js must be available to the Cloud account.'
    realpath -e -- "$node_binary"
}

unit_argument() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//%/%%}
    printf '"%s"' "$value"
}

make_unit() {
    local site=$1 node_binary=$2
    printf '%s\n' '[Unit]' 'Description=Dots Cloud' 'Wants=network-online.target' 'After=network-online.target' \
        '' '[Service]' 'Type=notify' 'NotifyAccess=all' "User=$account_uid" 'Restart=on-failure'
    printf 'WorkingDirectory=%s/app\n' "${site//%/%%}"
    printf 'ExecStart=%s %s start %s\n' "$(unit_argument ":$node_binary")" \
        "$(unit_argument "$site/app/src/main.cjs")" "$(unit_argument "$site/data/cloud.sqlite")"
    printf '%s\n' '' '[Install]' 'WantedBy=multi-user.target'
}

unit_matches() {
    [[ -f "$unit_path" && -r "$unit_path" && ! -L "$unit_path" ]] &&
        [[ "$(stat -c '%u' -- "$unit_path")" = 0 && "$(< "$unit_path")" = "$1" ]]
}

unit_loaded() {
    local drop_ins
    [[ "$(systemctl show --property=FragmentPath --value "$service_name")" = "$unit_path" &&
        "$(systemctl show --property=User --value "$service_name")" = "$account_uid" ]] &&
        drop_ins=$(systemctl show --property=DropInPaths --value "$service_name") && [[ -z "$drop_ins" ]]
}

service_ready() {
    [[ "$(systemctl is-enabled "$service_name")" = enabled ]] &&
        systemctl is-active --quiet "$service_name"
}

enable_service() (
    local definition=$1
    if ! unit_matches "$definition"; then
        umask 022
        unit_tmp=$(mktemp -d -- /tmp/dots-cloud-service.XXXXXXXX) || return
        trap 'rm -rf -- "$unit_tmp"' EXIT
        printf '%s\n' "$definition" > "$unit_tmp/$service_name" || return
        chmod 644 -- "$unit_tmp/$service_name" || return
        cp -nT -- "$unit_tmp/$service_name" "$unit_path" || return
        unit_matches "$definition" || fail "Could not verify the service file at $unit_path."
    fi

    systemctl daemon-reload || return
    unit_loaded || fail "systemd did not load $unit_path with the selected Cloud user."
    systemctl enable --now "$service_name" || return
    service_ready || fail "Cloud has not reached the active state with persistent autostart. Check $service_name."
)

hosting_autostart() {
    printf 'In your hosting process manager, enable start on boot as %s and run:\n' "$account"
    printf '  %q %q start %q\n' "$2" "$1/app/src/main.cjs" "$1/data/cloud.sqlite"
    printf '%s\n' 'Open /panel through your HTTPS site after Cloud starts.'
}

show_service_command() {
    if [[ "$manager" = "$site/dots-cloud.sh" && "$(pwd -P)" = "$site" ]]; then
        printf '\nAutostart: run sh ./dots-cloud.sh service here as administrator.\n'
    elif [[ "$site" = "$manager_dir" ]]; then
        printf '\nAutostart: run as administrator\n  sh %q service\n' "$manager"
    else
        printf '\nAutostart: run as administrator\n  sh %q service %q\n' "$manager" "$site"
    fi
}

choose_settings() {
    local directory=$site user=$account uid canonical answer issue=''
    while true; do
        screen_title 'Installation target'
        if [[ -n "$issue" ]]; then
            printf '%s\n\n' "$issue"
        fi
        printf 'Site [%s]: ' "$directory"
        IFS= read -r answer || return 1
        directory=${answer:-$directory}
        printf 'Run as [%s]: ' "$user"
        IFS= read -r answer || return 1
        user=${answer:-$user}

        if ! uid=$(id -u -- "$user" 2>/dev/null) || [[ "$uid" = 0 ]]; then
            issue='Choose an existing non-root user.'
            user=$account
            continue
        fi
        if [[ "$uid" = "$EUID" ]]; then
            canonical=$(realpath -m -- "$directory") || return
        elif command -v sudo >/dev/null; then
            canonical=$(sudo -H -u "#$uid" -- realpath -m -- "$directory") || return
        else
            printf 'Run this script from a session of %s to use that account.\n' "$user" >&2
            return 1
        fi
        check_site_directory "$directory"
        check_site_directory "$canonical"
        account=$(id -nu -- "$uid") || return
        account_uid=$uid
        site=$canonical
        return 0
    done
}

refresh_site_state() {
    local output
    local -a state
    site_installation=unavailable
    site_version=''
    site_node=''
    if [[ "$account_uid" = "$EUID" ]]; then
        output=$("$BASH" "$manager" --site-state "$site") || return 0
    else
        output=$(sudo -n -H -u "#$account_uid" -- "$BASH" "$manager" --site-state "$site") || return 0
    fi
    mapfile -t state <<< "$output"
    site_installation=${state[0]}
    site_version=${state[1]:-}
    site_node=${state[2]:-}
}

refresh_service_state() {
    local properties line load_state=''
    service_kind=unavailable
    service_status='systemd unavailable'
    service_active=''
    service_autostart=''
    if [[ ! -d /run/systemd/system ]] || ! command -v systemctl >/dev/null; then
        return 0
    fi
    if ! properties=$(systemctl show --property=LoadState,ActiveState,UnitFileState "$service_name") &&
        [[ "$properties" != *'LoadState=not-found'* ]]; then
        return 0
    fi
    while IFS= read -r line; do
        case "$line" in
            LoadState=*) load_state=${line#*=} ;;
            ActiveState=*) service_active=${line#*=} ;;
            UnitFileState=*) service_autostart=${line#*=} ;;
        esac
    done <<< "$properties"
    if [[ "$load_state" = not-found ]] && ! exists "$unit_path"; then
        service_kind=missing
        service_status='Not registered'
    elif [[ -n "$site_node" ]] && unit_matches "$(make_unit "$site" "$site_node")"; then
        service_kind=owned
        if [[ "$load_state" = loaded ]]; then
            service_status="${service_active:-unknown} (autostart: ${service_autostart:-unknown})"
        else
            service_status="$load_state (autostart setup incomplete)"
        fi
    else
        service_kind=other
        service_status='Existing unit for a different configuration'
    fi
}

change_service_state() {
    local operation=$1 definition
    definition=$(make_unit "$site" "$site_node")
    if ! unit_matches "$definition" || ! unit_loaded; then
        printf 'The loaded %s does not match the selected Cloud installation.\n' "$service_name" >&2
        return 2
    fi
    systemctl "$operation" "$service_name"
}

service_menu() {
    local definition
    local -a choices
    site_node=$(run_as_account "$BASH" "$manager" --service-node "$site")
    [[ "$site_node" = /* && "$site_node" != *[[:cntrl:]]* ]] ||
        fail 'The Cloud account needs a valid path to Node.js.'
    definition=$(make_unit "$site" "$site_node")
    while true; do
        refresh_service_state
        screen_title 'Dots Cloud service'
        printf '%-16s%s\n' 'Site' "$site" 'Run as' "$account" 'Service' "$service_name" 'State' "$service_status"
        choices=()
        case "$service_kind" in
            missing)
                printf '%-16s%s\n' 'Unit file' "$unit_path"
                choices+=(enable 'Create service and start Cloud')
                ;;
            owned)
                if [[ "$service_autostart" != enabled ]]; then
                    choices+=(enable 'Enable autostart and start Cloud')
                fi
                case "$service_active" in
                    active|activating|reloading|refreshing) choices+=(stop 'Stop Cloud') ;;
                    inactive|failed) choices+=(start 'Start Cloud') ;;
                esac
                ;;
        esac
        choose_menu '' back "${choices[@]}" hosting 'Show hosting startup command' back 'Back' || return 0
        case "$menu_choice" in
            enable) enable_service "$definition" || wait_for_menu ;;
            start|stop) change_service_state "$menu_choice" || wait_for_menu ;;
            hosting) hosting_autostart "$site" "$site_node"; wait_for_menu ;;
            back) return 0 ;;
        esac
    done
}

manage_cloud() {
    local -a choices
    while true; do
        refresh_site_state
        if [[ "$site_installation" != installed ]]; then
            return 0
        fi
        refresh_service_state
        screen_title 'Manage Cloud'
        printf '%-16s%s\n' 'Site' "$site" 'Installed' "$site_version" 'Service' "$service_status"
        choices=(status 'Show status')
        if [[ -n "$site_node" ]]; then
            case "$service_kind" in
                missing|owned) choices+=(service 'Manage system service') ;;
                *) choices+=(hosting 'Show hosting startup command') ;;
            esac
            if [[ "$service_kind" != owned || "$service_active" = active ]]; then
                choices+=(restart:telegram:listener 'Restart Telegram listener' restart:tunnel 'Restart tunnel'
                    stop:stream 'Stop Twitch viewing')
            fi
        fi
        choose_menu '' back "${choices[@]}" back 'Back' || return 0
        case "$menu_choice" in
            back) return 0 ;;
            service) show_service_command ;;
            hosting) hosting_autostart "$site" "$site_node" ;;
            status)
                if [[ -z "$site_node" ]]; then
                    printf '%s\n' 'Node.js is unavailable for the Cloud account.'
                elif [[ "$service_kind" != owned || "$service_active" = active ]]; then
                    run_as_account "$site_node" "$site/app/src/main.cjs" status "$site/data/cloud.sqlite" || true
                else
                    printf '%s\n' "$service_status"
                fi
                ;;
            *)
                run_as_account "$site_node" "$site/app/src/main.cjs" "$menu_choice" "$site/data/cloud.sqlite" || true
                ;;
        esac
        wait_for_menu
    done
}

main_menu() {
    local release_status missing installation_status default
    local -a choices
    while true; do
        refresh_site_state
        refresh_service_state
        choices=(download 'Download release')
        default=download
        if exists "$download_work"; then
            release_status='Interrupted download. Choose Download release to recover.'
        elif ! exists "$local_release"; then
            release_status='Missing'
        elif missing=$(missing_release_file "$local_release"); then
            release_status="Incomplete (missing $missing)"
        else
            release_status=$(release_version_label "$local_release")
            case "$site_installation" in
                empty|unavailable|incomplete)
                    choices+=(install 'Install')
                    default=install
                    ;;
                installed) choices+=(install 'Install' update 'Update') ;;
            esac
        fi
        case "$site_installation" in
            empty) installation_status='Not installed' ;;
            installed)
                installation_status=$site_version
                choices+=(manage 'Manage Cloud')
                default=manage
                ;;
            incomplete) installation_status="$site_version (incomplete installation)" ;;
            pending)
                installation_status='Interrupted operation'
                choices+=(recover 'Recover')
                default=recover
                ;;
            *) installation_status='Unavailable for the selected user' ;;
        esac
        screen_title 'Dots Cloud'
        printf '%-16s%s\n' 'Site' "$site" 'Run as' "$account" 'Installed' "$installation_status" \
            'Local release' "$release_status" 'Service' "$service_status"
        choose_menu '' "$default" "${choices[@]}" quit 'Exit' || return 0
        case "$menu_choice" in
            quit) return 0 ;;
            download) "$BASH" "$manager" --download "$site" || wait_for_menu ;;
            manage) manage_cloud ;;
            install|update|recover) run_site_operation "$menu_choice" 1 || wait_for_menu ;;
        esac
    done
}

run_site_operation() {
    local operation=$1 menu=${2:-0} result
    if [[ "$operation" = install && "$site_installation" = unavailable ]]; then
        choose_settings || return 0
    fi
    while true; do
        if run_as_account "$BASH" "$manager" --review "$operation" "$site" "$local_release"; then
            case "$operation" in
                install|update) show_service_command ;;
            esac
            if (( menu )); then
                wait_for_menu
            fi
            return
        else
            result=$?
        fi
        case "$result" in
            "$change_requested") choose_settings || return 0 ;;
            "$guided_stop") return 0 ;;
            *) return "$result" ;;
        esac
    done
}

usage() {
    printf '%s\n' 'Usage: sh dots-cloud.sh [site-directory]' \
        '       sh dots-cloud.sh remove|recover [site-directory]' \
        '       sh dots-cloud.sh service [site-directory]  (administrator)'
}

main() {
    local tool directory mode=guided
    if [[ "${1:-}" = --help || "${1:-}" = -h ]]; then
        usage
        return
    fi
    if (( EUID == 0 )) && [[ "${1:-}" != service ]]; then
        fail 'Run installation as the site user. For systemd, use sh dots-cloud.sh service as administrator.'
    fi
    [[ "$(uname -s)" = Linux && "$(uname -m)" = x86_64 ]] || fail 'Dots Cloud setup requires Linux x86_64.'
    for tool in realpath stat flock; do
        command -v "$tool" >/dev/null || fail "Required by Dots Cloud setup: $tool"
    done

    manager=$(realpath -e -- "$0")
    manager_dir=${manager%/*}
    local_release=$manager_dir/release
    download_work=$manager_dir/.dots-cloud-download
    case "${1:-}" in
        --review)
            [[ "$#" = 4 ]] || fail 'Invalid review arguments.'
            review_operation "$2" "$3" "$4"
            return
            ;;
        --service-node)
            [[ "$#" = 2 ]] || fail 'Invalid service arguments.'
            service_node "$2"
            return
            ;;
        --site-state)
            [[ "$#" = 2 ]] || fail 'Invalid site state arguments.'
            site_state "$2"
            return
            ;;
        --download)
            [[ "$#" = 2 ]] || fail 'Invalid download arguments.'
            download_release "$2"
            return
            ;;
        remove|recover|service)
            mode=$1
            shift
            ;;
        -*)
            usage >&2
            return 2
            ;;
    esac
    if (( $# > 1 )); then
        usage >&2
        return 2
    fi
    directory=${1:-$manager_dir}
    check_site_directory "$directory"
    site=$(realpath -m -- "$directory")
    check_site_directory "$site"
    account=$(id -un)
    account_uid=$EUID
    case "$mode" in
        guided) main_menu ;;
        service)
            if (( EUID != 0 )); then
                show_service_command
                return
            fi
            [[ -d "$site" ]] || fail "Site directory not found: $site"
            account_uid=$(stat -c '%u' -- "$site")
            [[ "$account_uid" != 0 ]] || fail "The site needs a non-root owner: $site"
            account=$(id -nu -- "$account_uid")
            command -v runuser >/dev/null || fail 'runuser is required to check the Cloud account.'
            service_menu
            ;;
        remove|recover)
            choose_settings || return 0
            run_site_operation "$mode"
            ;;
    esac
}

main "$@"
