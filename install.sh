#!/bin/sh
# flycms-admin-update-v1
# flycms — установка и обновление:
# curl -fsSL https://raw.githubusercontent.com/orgflycms/release/main/install.sh | sudo sh
# Вызов main стоит последним: оборванный конвейер не выполнит часть установки.

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
warn() { printf '\033[33m  %s\033[0m\n' "$1" >&2; }
die() { warn "Ошибка: $1"; exit 1; }

# Версия Postgres для первой установки: её установщик ставит на сервер без
# Postgres, а сервер старше — отказ. Обновлению она не указ: что нужно новой
# версии магазина, знает её бинарник (check_postgres).
pg=18

# Публичный адрес сайта продавца: из него — API маркетплейса и ссылки
# на покупку лицензии. Хост переопределяется FLYCMS_SITE_URL.
site_url=${FLYCMS_SITE_URL:-https://flycms.com}
site_url=${site_url%/}

# Базовый выпуск: миграции до него сведены в одну, и версии новее обновляют
# магазин только начиная с него. Пара к sqldb.BaseRelease в engine: меняются
# вместе. Движок такому магазину откажет и сам, но уже после остановки
# службы и копии базы — а причина осталась бы в журнале.
base=v0.2.0

select_arch() {
	case "$1" in
	x86_64 | amd64) printf '%s\n' amd64 ;;
	aarch64 | arm64) printf '%s\n' arm64 ;;
	*) return 1 ;;
	esac
}

supported_system() {
	case "$1:$2:$3" in
	debian:12:bookworm | debian:13:trixie | ubuntu:22.04:jammy | ubuntu:24.04:noble) return 0 ;;
	*) return 1 ;;
	esac
}

checksum_for_asset() {
	# Разбираем только точное имя: чужие пути и повторные строки недопустимы.
	awk -v asset="$2" '
		$2 == asset || $2 == "*" asset {
			count++
			if (NF != 2 || length($1) != 64 || $1 ~ /[^0-9a-fA-F]/) bad = 1
			hash = tolower($1)
		}
		END { if (count != 1 || bad) exit 1; print hash }
	' "$1"
}

verify_download() {
	expected=$(checksum_for_asset "$1" "$3") || return 1
	actual=$(sha256sum "$2") || return 1
	[ "${actual%% *}" = "$expected" ]
}

generate_token() {
	token=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n') || return 1
	[ "${#token}" = 32 ] || return 1
	case "$token" in *[!0-9a-f]*) return 1 ;; esac
	printf '%s\n' "$token"
}

env_has() { grep -Eq "^[[:space:]]*$2[[:space:]]*=" "$1"; }

env_value() {
	# Не исполняем файл от root: DSN с амперсандом тоже остаётся строкой.
	awk -v key="$2" -v fallback="$3" '
		$0 ~ "^[[:space:]]*" key "[[:space:]]*=" {
			value = $0
			sub(/^[^=]*=[[:space:]]*/, "", value)
			sub(/[[:space:]]*$/, "", value)
			quote = substr(value, 1, 1)
			if ((quote == "\"" || quote == sprintf("%c", 39)) && substr(value, length(value), 1) == quote)
				value = substr(value, 2, length(value) - 2)
			found = 1
		}
		END { if (found) print value; else print fallback }
	' "$1"
}

ensure_env() {
	env_has "$1" "$2" || printf '\n%s=%s\n' "$2" "$3" >>"$1"
}

normalize_host() {
	case "$1" in '' | *[[:space:]]*) return 1 ;; esac
	value=$(printf '%s' "$1" | sed 's#^[^:]*://##;s#/*$##')
	[ -n "$value" ] || return 1
	printf '%s\n' "$value"
}

prepare_settings() {
	if [ ! -f "$envfile" ]; then
		host=$(normalize_host "${FLYCMS_HOST:-$(ask 'Домен или публичный IP магазина' "$guess")}") || die "в адресе не должно быть пробелов и переводов строк"
		install_token=$(generate_token) || die "не получить случайный код из /dev/urandom"
		(umask 077; printf 'FLYCMS_HOST=%s\nFLYCMS_INSTALL_TOKEN=%s\n' "$host" "$install_token" >"$envfile")
		[ "$tty_ok" = true ] || warn "Адрес можно изменить в FLYCMS_HOST в $envfile, затем — в настройках магазина."
	fi
	ensure_env "$envfile" FLYCMS_DSN "${FLYCMS_DSN:-postgres:///$user?host=/run/postgresql&sslmode=disable}"
	ensure_env "$envfile" FLYCMS_FILES "$dir/files"
	ensure_env "$envfile" FLYCMS_PLUGINS "$dir/plugins"
	ensure_env "$envfile" FLYCMS_THEME "$dir/theme"
	ensure_env "$envfile" FLYCMS_SITE_URL "$site_url"
	ensure_env "$envfile" FLYCMS_MARKETPLACE "$site_url/api/v1"
	ensure_env "$envfile" FLYCMS_ADDR "${FLYCMS_ADDR:-:80}"
	ensure_env "$envfile" FLYCMS_TLS_ADDR "${FLYCMS_TLS_ADDR-:443}"
	host=$(env_value "$envfile" FLYCMS_HOST '')
	host=$(normalize_host "${host:-$guess}") || die "проверьте пробелы и переводы строк в FLYCMS_HOST"
}

print_install_link() {
	install_token=$(env_value "$envfile" FLYCMS_INSTALL_TOKEN '')
	[ -z "$install_token" ] || printf '\n    Установка: %s://%s/install?token=%s\n    Если магазин уже настроен, эта ссылка не нужна.\n' "$scheme" "$host" "$install_token"
}

# site_scheme — ссылки установщика: без TLS-порта магазин слушает http.
site_scheme() {
	if [ -n "${1:-}" ]; then printf https; else printf http; fi
}

listen_url() {
	set -- "$1" "${2:-:80}"
	listen_host=${2%:*}
	listen_port=${2##*:}
	case "$listen_port" in '' | *[!0-9]*) return 1 ;; esac
	[ "$listen_port" -ge 1 ] && [ "$listen_port" -le 65535 ] || return 1
	case "$listen_host" in
	'' | 0.0.0.0) listen_host=127.0.0.1 ;;
	'[::]') listen_host='[::1]' ;;
	\[*\]) case "$listen_host" in *[!0-9a-fA-F:.\[\]]*) return 1 ;; esac ;;
	*:*) return 1 ;;
	*) case "$listen_host" in *[!a-zA-Z0-9._-]*) return 1 ;; esac ;;
	esac
	[ "$2" != "$listen_port" ] || return 1
	printf '%s://%s:%s\n' "$1" "$listen_host" "$listen_port"
}

expired_backups() {
	# Метка подтверждает происхождение пары; чужие и незавершённые копии не трогаем.
	for marker in "$1"/*.installer-backup; do
		[ -f "$marker" ] && [ ! -L "$marker" ] || continue
		stem=${marker##*/}
		stem=${stem%.installer-backup}
		printf '%s\n' "$stem" | grep -Eq '^[0-9]{8}T[0-9]{6}Z-[A-Za-z0-9][A-Za-z0-9._+-]*$' || continue
		[ "$(cat "$marker")" = flycms-install-backup-v1 ] || continue
		[ -f "$1/$stem.sql.gz" ] && [ ! -L "$1/$stem.sql.gz" ] || continue
		[ -f "$1/$stem.flycms" ] && [ ! -L "$1/$stem.flycms" ] || continue
		printf '%s\n' "$stem"
	done | LC_ALL=C sort -r | awk 'NR > 5'
}

service_responds() {
	systemctl is-active --quiet flycms || return 1
	pid=$(systemctl show --property=MainPID --value flycms) || return 1
	case "$pid" in '' | 0 | *[!0-9]*) return 1 ;; esac
	# Одного ответа HTTP мало: на том же адресе может отвечать чужой nginx.
	listeners=$(ss -Hltnp "sport = :$health_port") || return 1
	printf '%s\n' "$listeners" | grep -Fq "pid=$pid," || return 1
	health_reply=$(curl -sSk --noproxy '*' --max-time 3 -D - -o /dev/null -w '\nflycms_status:%{http_code}\n' "$health_url/") || return 1
	code=$(printf '%s\n' "$health_reply" | sed -n 's/^flycms_status://p' | tail -n 1)
	case "$code" in
	200 | 301 | 302 | 303 | 307 | 308 | 401 | 403) return 0 ;;
	# Выпуски v0.8.x без ключа отвечают 503 с этим заголовком — процесс готов.
	503) printf '%s\n' "$health_reply" | grep -Eiq '^X-Flycms-License: required[[:space:]]*$' ;;
	*) return 1 ;;
	esac
}

# Служба падает сразу после запуска: systemd исчерпал попытки (failed) или
# уже трижды перезапустил её по Restart=always с начала ожидания. Считаем от
# значения на старте ожидания: остановка из паузы между перезапусками
# счётчик NRestarts не обнуляет (systemd 252). Долгая миграция сюда не
# попадает: процесс при ней жив и перезапусков нет.
restart_count() {
	restarts=$(systemctl show --property=NRestarts --value flycms 2>/dev/null) || restarts=
	case "$restarts" in '' | *[!0-9]*) return 1 ;; esac
}

service_crashing() {
	if systemctl is-failed --quiet flycms; then return 0; fi
	restart_count || return 1
	[ "$restarts" -ge $((restarts_base + 3)) ]
}

wait_ready() {
	crashed=false
	restarts_base=0
	if restart_count; then restarts_base=$restarts; fi
	deadline=$(($(date +%s) + 300))
	while [ "$(date +%s)" -lt "$deadline" ]; do
		if service_responds; then return 0; fi
		# Ждать все 300 секунд падающую службу — пять минут простоя магазина.
		if service_crashing; then
			crashed=true
			return 1
		fi
		sleep 1
	done
	return 1
}

finish_install() {
	result=$?
	trap - 0
	trap '' HUP INT TERM
	rm -f -- "$bin.new" || warn "не удалось убрать $bin.new"
	rolled_back=false
	rollback_failed=false
	# Падающая служба между перезапусками на миг «активна» — поэтому вместе
	# с активностью смотрим, не застали ли её падения при ожидании.
	if [ "$restore_needed" = true ] && { [ "${crashed:-false}" = true ] || ! systemctl is-active --quiet flycms; }; then
		warn "Новая версия не запустилась. Возвращаю прежний бинарник: $old_binary"
		if [ "${unit_saved:-false}" = true ]; then
			# Прежнему бинарнику — прежний unit: новый мог быть причиной отказа.
			install -o root -g root -m 644 "$unit_prev" "$unit" && systemctl daemon-reload ||
				warn "Прежний unit не возвращён, он сохранён в $unit_prev"
		fi
		if systemctl stop flycms && install -o root -g root -m 755 "$old_binary" "$bin" &&
			systemctl restart flycms && wait_ready; then
			rolled_back=true
			warn "Прежний бинарник возвращён, служба отвечает."
		else
			rollback_failed=true
			warn "Прежнюю службу запустить не удалось. Проверьте journalctl -u flycms -n 50 --no-pager."
		fi
		warn "База автоматически НЕ восстановлена. Дамп до обновления: $dump"
		warn "Восстановление: https://github.com/orgflycms/release/blob/main/docs/update.md#восстановление-базы"
	elif [ "$restore_needed" = true ]; then
		warn "Служба активна: новый бинарник оставлен. Проверьте журнал. Копия базы: $dump"
	elif [ "$resume_needed" = true ]; then
		if ! systemctl start flycms; then
			rollback_failed=true
			warn "Не удалось снова запустить прежнюю службу."
		fi
	fi
	result=$(finish_code "$result")
	exit "$result"
}

# Код возврата для службы обновлений. 23 — отказ до замены бинарника (магазин
# не тронут), 24 — неудачный запуск новой версии, прежняя возвращена, 25 —
# вернуть прежнюю не удалось (магазин может быть недоступен). 21 и 22 — свои
# коды проверки лицензии и совместимости.
finish_code() {
	case "$1" in
	0 | 21 | 22) printf '%s\n' "$1" ;;
	*)
		if [ "${rolled_back:-false}" = true ]; then printf '24\n'
		elif [ "${rollback_failed:-false}" = true ]; then printf '25\n'
		elif [ "${restore_needed:-false}" = false ]; then printf '23\n'
		else printf '%s\n' "$1"
		fi
		;;
	esac
}

backup_before_update() {
	old_version=$("$bin" -version) || die "прежний бинарник не сообщает версию"
	case "$old_version" in '' | *[!a-zA-Z0-9._+-]* | [!a-zA-Z0-9]*) old_version=unknown ;; esac
	stem="$(date -u +%Y%m%dT%H%M%SZ)-$old_version"
	dump="$dir/backup/$stem.sql.gz"
	old_binary="$dir/backup/$stem.flycms"
	for target in "$dump" "$old_binary" "$dir/backup/$stem.installer-backup"; do
		[ ! -e "$target" ] && [ ! -L "$target" ] || die "копия $stem уже существует — повторите позже"
	done
	needed=$(runuser -u "$user" -- psql -X -w --dbname="$dsn" -Atc 'SELECT pg_database_size(current_database()) / 1024') || die "не определить размер базы"
	available=$(df -Pk "$dir/backup" | awk 'NR == 2 {print $4}')
	[ "$available" -gt "$needed" ] || die "недостаточно места для копии: свободно $available КиБ, размер базы $needed КиБ"
	say "Сохраняю базу и прежний бинарник: $dir/backup/$stem"
	install -o root -g root -m 600 "$bin" "$old_binary"
	resume_needed=true
	systemctl stop flycms || die "не остановить службу перед копированием базы"
	# Сжатие делает сам pg_dump: один код возврата, без несжатого файла на диске.
	(umask 077; runuser -u "$user" -- pg_dump -w --no-owner --no-acl -Z 6 --dbname="$dsn" >"$dump") || die "pg_dump завершился ошибкой; бинарник не заменён"
	gzip -t "$dump" || die "резервная копия повреждена; бинарник не заменён"
	chmod 600 "$dump"
	(umask 077; printf '%s\n' flycms-install-backup-v1 >"$dir/backup/$stem.installer-backup")
	restore_needed=true
}

# Unit релиза заменяет установленный: иначе правки unit не доходят до уже
# поставленных магазинов. Обе функции обновление не останавливают: не вышло
# скачать или сохранить прежний файл — остаётся прежний unit.
announce_unit_replace() {
	warn "ВНИМАНИЕ: $unit отличается от unit релиза $version и будет заменён."
	warn "Прежний файл сохранится рядом: $unit_prev"
	warn "Свои настройки службы держите в $unit.d/*.conf (systemctl edit flycms): этот каталог установщик не трогает."
	warn "Прервать — Ctrl+C: до конца отсчёта ничего не изменено. Продолжение через 15 секунд."
	sleep 15
}

replace_unit() {
	[ -n "$unit_new" ] || return 0
	if [ -f "$unit" ]; then
		! cmp -s "$unit_new" "$unit" || return 0
		# Уже сохранённую копию не затираем, а без копии прежний unit не меняем.
		if [ -e "$unit_prev" ] || [ -L "$unit_prev" ] || ! cp -p "$unit" "$unit_prev"; then
			warn "Не сохранить прежний unit в $unit_prev: $unit оставлен без замены."
			return 0
		fi
		unit_saved=true
	fi
	install -o root -g root -m 644 "$unit_new" "$unit" || die "не установить $unit"
}

# older A B: версия A строго старше B.
older() {
	[ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]
}

# Ключ обязателен только выпускам v0.8.x: с v0.9.0 (решение владельца
# 08.12.2026) без ключа магазин работает как бесплатный, до 200 товаров;
# до v0.8.0 — тоже. Своя сборка не вида vX.Y.Z — по правилам новых.
key_required() {
	case "$1" in v[0-9]*.[0-9]*.[0-9]*) ;; *) return 1 ;; esac
	! older "$1" v0.8.0 && older "$1" v0.9.0
}

license_intro() {
	if key_required "$version"; then
		say "Для работы магазина $version нужен лицензионный ключ на домен. Купить: $site_url/pricing"
	else
		say "Ключ лицензии не обязателен: без него магазин работает бесплатно, до 200 товаров. Лицензия снимает лимит: $site_url/pricing"
	fi
}

# Магазин старше базового выпуска на версию новее базовой не обновляется:
# отказ до скачивания, с командами по шагам. Версию не вида vX.Y.Z (своя
# сборка) не судим — ей ответит сам движок.
check_update_path() {
	current=$("$bin" -version 2>/dev/null) || return 0
	case "$current" in *[!a-zA-Z0-9._+-]*) return 0 ;; v[0-9]*.[0-9]*.[0-9]*) ;; *) return 0 ;; esac
	case "$version" in v[0-9]*.[0-9]*.[0-9]*) ;; *) return 0 ;; esac
	older "$current" "$base" && older "$base" "$version" || return 0
	warn "Магазин не обновлён и продолжает работать на версии $current."
	warn "Версия $version обновляет магазины начиная с $base, поэтому с $current обновление идёт в два шага."
	warn "Шаг 1 — до $base:"
	warn "curl -fsSL https://raw.githubusercontent.com/$repo/main/install.sh | sudo FLYCMS_VERSION=$base sh"
	warn "Шаг 2 — когда магазин заработает на $base, повторите команду, которой запускали это обновление."
	warn "Подробнее: https://github.com/$repo/blob/main/docs/update.md#с-v010--через-v020"
	die "с $current сразу на $version обновиться нельзя — сначала $base"
}

# Новый бинарник отвечает за себя до любых изменений: подходит ли ему сервер
# базы магазина и действует ли на него ключ лицензии. Спросить не вышло
# (релиз без -license, база недоступна) — ответ пуст, идём дальше.
ask_new_binary() {
	report=$(runuser -u "$user" -- env FLYCMS_DSN="$dsn" "$bin.new" -license 2>/dev/null) || report=
}

# Postgres и новая версия. «Последней версии» обновление не требует: конфликт
# — только когда миграциям и коду новой версии нужен сервер новее, чем стоит
# (postgres_conflict). Тогда останавливаемся до остановки службы; нет
# конфликта — ни слова.
check_postgres() {
	conflict=$(printf '%s\n' "$report" | sed -n 's/^postgres_conflict: //p' | head -n 1)
	[ -n "$conflict" ] || return 0
	warn "Магазин не обновлён и продолжает работать на прежней версии."
	warn "Обновите Postgres и повторите обновление магазина. Стандартная установка — одной командой:"
	warn "curl -fsSL https://raw.githubusercontent.com/$repo/main/postgres-upgrade.sh | sudo sh"
	die "$conflict"
}

# После свода миграций новый бинарник может требовать промежуточный выпуск.
# Узнаём это до остановки службы и снятия копии, пока магазин ещё работает.
check_schema() {
	conflict=$(printf '%s\n' "$report" | sed -n 's/^schema_conflict: //p' | head -n 1)
	[ -n "$conflict" ] || return 0
	warn "Магазин не обновлён и продолжает работать на прежней версии."
	die "$conflict"
}

# Предупреждаем до остановки, с отсчётом. active: false — выпуск v0.8.x без
# действующего ключа закрывает витрину и рабочие разделы админки (вход
# владельца и данные сохраняются). Выпуски до v0.8.0 и с v0.9.0 без ключа
# работают как бесплатные (limit: <число>): о них — только когда версия
# вышла после срока обновлений или собрана с негодной датой — лицензия
# перестанет снимать лимит. Бесплатный магазин остаётся бесплатным — без
# предупреждений.
check_license() {
	status=$(printf '%s\n' "$report" | sed -n 's/^status: //p' | head -n 1)
	active=$(printf '%s\n' "$report" | sed -n 's/^active: //p' | head -n 1)
	limit=$(printf '%s\n' "$report" | sed -n 's/^limit: //p' | head -n 1)
	message=$(printf '%s\n' "$report" | sed -n 's/^message: //p' | head -n 1)
	if [ "$active" = false ]; then
		if [ "$status" = outdated ]; then
			warn "ВНИМАНИЕ: версия $version вышла после срока обновлений вашей лицензии."
		else
			warn "ВНИМАНИЕ: для работы новой версии нужен действующий лицензионный ключ."
		fi
		[ -z "$message" ] || warn "$message"
		warn "Витрина и рабочие разделы админки будут закрыты. Данные сохранены; владелец сможет войти и ввести ключ на /admin/license."
		warn "Купить лицензию: $site_url/pricing"
	elif [ "$status" = outdated ]; then
		warn "ВНИМАНИЕ: версия $version вышла после срока обновлений вашей лицензии."
		[ -z "$message" ] || warn "$message"
		case "$limit" in
		'' | none) ;;
		*) warn "Магазин продолжит работать как бесплатный: до $limit товаров в каталоге. Товары сверх лимита останутся и будут продаваться, новые добавить будет нельзя." ;;
		esac
		warn "Продлить лицензию: $site_url/license?kind=renewal"
	elif [ "$status" = invalid_release ]; then
		warn "ВНИМАНИЕ: в новой версии $version негодная дата версии — выход после срока обновлений ключом не проверяется."
		[ -z "$message" ] || warn "$message"
		case "$limit" in
		'' | none) ;;
		*) warn "Магазин продолжит работать как бесплатный: до $limit товаров в каталоге. Товары сверх лимита останутся и будут продаваться, новые добавить будет нельзя." ;;
		esac
		warn "Скачайте выпуск с правильной датой версии или прервите обновление: $site_url/pricing"
	else
		return 0
	fi
	warn "Прервать — Ctrl+C: до конца отсчёта ничего не изменено, магазин работает на прежней версии."
	for left in 30 20 10; do
		warn "Обновление продолжится через $left секунд."
		sleep 10
	done
}

# В админке нет терминала, в котором владелец мог бы прервать отсчёт.
# Проверяем пригодность нового бинарника, пока магазин ещё работает.
# Отказ по лицензии (21): выпуск закрыл бы магазин (active: false, v0.8.x)
# или вышел после срока обновлений — платный магазин стал бы бесплатным без
# решения владельца в терминале. Негодная дата версии (invalid_release) —
# отказ 22: срок обновлений ключа для такой сборки не проверяется, и
# платный магазин так же стал бы бесплатным. Бесплатный магазин (status
# none и прочие при active: true) обновляется из админки как обычно.
check_admin_report() {
	if printf '%s\n' "$report" | grep -Eqx 'active: false|status: outdated'; then
		warn "Лицензия для нового выпуска не действует."
		exit 21
	fi
	# Негодная дата версии делает платный магазин бесплатным, а срок
	# обновлений ключа для такой сборки не проверяется. Решение — за
	# владельцем в терминале, в админке его принять нельзя.
	if printf '%s\n' "$report" | grep -Eqx 'status: invalid_release'; then
		warn "Новая версия собрана с негодной датой версии: лицензия не будет снимать лимит товаров."
		exit 22
	fi
	for field in 'status: (valid|none|wrong_domain|broken)' 'active: true' 'released: [0-9]{4}-[0-9]{2}-[0-9]{2}' \
		'postgres: [0-9]+' 'postgres_required: [0-9]+' 'schema: [0-9]+' 'schema_required: [0-9]+' 'postgres_encoding: UTF8'; do
		printf '%s\n' "$report" | grep -Eqx "$field" || { warn "Неполная диагностика нового выпуска: $field"; exit 22; }
	done
	if printf '%s\n' "$report" | grep -Eq '^(postgres|schema|encoding)_conflict:'; then
		printf '%s\n' "$report" | grep -E '^(postgres|schema|encoding)_conflict:' >&2
		exit 22
	fi
}

# Старые теги не объявляют сокет в unit и не требуют нового файла.
prepare_admin_worker() {
	admin_worker=''
	grep -Fqx 'Environment=FLYCMS_UPDATE_SOCKET=/run/flycms-update.sock' "${unit_new:-$unit}" || return 0
	admin_worker=$work/admin-update.sh
	curl -fsSL -o "$admin_worker" "https://raw.githubusercontent.com/$repo/$version/admin-update.sh" ||
		die "не скачать службу обновлений релиза $version"
	[ -s "$admin_worker" ] && sh -n "$admin_worker" || die "повреждена служба обновлений релиза"
}

install_admin_worker() {
	[ -n "$admin_worker" ] || return 0
	helper=/usr/local/lib/flycms/admin-update.sh
	install -d -o root -g root -m 755 /usr/local/lib/flycms
	install -o root -g root -m 755 "$admin_worker" "$helper.new"
	mv -f "$helper.new" "$helper"
	cat >"$work/flycms-update.socket" <<'SOCKET'
[Unit]
Description=FlyCMS admin update socket
[Socket]
ListenStream=/run/flycms-update.sock
SocketGroup=flycms
SocketMode=0660
Accept=yes
MaxConnections=16
# Явные пределы вместо умолчаний systemd (2 s / 200): частые опросы страницы
# не должны навсегда переводить сокет в failed. Один клиент всё равно может
# исчерпать их — тогда сокет перезапускают (release/docs/update.md).
TriggerLimitIntervalSec=60
TriggerLimitBurst=120
[Install]
WantedBy=sockets.target
SOCKET
	cat >"$work/flycms-update@.service" <<'SERVICE'
[Unit]
Description=FlyCMS admin update request
[Service]
ExecStart=/bin/sh /usr/local/lib/flycms/admin-update.sh
# Локаль сервера у российских VPS бывает ru_RU.UTF-8: flock -w 0.3 в
# admin-update.sh разобрал бы таймаут как нечисло и всегда отвечал busy.
Environment=LC_ALL=C
StateDirectory=flycms-update
StateDirectoryMode=0700
StandardInput=socket
StandardOutput=socket
StandardError=journal
SERVICE
	for name in flycms-update.socket flycms-update@.service; do
		install -o root -g root -m 644 "$work/$name" "/etc/systemd/system/$name"
	done
	systemctl daemon-reload
	systemctl enable --now flycms-update.socket
}

configure_pgdg() {
	curl -fsSL -o "$work/pgdg.asc" https://www.postgresql.org/media/keys/ACCC4CF8.asc || die "не скачать ключ PGDG"
	[ ! -L "$source" ] && [ ! -L "$key" ] || die "путь PGDG оказался символической ссылкой"
	install -o root -g root -m 644 "$work/pgdg.asc" "$key"
	printf 'deb [signed-by=%s] https://apt.postgresql.org/pub/repos/apt %s-pgdg main\n' "$key" "$VERSION_CODENAME" >"$source"
	chmod 644 "$source"
	if ! apt-get update -qq; then
		printf '# PGDG отключён: apt-get update завершился ошибкой.\n' >"$source"
		die "apt не принял PGDG; источник $source отключён"
	fi
}

# Строка кластера $pg/main из pg_lsclusters: версия, имя, порт, состояние.
main_cluster() {
	command -v pg_lsclusters >/dev/null || return 0
	pg_lsclusters 2>/dev/null | awk -v v="$pg" '$1 == v && $2 == "main" {print $1 " " $2 " " $3 " " $4; exit}'
}

# Кластер $pg/main уже был на сервере. Снимок берётся до установки пакета:
# только то, чего в нём не было, создано этим запуском. Остатки снятого без
# purge пакета (конфиг и данные) тоже считаются чужими.
cluster_existed() {
	for d in ${pg_dirs:-/etc/postgresql /var/lib/postgresql}; do
		[ ! -e "$d/$pg/main" ] || return 0
	done
	[ -n "$(main_cluster)" ]
}

# Пустой ли кластер на порту $1: ни одной базы, роли и объекта сверх тех, что
# создаёт initdb. Ответ — число найденного лишнего, пусто или не 0 — не пуст.
cluster_leftovers() {
	runuser -u postgres -- psql -X -w -h /run/postgresql -p "$1" -d postgres -Atc "
		SELECT (SELECT count(*) FROM pg_database WHERE datname NOT IN ('postgres', 'template0', 'template1'))
		+ (SELECT count(*) FROM pg_roles WHERE rolname <> 'postgres' AND rolname !~ '^pg_')
		+ (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
			WHERE n.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast')
			AND n.nspname NOT LIKE 'pg\_temp\_%' AND n.nspname NOT LIKE 'pg\_toast\_temp\_%')"
}

# apt создаёт кластер с кодировкой из локали сервера: при LANG=C это
# SQL_ASCII, и русский полнотекстовый поиск молча пуст (P1 живой приёмки
# Debian 13). Установка с LC_ALL=C.UTF-8 это обычно исключает; здесь запасной
# путь. Кластер удаляется и создаётся заново только при двух доказанных
# условиях: его не было до установки пакета этим запуском ($1 = true — был)
# и сейчас в нём нет ни баз, ни ролей, ни объектов. Иначе — остановка с
# инструкцией: чужие данные не трогаем ни при каких обстоятельствах.
ensure_utf8_cluster() {
	existed=${1:-false}
	cluster=$(main_cluster)
	[ -n "$cluster" ] || return 0
	set -- $cluster
	pg_version=$1 cluster_name=$2 cluster_port=$3 cluster_state=$4
	[ "$cluster_state" = online ] ||
		die "кластер Postgres $pg_version/$cluster_name не запущен ($cluster_state): pg_lsclusters покажет, что с сервером"
	enc=$(runuser -u postgres -- psql -X -w -h /run/postgresql -p "$cluster_port" -d postgres -Atc 'show server_encoding') ||
		die "не проверить кодировку кластера Postgres $pg_version/$cluster_name на порту $cluster_port: pg_lsclusters покажет, что с сервером"
	[ "$enc" = UTF8 ] && return 0
	warn "Кластер Postgres $pg_version/$cluster_name в кодировке $enc, а магазину нужна UTF8."
	[ "$existed" = false ] ||
		die "кластер $pg_version/$cluster_name был на сервере до установки: установщик чужие кластеры не пересоздаёт. Перенесите данные в UTF8 по https://github.com/$repo/blob/main/docs/update.md#кодировка-базы или удалите кластер сами, если он не нужен"
	left=$(cluster_leftovers "$cluster_port") || die "не проверить, пуст ли кластер Postgres $pg_version/$cluster_name"
	[ "$left" = 0 ] ||
		die "кластер $pg_version/$cluster_name в $enc не пуст ($left лишних объектов): установщик его не пересоздаёт. Инструкция: https://github.com/$repo/blob/main/docs/update.md#кодировка-базы"
	warn "Кластер создан этим запуском и пуст — пересоздаю его в UTF8."
	pg_dropcluster --stop "$pg_version" "$cluster_name" || die "не удалить пустой кластер Postgres"
	pg_createcluster --start --encoding=UTF8 --locale=C.UTF-8 "$pg_version" "$cluster_name" || die "не создать кластер Postgres в UTF8"
	cluster=$(main_cluster)
	set -- $cluster
	enc=$(runuser -u postgres -- psql -X -w -h /run/postgresql -p "${3:-5432}" -d postgres -Atc 'show server_encoding') || enc=
	[ "$enc" = UTF8 ] || die "кластер Postgres не в UTF8: ${enc:-кодировка не определилась}"
}

# Версия сервера, к которому пойдёт магазин. До первой установки нет ни
# пользователя службы, ни роли базы: стандартную базу спрашиваем от postgres,
# свою — от того, кто есть. Ошибки молчат: о недоступной базе скажет проверка
# соединения ниже.
postgres_version() {
	command -v psql >/dev/null || return 1
	if [ "$1" = "postgres:///$user?host=/run/postgresql&sslmode=disable" ]; then
		runuser -u postgres -- psql -X -w -h /run/postgresql -p 5432 -d postgres -Atc 'SHOW server_version_num'
	elif id -u "$user" >/dev/null 2>&1; then
		runuser -u "$user" -- psql -X -w --dbname="$1" -Atc 'SHOW server_version_num'
	else
		psql -X -w --dbname="$1" -Atc 'SHOW server_version_num'
	fi 2>/dev/null
}

# Первая установка останавливается на известной версии ниже $pg. Версия не
# определилась — это не «старая»: сервера может не быть вовсе. Обновление
# сюда не заходит: его решает check_postgres.
require_postgres() {
	[ "$updating" = false ] || return 0
	found=$(postgres_version "$1") || return 0
	case "$found" in '' | *[!0-9]*) return 0 ;; esac
	[ "$found" -lt "${pg}0000" ] || return 0
	if [ "$1" = "postgres:///$user?host=/run/postgresql&sslmode=disable" ]; then
		warn "Ставьте магазин на сервер без Postgres — установщик поставит $pg сам, обновите Postgres на этом сервере или укажите свою базу версии $pg или новее в FLYCMS_DSN."
	else
		warn "Укажите в FLYCMS_DSN базу на Postgres $pg или новее либо обновите этот сервер базы."
	fi
	warn "Как обновить Postgres: https://github.com/orgflycms/release/blob/main/docs/update.md#обновление-postgres"
	die "найден Postgres $((found / 10000)), а нужен $pg или новее"
}

check_new_database() {
	# Наличие клиента не означает наличие подходящего локального сервера.
	present=$(runuser -u postgres -- psql -X -w -h /run/postgresql -p 5432 -d postgres -Atc \
		"SELECT EXISTS(SELECT FROM pg_roles WHERE rolname = 'flycms') OR EXISTS(SELECT FROM pg_database WHERE datname = 'flycms')") ||
		die "нужен локальный Postgres на /run/postgresql:5432 с входом peer для postgres; существующий сервер не перенастраивается"
	[ "$present" = f ] || die "роль или база flycms уже существует без $envfile; чужая база не будет использована"
}

check_database_connection() {
	runuser -u "$user" -- psql -X -w --dbname="$dsn" -Atc 'SELECT 1' >/dev/null || die "не войти в базу: проверьте FLYCMS_DSN в $envfile"
}

# База не в UTF8 — русский поиск по товарам молча пуст (P1 приёмки Debian 13
# с LANG=C). Стандартную базу установщик создаёт в UTF8 сам, но чужая база в
# FLYCMS_DSN могла достаться в SQL_ASCII: останавливаемся с инструкцией.
check_database_encoding() {
	enc=$(runuser -u "$user" -- psql -X -w --dbname="$dsn" -Atc 'show server_encoding') ||
		die "не определить кодировку базы: проверьте FLYCMS_DSN в $envfile"
	[ "$enc" = UTF8 ] && return 0
	warn "База магазина в кодировке $enc, а нужна UTF8: русский поиск по товарам не работает."
	warn "Как исправить: https://github.com/orgflycms/release/blob/main/docs/update.md#кодировка-базы"
	die "база не в UTF8: $enc"
}

# encoding_conflict приходит от нового бинарника (-license) до остановки
# службы: база работающего магазина не в UTF8. Не трогаем её молча.
check_encoding() {
	conflict=$(printf '%s\n' "$report" | sed -n 's/^encoding_conflict: //p' | head -n 1)
	[ -n "$conflict" ] || return 0
	warn "Магазин не обновлён и продолжает работать на прежней версии."
	die "$conflict"
}

# Роли плагинов заводит сам движок (engine/internal/plugin/roles.go), и без
# CREATEROLE плагинам закрыта только база — магазин работает. Поэтому две
# функции ниже лишь предупреждают: ни установку, ни обновление они не
# останавливают.
grant_createrole() {
	role=$(runuser -u "$user" -- psql -X -w --dbname="$dsn" -Atc \
		"SELECT quote_ident(rolname) FROM pg_roles WHERE rolname = current_user AND NOT (rolcreaterole OR rolsuper)") ||
		{ warn "Не проверить право CREATEROLE у роли базы: плагины с доступом к базе могут не работать."; return 0; }
	[ -n "$role" ] || return 0
	if [ "$dsn" = "postgres:///$user?host=/run/postgresql&sslmode=disable" ]; then
		runuser -u postgres -- psql -X -w -h /run/postgresql -p 5432 -d postgres -qc "ALTER ROLE $role CREATEROLE" && return 0
	fi
	warn "Роли базы $role не хватает права CREATEROLE: плагины с доступом к базе работать не будут, остальной магазин работает."
	warn "Выдайте его от суперпользователя Postgres: ALTER ROLE $role CREATEROLE"
}

check_plugin_login() {
	# Роли плагинов входят паролем по TCP на 127.0.0.1 того же порта; у PGDG
	# такая строка в pg_hba.conf стоит по умолчанию. Решает первая подходящая
	# строка, как в самом Postgres. Чужой конфиг не правим и прочитать его
	# можем только у локальной базы.
	[ "$dsn" = "postgres:///$user?host=/run/postgresql&sslmode=disable" ] || return 0
	method=$(runuser -u postgres -- psql -X -w -h /run/postgresql -p 5432 -d postgres -Atc "SELECT auth_method FROM pg_hba_file_rules
		WHERE error IS NULL AND type IN ('host', 'hostnossl', 'hostnogssenc') AND database && ARRAY['all', '$user'] AND user_name && ARRAY['all']
		AND CASE WHEN address IN ('all', 'samehost', 'samenet', 'localhost') THEN true
			WHEN address ~ '^[0-9.]+\$' AND netmask IS NOT NULL THEN ('127.0.0.1'::inet & netmask::inet) = (address::inet & netmask::inet)
			ELSE false END
		ORDER BY line_number LIMIT 1") || return 0
	case "$method" in scram-sha-256 | md5 | password | trust) return 0 ;; esac
	warn "pg_hba.conf не пускает вход по паролю на 127.0.0.1: плагины с доступом к базе не подключатся."
	warn "Нужна строка «host all all 127.0.0.1/32 scram-sha-256» выше запрещающих; установщик этот файл не меняет."
}

ensure_database() {
	state=$(runuser -u postgres -- psql -X -w -h /run/postgresql -p 5432 -d postgres -Atc \
		"SELECT EXISTS(SELECT FROM pg_roles WHERE rolname = 'flycms'), EXISTS(SELECT FROM pg_database WHERE datname = 'flycms')") || die "не войти в локальный Postgres от postgres через peer"
	case "$state" in f\|*) runuser -u postgres -- createuser -w -h /run/postgresql -p 5432 "$user" || die "не создать роль flycms" ;; esac
	# Явная UTF8 из template0: кодировка кластера могла достаться от локали.
	case "$state" in *\|f) runuser -u postgres -- createdb -w -h /run/postgresql -p 5432 -O "$user" -E UTF8 --locale=C.UTF-8 -T template0 "$user" || die "не создать базу flycms" ;; esac
}

warn_busy_ports() {
	# Магазин уже слушает другие порты (за nginx): чужой процесс на 80/443 — норма.
	busy=${addr:-:80}
	case "${busy##*:}:${tls_addr##*:}" in 80:* | *:443) ;; *) return 0 ;; esac
	pid=$(systemctl show --property=MainPID --value flycms 2>/dev/null || printf 0)
	busy=$(ss -Hltnp 'sport = :80 or sport = :443' 2>/dev/null | grep -Fv "pid=${pid:-0}," || true)
	if [ -n "$busy" ]; then
		warn "80 или 443 заняты другим процессом. Для работы за nginx задайте FLYCMS_ADDR=127.0.0.1:8080 и FLYCMS_TLS_ADDR= в $envfile."
	fi
}

ask() {
	if [ "$tty_ok" != true ]; then printf '%s' "$2"; return; fi
	printf '\n%s [%s]: ' "$1" "$2" >/dev/tty
	read -r reply </dev/tty || reply=''
	printf '%s' "${reply:-$2}"
}

# Служба обновления запускает установщик с уже открытой и взятой
# блокировкой на fd 9: переоткрывать её нельзя — получилась бы другая
# блокировка, и flock -n не пустил бы сам себя.
open_lock() {
	case "${1:-}" in
	--from-admin) ;;
	'') exec 9>"$lock" ;;
	*) die "неизвестный режим установщика" ;;
	esac
	flock -n 9 || die "другое обновление уже выполняется"
}

# Разбор аргументов и общая блокировка. --from-admin приходит от службы
# обновления с fd 9; CLI открывает тот же замок сам.
parse_args() {
	admin_update=false
	case "${1:-}" in
	--from-admin)
		# Без терминала зависшую загрузку некому прервать: возвращаем
		# владельцу результат и освобождаем замок.
		admin_update=true
		curl() { command curl --connect-timeout 10 --speed-limit 1 --speed-time 60 --max-time 1800 "$@"; }
		;;
	esac
	open_lock "$@"
}

main() {
	set -eu
	umask 077
	repo=orgflycms/release
	dir=/opt/flycms
	bin=/usr/local/bin/flycms
	envfile=/etc/flycms.env
	unit=/etc/systemd/system/flycms.service
	lock=/run/flycms-install.lock
	user=flycms
	local_dsn="postgres:///$user?host=/run/postgresql&sslmode=disable"
	version=${FLYCMS_VERSION:-latest}
	[ "$(id -u)" = 0 ] || die "нужны права root — запустите через sudo"
	[ -d /run/systemd/system ] || die "нужен systemd"
	for command in curl apt-get systemctl runuser sha256sum od gzip flock; do
		command -v "$command" >/dev/null || die "не найдена команда $command"
	done
	parse_args "$@"
	umask 022
	arch=$(select_arch "$(uname -m)") || die "сборки есть только для amd64 и arm64"
	[ ! -L "$envfile" ] && [ ! -L "$bin" ] && [ ! -L "$bin.new" ] && [ ! -L "$unit" ] || die "путь установки оказался символической ссылкой"
	[ ! -e "$bin" ] || [ -f "$envfile" ] || die "есть бинарник без $envfile — проверьте прежнюю установку вручную"
	updating=false
	[ ! -f "$bin" ] || updating=true
	# Версию Postgres первая установка проверяет до любых изменений.
	case "${FLYCMS_DSN:-}" in *'
'*) die "в FLYCMS_DSN не должно быть переводов строк" ;; esac
	dsn=${FLYCMS_DSN:-$local_dsn}
	if [ -f "$envfile" ] && env_has "$envfile" FLYCMS_DSN; then dsn=$(env_value "$envfile" FLYCMS_DSN ''); fi
	require_postgres "$dsn"

	work=$(mktemp -d /var/tmp/flycms-install-XXXX) || die "не создать временную папку"
	resume_needed=false
	restore_needed=false
	unit_saved=false
	trap finish_install 0
	trap 'exit 1' HUP INT TERM
	if [ "$updating" = true ]; then trap '' HUP; fi
	say "Временные файлы: $work (доступ только root)"

	# Привязываем все загрузки к одному тегу, даже если latest сменится в пути.
	if [ "$version" = latest ]; then
		latest=$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") || die "не определить последний релиз"
		version=${latest##*/}
	fi
	case "$version" in '' | latest | *[!a-zA-Z0-9._+-]* | [!a-zA-Z0-9]*) die "некорректный тег релиза" ;; esac
	license_intro
	[ "$updating" = false ] || check_update_path
	release="https://github.com/$repo/releases/download/$version"
	asset="flycms-linux-$arch"
	say "Скачиваю и проверяю движок ($asset, $version)"
	curl -fsSL -o "$bin.new" "$release/$asset" || die "не скачать бинарник $version"
	# На первой установке прежнего бинарника нет — и обещать его нечего.
	kept=
	[ "$updating" = false ] || kept="; прежний бинарник не тронут"
	curl -fsSL -o "$work/SHA256SUMS" "$release/SHA256SUMS" || die "в релизе нет SHA256SUMS$kept"
	verify_download "$work/SHA256SUMS" "$bin.new" "$asset" || die "контрольная сумма не совпала или SHA256SUMS повреждён$kept"
	chmod 755 "$bin.new"
	got=$("$bin.new" -version) || die "проверенный файл не запускается на этой системе"
	[ "$got" = "$version" ] || die "версия бинарника $got не совпадает с тегом $version"
	if [ "$updating" = true ]; then
		ask_new_binary
		if [ "$admin_update" = true ]; then check_admin_report; fi
		check_postgres
		check_schema
		check_encoding
		check_license
	fi
	unit_new=$work/flycms.service
	unit_prev=$unit.prev-$(date -u +%Y%m%dT%H%M%SZ)
	if ! curl -fsSL -o "$unit_new" "https://raw.githubusercontent.com/$repo/$version/flycms.service" || [ ! -s "$unit_new" ]; then
		[ -f "$unit" ] || die "в теге $version нет flycms.service"
		warn "Не скачать flycms.service из тега $version: прежний unit оставлен как есть."
		unit_new=''
	elif [ -f "$unit" ] && ! cmp -s "$unit_new" "$unit"; then
		announce_unit_replace
	fi

	prepare_admin_worker

	if ! command -v psql >/dev/null; then
		. /etc/os-release
		supported_system "${ID:-}" "${VERSION_ID:-}" "${VERSION_CODENAME:-}" || die "для установки Postgres нужны Debian 12/13 или Ubuntu 22.04/24.04; либо установите PostgreSQL самостоятельно"
	fi
	if ! command -v ss >/dev/null || ! command -v psql >/dev/null; then
		export DEBIAN_FRONTEND=noninteractive
		apt-get update -qq || die "apt не обновил список пакетов; установка остановлена"
		apt-get install -y -qq ca-certificates iproute2 >/dev/null || die "не поставить ca-certificates и iproute2"
	fi
	if ! command -v psql >/dev/null; then
		say "Ставлю Postgres $pg"
		key=/usr/share/keyrings/flycms-pgdg.asc
		source=/etc/apt/sources.list.d/flycms-pgdg.list
		configure_pgdg
		cluster_before=false
		if cluster_existed; then cluster_before=true; fi
		# Локаль apt создаёт кластер: C.UTF-8 — чтобы initdb сразу взял UTF8.
		LC_ALL=C.UTF-8 apt-get install -y -qq "postgresql-$pg" >/dev/null || die "Postgres $pg не поставился"
		systemctl enable --now postgresql >/dev/null || die "не запустить Postgres"
		ensure_utf8_cluster "$cluster_before"
	fi

	if [ ! -f "$envfile" ] && [ "$dsn" = "$local_dsn" ]; then check_new_database; fi
	id -u "$user" >/dev/null 2>&1 || useradd --system --home-dir "$dir" --shell /usr/sbin/nologin "$user"
	for folder in "$dir" "$dir/files" "$dir/plugins" "$dir/theme" "$dir/certs" "$dir/backup"; do
		[ ! -L "$folder" ] || die "папка $folder оказалась символической ссылкой"
	done
	# Служба пишет в дочерние папки, но не может подменить корневую папку копий.
	install -d -o root -g root -m 755 "$dir"
	install -d -o "$user" -g "$user" -m 755 "$dir/files" "$dir/plugins"
	install -d -o "$user" -g "$user" -m 700 "$dir/certs"
	# Тема витрины: служба её только читает. Существующую папку не трогаем —
	# владелец мог выдать права своей группе деплоя.
	[ -d "$dir/theme" ] || install -d -o root -g root -m 755 "$dir/theme"
	install -d -o root -g root -m 700 "$dir/backup"
	chown -hR "$user:$user" "$dir/files" "$dir/plugins" "$dir/certs"
	tty_ok=false
	if ( : </dev/tty ) 2>/dev/null; then tty_ok=true; fi
	guess=$(hostname -I 2>/dev/null | awk '{print $1}')
	guess=${guess:-адрес-сервера}
	prepare_settings
	chmod 640 "$envfile"
	chown "root:$user" "$envfile"
	dsn=$(env_value "$envfile" FLYCMS_DSN '')
	if [ "$updating" = false ] && [ "$dsn" = "$local_dsn" ]; then ensure_database; fi
	check_database_connection
	check_database_encoding
	# Повтор для базы, которую в начале спросить было нечем или не от кого.
	require_postgres "$dsn"
	grant_createrole
	check_plugin_login
	addr=$(env_value "$envfile" FLYCMS_ADDR :80)
	tls_addr=$(env_value "$envfile" FLYCMS_TLS_ADDR :443)
	health_url=$(listen_url http "$addr") || die "неверный FLYCMS_ADDR: $addr"
	if [ -n "$tls_addr" ]; then
		health_url=$(listen_url https "$tls_addr") || die "неверный FLYCMS_TLS_ADDR: $tls_addr"
	fi
	health_port=${health_url##*:}
	warn_busy_ports
	install_admin_worker

	if [ "$updating" = true ]; then backup_before_update; fi
	# Служба остановлена: install не пишет поверх исполняемого процесса.
	install -o root -g root -m 755 "$bin.new" "$bin" || die "не установить бинарник"
	replace_unit
	systemctl daemon-reload || die "systemd не перечитал настройки"
	systemctl enable flycms >/dev/null || die "не включить службу"
	say "Запускаю магазин"
	systemctl restart flycms || die "служба не запустилась"
	if ! wait_ready; then
		[ "$crashed" = false ] || die "служба падает сразу после запуска; journalctl -u flycms -n 50 --no-pager"
		die "служба не ответила на своём порту за 300 секунд; journalctl -u flycms -n 50 --no-pager"
	fi
	restore_needed=false
	resume_needed=false
	if [ "$updating" = true ]; then
		expired_backups "$dir/backup" >"$work/expired-backups"
		while IFS= read -r expired; do
			# Удаляем только подтверждённые пары этого установщика, после успешного запуска.
			rm -f -- "$dir/backup/$expired.sql.gz" "$dir/backup/$expired.flycms" "$dir/backup/$expired.installer-backup"
		done <"$work/expired-backups"
		say "Копия до обновления: $dump; прежний бинарник: $old_binary"
	fi
	[ "$unit_saved" = false ] || say "Unit службы заменён на unit релиза; прежний: $unit_prev"
	say "Готово. flycms $version"
	scheme=$(site_scheme "$tls_addr")
	printf '\n    Магазин: %s://%s\n    Админка: %s://%s/admin\n' "$scheme" "$host" "$scheme" "$host"
	[ "$admin_update" = false ] || return 0
	print_install_link
	if key_required "$version"; then
		say "Визард сначала попросит ключ и адрес магазина. Откройте его по домену ключа; без ключа магазин закрыт."
	else
		say "Ключ лицензии в визарде необязателен: его можно вписать и позже в настройках. Без ключа — бесплатная версия, до 200 товаров."
	fi
	printf '\n    Журнал: journalctl -u flycms -f\n    Обновление: повторите ту же команду.\n'
}

main "$@"
