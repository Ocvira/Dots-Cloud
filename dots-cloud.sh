#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
	exec bash "$0" "$@"
fi
set +o posix
set -uo pipefail
umask 077

if (( EUID == 0 )); then
	PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
fi
unset CDPATH
cd -P -- "$(dirname -- "$0")" || exit 1
directory=$PWD
uid=$(stat -c %u .) || exit 1
owner=$(id -nu "$uid") || exit 1
archive=https://github.com/Ocvira/Dots-Cloud/releases/latest/download/dots-cloud.tar.gz
files=(LICENSE en.json package.json src/main.cjs src/mcp.cjs src/reports.cjs src/store.cjs src/text.cjs)
space=100

# Only systemd administration runs with the caller's elevated privileges.
account_error=
if [[ $directory/ == */public/* ]]; then
	account_error="Use a private installation directory outside public/."
elif (( uid == 0 )); then
	account_error="Use a directory owned by a non-root account."
elif (( EUID != 0 && EUID != uid )); then
	account_error="Open this menu as $owner or as administrator."
elif (( EUID == 0 )) && ! command -v runuser >/dev/null; then
	account_error="Install runuser or open this menu as $owner."
fi

as_owner() {
	[[ -z $account_error ]] || return 1
	if (( EUID == 0 )); then
		runuser -u "$owner" -- "$@"
	else
		"$@"
	fi
}

interactive=false
cursor_hidden=false
white= gray= green= yellow= red= reset= selected=
if [[ -t 0 && -t 1 && ${TERM:-dumb} != dumb ]]; then
	interactive=true
	selected=$'\033[7m'
	reset=$'\033[0m'
	if [[ -z ${NO_COLOR:-} ]]; then
		white=$'\033[97m'
		gray=$'\033[90m'
		green=$'\033[32m'
		yellow=$'\033[33m'
		red=$'\033[31m'
	fi
fi

restore_cursor() {
	if $cursor_hidden; then
		printf '\033[?25h'
		cursor_hidden=false
	fi
}
trap restore_cursor EXIT

divider() {
	local rule
	printf -v rule '%56s' ''
	rule=${rule:0:${COLUMNS:-56}}
	printf '%s%s%s\n' "$gray" "${rule// /─}" "$reset"
}

screen() {
	if $interactive; then
		printf '\033[2J\033[H'
	fi
	if [[ ${3:-} == ruled ]]; then
		printf '%s%s%s%s%s\n' "$white" "$1" "$green" "${2:+ $2}" "$reset"
		divider
	else
		printf '%s %s%s%s\n\n' "$1" "$green" "${2:-}" "$reset"
	fi
}

field() {
	printf '%-16s %s%s%s\n' "$1" "${3-$green}" "$2" "$reset"
}

problem() {
	printf '\n%s%s%s\n' "$red" "$1" "$reset" >&2
	return 1
}

pause() {
	printf '\n'
	read -r -p 'Press Enter to continue' || exit 0
}

# Each pair is an action and its label. Esc always takes the safe way out.
menu() {
	local -a actions=() labels=()
	local width=18 row=0 cancel=0 i key rule count
	while (( $# )); do
		case "$1" in
			back|exit|later|cancel) cancel=${#actions[@]} ;;
		esac
		actions+=("$1")
		labels+=("$2")
		if (( ${#2} > width )); then
			width=${#2}
		fi
		shift 2
	done
	count=${#labels[@]}
	printf '\n'
	if ! $interactive; then
		for ((i=0; i<count; i++)); do
			printf '  %d. %s\n' "$((i+1))" "${labels[i]}"
		done
		while read -r -p 'Choose a number: ' key; do
			if [[ $key =~ ^[1-9]$ ]] && (( key <= count )); then
				choice=${actions[key-1]}
				return
			fi
		done
		exit 0
	fi

	printf -v rule '%*s' "$((width+4))" ''
	rule=${rule// /─}
	trap 'exit 130' INT
	cursor_hidden=true
	printf '\033[?25l'
	printf '  ┌%s┐\n' "$rule"
	while true; do
		for ((i=0; i<count; i++)); do
			if (( i == row )); then
				printf '  │ %s %-*s %s │\n' "$selected" "$width" "${labels[i]}" "$reset"
			else
				printf '  │  %-*s  │\n' "$width" "${labels[i]}"
			fi
		done
		printf '  └%s┘\n' "$rule"
		IFS= read -rsn1 key || exit 0
		if [[ $key == $'\033' ]]; then
			if ! IFS= read -rsn2 -t 0.2 key; then
				row=$cancel
				break
			fi
			case "$key" in
				'[A'|'OA') row=$(((row+count-1)%count)) ;;
				'[B'|'OB') row=$(((row+1)%count)) ;;
			esac
		elif [[ -z $key ]]; then
			break
		fi
		printf '\033[%dA' "$((count+1))"
	done
	printf '\033[%dA\033[J' "$((count+2))"
	restore_cursor
	trap - INT
	choice=${actions[row]}
}

node_ready() {
	command -v node >/dev/null || return 1
	as_owner node -e '
		let [major, minor] = process.versions.node.split(".").map(Number);
		process.exitCode = major < 24 || (major === 24 && minor < 5) ? 1 : 0;
	'
}

has_release_files() {
	local file
	[[ -d $1 && ! -L $1 && ! -L $1/src ]] || return 1
	for file in "${files[@]}"; do
		[[ -f $1/$file && ! -L $1/$file ]] || return 1
	done
}

release_version() {
	as_owner node -e '
		let pkg;
		try {
			pkg = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8"));
		} catch (error) {
			console.error(error.message);
			process.exit(1);
		}
		if (pkg?.name !== "dots-cloud" || typeof pkg.version !== "string" || !/^1\.1\.\d+(-[\w.-]+)?$/.test(pkg.version)) {
			process.exit(1);
		}
		console.log(pkg.version);
	' "$1/package.json"
}

download_release() {
	local tool
	screen 'Download Dots Cloud' 'from GitHub'
	field 'Destination' "$directory/release/"
	for tool in curl tar gzip; do
		if ! command -v "$tool" >/dev/null; then
			problem "Install $tool first."
			return 1
		fi
	done
	if [[ -L release || ( -e release && ! -d release ) ]]; then
		problem 'Expected a regular directory at release/.'
		return 1
	fi
	printf '\nDownloading the latest release...\n'
	fetch_release
}

fetch_release() (
	local version
	tmp=$(as_owner mktemp -d ./.dots-download-XXXXXXXX) || return 1
	# Keep the old source if an interruption prevents restoring its name.
	trap 'restore_cursor
	if [[ -d $tmp/previous ]]; then
		if [[ ! -e release && ! -L release ]]; then
			as_owner mv -T -- "$tmp/previous" release
		fi
		if [[ -d $tmp/previous ]]; then
			problem "Previous release kept in $directory/$tmp/previous/"
			exit 1
		fi
	fi
	as_owner rm -rf -- "$tmp"' EXIT

	if ! as_owner curl --fail --location --proto '=https' --output "$tmp/release.tar.gz" "$archive"; then
		problem 'Download failed. You can upload Dots Cloud 1.1 to release/.'
		return 1
	fi
	as_owner mkdir "$tmp/release" || return 1
	as_owner tar -xzf "$tmp/release.tar.gz" -C "$tmp/release" --no-same-owner -- "${files[@]}" || return 1
	if ! has_release_files "$tmp/release" || ! version=$(release_version "$tmp/release"); then
		problem 'Expected a Dots Cloud 1.1 release.'
		return 1
	fi

	if [[ -d release ]]; then
		field 'Local release' "$source_label" "$source_color"
		field 'GitHub release' "$version"
		printf '\nReplace the contents of release/?\n'
		printf 'This removes local edits in release/. The installed app stays unchanged.\n'
		menu cancel Cancel replace 'Replace release/'
		[[ $choice == replace ]] || return 0
		as_owner mv -T -- release "$tmp/previous" || return 1
	fi
	as_owner mv -T -- "$tmp/release" release || return 1
	if [[ -d $tmp/previous ]]; then
		as_owner rm -rf -- "$tmp/previous" || return 1
	fi
	printf '\nDots Cloud %s is ready in release/.\n' "$version"
	pause
)

port_available() {
	as_owner node -e '
		let server = require("node:net").createServer();
		server.on("error", error => {
			console.error(error.code === "EADDRINUSE" ? "Port " + error.port + " is in use." : error.message);
			process.exitCode = 1;
		});
		server.listen(Number(process.argv[1]), "127.0.0.1", () => {
			console.log(server.address().port);
			server.close();
		});
	' "$1"
}

valid_port() {
	[[ $1 =~ ^[1-9][0-9]{3,4}$ ]] && (( $1 >= 1024 && $1 <= 65535 ))
}

ask_port() {
	local suggested=$1 input prompt
	chosen_port=
	divider
	printf '\n%sChoose the local MCP port (1024–65535)%s\n\n' "$white" "$reset"
	# Readline ignores the color sequence when calculating the cursor position.
	printf -v prompt '%-16s \001%s\002' 'MCP port' "$yellow"
	while true; do
		if $interactive; then
			printf '\n\n%sEnter  Continue     Clear + Enter  Back%s\r\033[2A' "$gray" "$reset"
			IFS= read -r -e -i "$suggested" -p "$prompt" input || input=
			printf '%s\033[J' "$reset"
		else
			printf '%-16s [%s] ' 'MCP port' "$suggested"
			IFS= read -r input || return 0
			input=${input:-$suggested}
		fi
		[[ -n $input ]] || return 0
		if ! valid_port "$input"; then
			printf '%sEnter a number from 1024 to 65535.%s\n' "$yellow" "$reset"
		elif port_available "$input" >/dev/null; then
			chosen_port=$input
			return 0
		else
			suggested=$(port_available 0) || return 1
		fi
	done
}

name=${directory##*/}
if [[ $name != dots-cloud && $name != dots-cloud-* ]]; then
	name=dots-cloud-$name
fi
unit=$name.service
unit_file=/etc/systemd/system/$unit

service_state() {
	local info key value load= folder= user= fragment= state=
	service=unavailable
	autostart=
	main_pid=
	if [[ ! -d /run/systemd/system ]] || ! command -v systemctl >/dev/null; then
		return
	fi
	if [[ -n $account_error || ! $unit =~ ^[a-zA-Z0-9._-]+$ ]]; then
		return
	fi
	info=$(systemctl show -p LoadState -p ActiveState -p MainPID -p UnitFileState -p WorkingDirectory -p User -p FragmentPath -- "$unit") || return
	while IFS='=' read -r key value; do
		case "$key" in
			LoadState) load=$value ;;
			ActiveState) state=$value ;;
			MainPID) main_pid=$value ;;
			UnitFileState) autostart=$value ;;
			FragmentPath) fragment=$value ;;
			WorkingDirectory) folder=$value ;;
			User) user=$value ;;
		esac
	done <<< "$info"
	if [[ $load == not-found && ! -e $unit_file && ! -L $unit_file ]]; then
		service=missing
	elif [[ $load == loaded && $folder == "$directory/app" && $user == "$owner" && $fragment == "$unit_file" ]]; then
		service=$state
	else
		service=conflict
	fi
}

# An HTTP reply on a copied port may come from the original directory.
# The reported PID is only compared, never used to send a signal.
check_cloud() {
	local response
	cloud='Unknown'
	if ! response=$(as_owner node -e '
		let request = require("node:http").request({
			host: "127.0.0.1", port: Number(process.argv[1]), method: "HEAD",
			path: "/mcp", signal: AbortSignal.timeout(1500)
		}, response => {
			let pid = response.headers["x-dots-cloud-pid"];
			console.log(response.statusCode === 204 && /^[1-9]\d*$/.test(pid) ? pid : "busy");
			response.resume();
		});
		request.on("error", error => console.log(error.code === "ECONNREFUSED" ? "offline" : "unreachable"));
		request.end();
	' "$configured"); then
		return 1
	fi
	case "$response" in
		offline) cloud=Stopped ;;
		unreachable) cloud='No response' ;;
		busy) cloud='Port in use' ;;
		*)
			if [[ $response =~ ^[1-9][0-9]*$ ]] && as_owner test "app" -ef "/proc/$response/cwd"; then
				cloud=Running
				if [[ $service == active && $response != "$main_pid" ]]; then
					cloud='Different process'
				fi
			else
				cloud='Port in use'
			fi
			;;
	esac
}

show_status() {
	field 'Directory' "$directory"
	if [[ -n $installed ]]; then
		field 'Version' "$installed"
	fi
	field 'Local release' "$source_label" "$source_color"
	if [[ -n $configured ]]; then
		field 'MCP' "http://127.0.0.1:$configured/mcp"
	fi
	if [[ -n $cloud ]]; then
		if [[ $cloud == Running ]]; then
			field 'Status' "$cloud"
		else
			field 'Status' "$cloud" "$yellow"
		fi
	fi
	case "$service" in
		conflict) field 'Name in use' "$unit" "$yellow" ;;
		missing) [[ -z $installed ]] || field 'Service' 'Not configured' "$yellow" ;;
		unavailable) [[ -z $installed ]] || field 'Service' 'systemd unavailable' "$yellow" ;;
		*)
			local color=$yellow
			[[ $service == active ]] && color=$green
			[[ $service == failed ]] && color=$red
			field 'Service' "$unit ($service)" "$color"
			if [[ $autostart == enabled ]]; then
				field 'Autostart' 'Enabled'
			else
				field 'Autostart' "${autostart:-Unknown}" "$yellow"
			fi
			;;
	esac
}

status_details() {
	screen 'Cloud status'
	read_installation
	show_status
	printf '\n'
	field 'Run as' "$owner"
	field 'Configuration' 'data/config.json'
	field 'Logs' 'data/logs/'
	if [[ -n $issue ]]; then
		printf '\n%s%s%s\n' "$yellow" "$issue" "$reset"
	elif [[ $cloud == 'Port in use' ]] && service_stopped; then
		printf '\nPort %s belongs to another listener. Choose a free port in Settings.\n' "$configured"
	elif [[ $cloud == 'No response' || $service == failed || ( $service == active && $cloud != Running ) ]]; then
		printf '\nCloud is not responding as expected. Check Logs.\n'
	fi
	pause
}

create_service() {
	local node_path
	node_path=$(command -v node) || return
	if [[ ! $directory =~ ^/[a-zA-Z0-9._/-]+$ || ! $owner =~ ^[a-zA-Z0-9_-]+$ || ! $node_path =~ ^/[a-zA-Z0-9._/-]+$ ]]; then
		printf 'Use only letters, digits, dot, dash or underscore in paths and account names.\n'
		return 1
	fi
	screen 'Automatic startup'
	printf 'Start Cloud now and on every boot?\n\n'
	field 'Service file' "$unit_file"
	field 'Run as' "$owner"
	field 'Directory' "$directory/app"
	field 'Command' "$node_path src/main.cjs start"
	menu create 'Create and start service' later 'Later'
	[[ $choice == create ]] || return 0

	service_state
	if [[ $service != missing || $EUID != 0 ]]; then
		problem "Cannot create $unit. Check the name and administrator rights."
		return 1
	fi
	port_available "$configured" >/dev/null || return
	(
		umask 022
		set -C
		cat > "$unit_file" <<EOF
[Unit]
Description=Dots Cloud ($name)
After=network.target

[Service]
Type=exec
User=$owner
WorkingDirectory=$directory/app
ExecStart=$node_path src/main.cjs start
UMask=0077

[Install]
WantedBy=multi-user.target
EOF
	) || return
	systemctl daemon-reload || return 1
	manage_service enable --now
}

service_exists() {
	[[ $service != missing && $service != conflict && $service != unavailable ]]
}

service_stopped() {
	! service_exists || [[ $service == inactive || $service == failed ]]
}

manage_service() {
	local action=$1 attempt
	service_state
	if (( EUID != 0 )) || ! service_exists; then
		problem "Cannot manage $unit in this directory."
		return 1
	fi
	if [[ $action == start ]]; then
		port_available "$configured" >/dev/null || return 1
	fi
	systemctl "$@" -- "$unit" || return 1
	if [[ $action == start || $action == restart || ${2:-} == --now ]]; then
		for attempt in {1..10}; do
			service_state
			check_cloud || return 1
			[[ $service == active && $cloud == Running ]] && return 0
			[[ $service == failed || $cloud != Stopped ]] && break
			sleep 0.3
		done
		problem 'Could not confirm startup. Check Status and Logs.'
		return 1
	fi
	return 0
}

service_menu() {
	service_state
	screen 'System service'
	field 'Unit' "$unit_file"
	field 'Run as' "$owner"
	if ! service_exists; then
		problem 'No matching service for this directory.'
		return 1
	fi
	field 'State' "$service"
	field 'Autostart' "$autostart"
	if [[ $autostart == enabled ]]; then
		menu disable 'Disable autostart' back Back
	else
		menu enable 'Enable autostart' back Back
	fi
	[[ $choice == back ]] || manage_service "$choice"
}

prepare_app() (
	tmp=$(as_owner mktemp -d "$directory/.dots-install-XXXXXXXX") || return
	trap 'as_owner rm -rf -- "$tmp"' EXIT
	as_owner mkdir -m 700 "$tmp/app" || return
	(cd release && as_owner cp --parents -- "${files[@]}" "$tmp/app/") || return
	as_owner npm install --prefix "$tmp/app" --cache "$tmp/npm" --omit=dev --ignore-scripts --no-audit --no-fund || return
	as_owner mv -T -- "$tmp/app" app
)

check_requirements() {
	local folder available
	if ! as_owner test -w .; then
		problem "$owner needs write access to $directory."
		return 1
	fi
	for folder in data data/logs; do
		[[ -e $folder || -L $folder ]] || continue
		if [[ ! -d $folder || -L $folder || $(stat -c '%u %a' "$folder") != "$uid 700" ]]; then
			problem "Use a private $folder/ directory owned by $owner (0700)."
			return 1
		fi
	done
	node_version=$(as_owner node --version) || return 1
	if [[ -n $installed ]]; then
		return 0
	fi
	if ! command -v npm >/dev/null; then
		problem 'Install npm and run this menu again.'
		return 1
	fi
	available=$(df -k --output=avail -- .) || return 1
	free_mib=$(( ${available##*$'\n'} / 1024 ))
}

show_space() {
	if (( free_mib >= 1024 )); then
		field 'Free space' "$((free_mib/1024)) GiB"
	else
		field 'Free space' "$free_mib MiB"
	fi
	field 'Recommended' "$space MiB"
	if (( free_mib < space )); then
		printf '%sLow disk space. Installation may fail.%s\n' "$yellow" "$reset"
	fi
}

save_port() {
	local action=init
	if [[ -n $configured ]]; then
		action=set-port
	fi
	as_owner node app/src/main.cjs "$action" "$chosen_port" || return 1
	configured=$chosen_port
}

install_cloud() {
	local version=${installed:-$source_version} suggested=$configured chosen_port node_version free_mib action=Install
	if [[ -n $installed ]]; then
		action='Finish setup'
	fi
	check_requirements || return 1
	if [[ -z $suggested ]]; then
		suggested=$(port_available 0) || return 1
	fi
	while true; do
		screen 'Set up Dots Cloud' "$version" ruled
		field 'Directory' "$directory"
		field 'Run as' "$owner"
		printf '\n'
		field 'Node.js' "$node_version"
		if [[ -z $installed ]]; then
			field 'npm' 'Available'
			show_space
		fi
		ask_port "$suggested" || return 1
		[[ -n $chosen_port ]] || return 0
		screen 'Dots Cloud' "$version" ruled
		field 'Directory' "$directory"
		field 'Run as' "$owner"
		field 'MCP' "http://127.0.0.1:$chosen_port/mcp"
		printf '\n'
		if [[ -z $installed ]]; then
			field 'Install' 'release/ → app/'
			show_space
		else
			field 'Keep' 'app/ (already installed)'
		fi
		if [[ -z $configured ]]; then
			field 'Create' 'data/config.json'
		elif [[ $configured == "$chosen_port" ]]; then
			field 'Keep settings' 'data/config.json'
		else
			field 'Change port' "data/config.json ($configured → $chosen_port)"
		fi
		field 'Logs' 'data/logs/'
		divider
		printf '\n%sApply these settings?%s\n' "$white" "$reset"
		menu apply "$action" edit 'Change settings' cancel Cancel
		[[ $choice != cancel ]] || return 0
		suggested=$chosen_port
		if [[ $choice == apply ]] && port_available "$chosen_port" >/dev/null; then
			break
		fi
	done

	screen 'Installing Dots Cloud' "$version"
	if [[ -z $installed ]]; then
		printf 'Installing files and dependencies as %s...\n' "$owner"
		if ! prepare_app; then
			problem 'Installation failed. Correct the error above and select Install again.'
			return 1
		fi
		installed=$version
	fi
	if [[ $chosen_port != "$configured" ]]; then
		if ! save_port; then
			if [[ -e data/config.json ]]; then
				problem 'Check data/config.json and reopen Settings to change the port.'
			else
				problem 'Application files are in app/. Choose Finish setup after fixing the error.'
			fi
			return 1
		fi
	elif [[ ! -d data/logs ]]; then
		as_owner mkdir -m 700 data/logs || return 1
	fi

	service_state
	if [[ $service == missing && $EUID == 0 ]]; then
		create_service || return 1
	fi
	service_state
	check_cloud || return 1
	screen 'Dots Cloud installed' "$version"
	show_status
	if [[ $cloud == Stopped ]] && service_stopped; then
		if ! service_exists; then
			printf '\nChoose Run in terminal to start Cloud.\n'
		elif (( EUID == 0 )); then
			printf '\nChoose Start to run the service.\n'
		fi
	fi
	if [[ $service == missing && $EUID != 0 ]]; then
		printf 'An administrator can set up automatic startup from this menu.\n'
	fi
	pause
}

change_port() {
	local chosen_port suggested=$configured
	screen 'Cloud settings' '' ruled
	field 'Directory' "$directory"
	field 'Current port' "$configured"
	if [[ $cloud == 'Port in use' ]]; then
		suggested=$(port_available 0) || return 1
	fi
	ask_port "$suggested" || return 1
	[[ -n $chosen_port && $chosen_port != "$configured" ]] || return 0
	printf '\n%sSave MCP port %s?%s\n' "$white" "$chosen_port" "$reset"
	menu save Save cancel Cancel
	[[ $choice == save ]] || return 0
	service_state
	check_cloud || return 1
	if ! service_stopped || [[ $cloud == Running ]]; then
		problem 'Stop Cloud before changing the port.'
		return 1
	fi
	port_available "$chosen_port" >/dev/null || return 1
	save_port || return 1
	pause
}

show_logs() {
	screen 'Cloud logs'
	field 'Directory' "$directory/data/logs/"
	if [[ -L data || -L data/logs ]]; then
		problem 'Expected local log files in data/logs/.'
		return 1
	fi
	local -a days=(data/logs/????-??-??.jsonl)
	local file=${days[-1]}
	if [[ -L $file ]]; then
		problem 'Expected a regular log file.'
		return 1
	elif [[ ! -f $file ]]; then
		printf '\nNo log entries yet.\n'
	else
		field 'Latest log' "${file##*/} (UTC)"
		printf '\n'
		as_owner tail -n 30 -- "$file" | as_owner node -e '
			let rows = require("node:fs").readFileSync(0, "utf8").trim().split("\n");
			for (let row of rows) {
				if (!row) {
					continue;
				}
				try {
					let {at, level, source, operation, message, error} = JSON.parse(row),
						detail = message ?? error?.message ?? "";
					console.log(at.slice(11, 19), level.padEnd(6), source, operation, JSON.stringify(detail).slice(1, -1));
				} catch (error) {
					console.error(error.message, JSON.stringify(row));
				}
			}
		' || return 1
	fi
	pause
}

read_installation() {
	installed=
	configured=
	cloud=
	source_version=
	source_label='Not checked'
	source_color=$yellow
	issue=$account_error
	node_available=false
	service_state
	[[ -z $issue ]] || return 0
	if ! node_ready; then
		issue="Install Node.js 24.5 or later for $owner."
		return 0
	fi
	node_available=true
	source_label='Not downloaded'
	if [[ -e release || -L release ]]; then
		if has_release_files release && source_version=$(release_version release); then
			source_label=$source_version
			source_color=$green
		else
			source_label='Incomplete or incompatible'
		fi
	fi
	if [[ -e app || -L app ]]; then
		if ! has_release_files app || ! installed=$(release_version app); then
			issue='Check app/. Its files are incomplete or belong to another version.'
			return 0
		fi
	fi
	if [[ -L data || ( -e data && ! -d data ) || -L data/config.json ]]; then
		issue='Use a private data/ directory and a regular data/config.json file.'
	elif [[ -e data/config.json ]]; then
		if [[ ! -f data/config.json ]] || ! configured=$(as_owner node -e '
			try {
				let {port} = require("./data/config.json");
				if (Number.isInteger(port)) {
					console.log(port);
				}
			} catch (error) {
				console.error(error.message);
				process.exitCode = 1;
			}
		') || ! valid_port "$configured"; then
			configured=
			issue='Check the port in data/config.json.'
		elif [[ -n $installed ]]; then
			check_cloud
		fi
	fi
}

main_menu() {
	local -a options=()
	screen 'Dots Cloud'
	read_installation
	show_status
	if [[ -n $issue ]]; then
		printf '\n%s%s%s\n' "$yellow" "$issue" "$reset"
		if service_exists; then
			options+=(status Status)
		fi
	elif [[ -z $installed ]]; then
		if [[ -n $source_version ]]; then
			options+=(install 'Install Dots Cloud')
		else
			printf '\nDownload a release or upload the files to release/.\n'
		fi
	elif [[ -z $configured ]]; then
		printf '\nApplication files are installed. Finish setup to select the MCP port.\n'
		options+=(install 'Finish setup')
	else
		options+=(status Status)
		if service_stopped && [[ $cloud != Running ]]; then
			if [[ $cloud == 'Port in use' ]]; then
				printf '\nChoose another MCP port in Settings.\n'
			elif [[ $cloud == Stopped ]] && ! service_exists; then
				options+=(run 'Run in terminal')
			elif [[ $cloud == Stopped && $EUID == 0 ]]; then
				options+=(start Start)
			fi
			options+=(settings Settings)
		fi
		if (( EUID == 0 )); then
			if [[ $service == active ]]; then
				options+=(restart Restart)
			fi
			if [[ $service == missing && $cloud == Stopped ]]; then
				options+=(create 'Create and start service')
			elif service_exists; then
				options+=(service Service)
			fi
		elif [[ $service != unavailable && $service != conflict ]]; then
			printf '\nOpen this menu as administrator to manage the service.\n'
		fi
		if [[ $cloud == Running ]] && service_stopped; then
			printf '\nPress Ctrl+C in the original terminal to stop Cloud.\n'
		fi
	fi

	if (( EUID == 0 )) && ! service_stopped; then
		options+=(stop Stop)
	fi
	if $node_available && [[ -d data/logs || -n $installed ]]; then
		options+=(logs Logs)
	fi
	$node_available && options+=(download 'Download release')
	menu "${options[@]}" exit Exit
}

while true; do
	main_menu
	case "$choice" in
		download) download_release ;;
		install) install_cloud ;;
		status) status_details ;;
		settings) change_port ;;
		create) create_service ;;
		service) service_menu ;;
		start|stop|restart) manage_service "$choice" ;;
		logs) show_logs ;;
		run)
			screen 'Dots Cloud' "$installed"
			printf 'Press Ctrl+C to stop Cloud.\n\n'
			as_owner node app/src/main.cjs start
			;;
		exit) exit 0 ;;
	esac || pause
done
