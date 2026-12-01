#!/bin/sh
# systemd запускает экземпляр службы на одно соединение. Магазин передаёт
# только версию. Адрес релиза и пути задаёт установщик.
set -eu
# util-linux flock разбирает -w с учётом LC_NUMERIC: при ru_RU «0.3» —
# не число, и каждый apply отвечал бы busy. Служба живёт в C-локали, как
# и задано в flycms-update@.service (release/install.sh).
export LC_ALL=C
umask 077
repo=orgflycms/release
state_dir=/var/lib/flycms-update
lock=/run/flycms-install.lock

stable_tag() {
	case "$1" in ''|*[!v0-9.]*) return 1 ;; esac
	[ "${#1}" -le 60 ] && printf '%s\n' "$1" | grep -Eqx 'v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'
}

installed_version() { /usr/local/bin/flycms -version; }

latest_version() {
	url=$(curl --proto '=https' --proto-redir '=https' -fsSIL --max-time 6 -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") || return 1
	tag=${url#"https://github.com/$repo/releases/tag/"}
	stable_tag "$tag" || return 1
	printf '%s\n' "$tag"
}

install_version() {
	work=$(mktemp -d /var/tmp/flycms-update-XXXXXX) || return 23
	curl --proto '=https' --proto-redir '=https' -fsSL --max-time 60 -o "$work/install.sh" \
		"https://raw.githubusercontent.com/$repo/$1/install.sh" || return 23
	# Старый установщик пропускает неизвестный флаг и лишь предупреждает о лицензии.
	grep -Fxq '# flycms-admin-update-v1' "$work/install.sh" || return 23
	FLYCMS_VERSION=$1 /bin/sh "$work/install.sh" --from-admin
}

save_state() {
	printf '%s %s\n' "$1" "$2" >"$state_dir/state.new"
	mv -f "$state_dir/state.new" "$state_dir/state"
}

serve() {
	# После строки клиент закрывает запись. Ограничиваем и размер, и время.
	request=$(timeout 5 head -c 80) || { echo invalid; return; }
	case "$request" in
	status|check) ;;
	'apply '*) stable_tag "${request#apply }" || { echo invalid; return; } ;;
	*) echo invalid; return ;;
	esac

	exec 9>"$lock"
	case "$request" in
	status|check) flock -sn 9 || { echo busy; return; } ;;
	*) flock -w 0.3 9 || { echo busy; return; } ;;
	esac
	if [ "$request" = status ]; then
		if [ ! -f "$state_dir/state" ]; then echo idle; return; fi
		# Обрезанный или пустой файл (диск кончился в save_state) — не повод
		# молча выйти под set -e: показываем idle, как до первого запуска.
		state=idle target=
		read -r state target <"$state_dir/state" || true
		[ -n "$state" ] || state=idle
		# Свободная блокировка и running означают прерванную установку.
		[ "$state" != running ] || state=interrupted
		if [ -n "$target" ]; then printf '%s %s\n' "$state" "$target"; else printf '%s\n' "$state"; fi
		return
	fi
	[ "$request" != check ] || flock -u 9
	current=$(installed_version) && stable_tag "$current" || { echo custom; return; }
	target=$(latest_version) || { echo network; return; }
	newest=$(printf '%s\n%s\n' "$current" "$target" | LC_ALL=C sort -V | tail -n 1)
	if [ "$target" = "$current" ] || [ "$target" != "$newest" ]; then
		if [ "$request" = check ]; then echo "current $target"; else echo changed; fi
		return
	fi
	if [ "$request" = check ]; then echo "available $target"; return; fi
	[ "$request" = "apply $target" ] || { echo changed; return; }

	save_state running "$target"
	echo accepted
	# Дальше соединение не нужно. systemd с Accept=yes мог передать его ещё и
	# как fd 3 (LISTEN_FDS): закрываем и убираем, чтобы установщик не унаследовал
	# ни сокет, ни его переменные. Диагностика идёт в journald, а fd 9 остаётся
	# заблокирован до выхода установщика, включая возврат прежнего бинарника.
	exec </dev/null >&2
	exec 3>&- || true
	unset LISTEN_FDS LISTEN_PID LISTEN_FDNAMES
	rc=0
	install_version "$target" || rc=$?
	case "$rc" in
	0) state=done ;;
	21) state=license ;;
	22) state=incompatible ;;
	23) state=refused ;;
	24) state=rolled_back ;;
	25) state=rollback_failed ;;
	*) state=failed ;;
	esac
	save_state "$state" "$target"
}

serve
