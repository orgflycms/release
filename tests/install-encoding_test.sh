#!/bin/sh
# Кодировка UTF8 при установке Postgres независимо от локали сервера, отказ
# базе не в UTF8 и ссылки установщика по фактической схеме (TLS включён/нет).
# Только функции установщика: сеть, systemd и Postgres не трогаются.
set -eu
script=${1:-./install.sh}
eval "$(sed '$d' "$script")"
work=$(mktemp -d "${TMPDIR:-/var/tmp}/install-encoding-XXXXXX")

fail() { echo "FAIL: $1"; exit 1; }

# Ссылки: без TLS-порта магазин слушает http, с TLS — https.
[ "$(site_scheme '')" = http ] || fail 'без TLS ссылка не http'
[ "$(site_scheme ':443')" = https ] || fail 'с TLS ссылка не https'
(
	envfile="$work/env" host=shop.test scheme=http
	printf 'FLYCMS_INSTALL_TOKEN=0123456789abcdef0123456789abcdef\n' >"$envfile"
	out=$(print_install_link)
	case "$out" in *'http://shop.test/install?token='*) ;; *) fail "ссылка установки не http: $out" ;; esac
)
grep -q 'LC_ALL=C.UTF-8 apt-get install -y -qq "postgresql-\$pg"' "$script" ||
	fail 'Postgres ставится без локали C.UTF-8'
grep -q 'scheme=$(site_scheme "$tls_addr")' "$script" ||
	fail 'итоговые ссылки не зависят от TLS'
grep -q 'Магазин: %s://%s' "$script" ||
	fail 'итоговая ссылка магазина не по схеме'

# check_encoding: конфликт от нового бинарника останавливает обновление до
# остановки службы; строка postgres_encoding сама по себе — не конфликт.
(
	report='encoding_conflict: база магазина в кодировке SQL_ASCII, а нужна UTF8'
	code=0
	out=$(check_encoding 2>&1) || code=$?
	[ "$code" = 1 ] || fail "encoding_conflict не остановил обновление: $code"
	case "$out" in *'продолжает работать на прежней версии'*) ;; *) fail "нет состояния магазина: $out" ;; esac
	case "$out" in *'SQL_ASCII'*) ;; *) fail "нет причины: $out" ;; esac
)
(
	report='postgres_encoding: UTF8'
	[ -z "$(check_encoding 2>&1)" ] || fail 'UTF8 вызвал конфликт'
)

# check_database_encoding: SQL_ASCII — отказ с инструкцией, UTF8 — тишина.
(
	user=flycms dsn='postgres:///flycms?host=/run/postgresql&sslmode=disable' envfile=/etc/flycms.env
	psql_encoding=SQL_ASCII
	runuser() {
		shift 3
		case "$1" in psql) printf '%s\n' "$psql_encoding" ;; esac
	}
	code=0
	out=$(check_database_encoding 2>&1) || code=$?
	[ "$code" = 1 ] || fail "SQL_ASCII не остановил установку: $code"
	case "$out" in *'docs/update.md#кодировка-базы'*) ;; *) fail "нет инструкции: $out" ;; esac
	psql_encoding=UTF8
	[ -z "$(check_database_encoding 2>&1)" ] || fail 'UTF8 отклонён'
)

# База создаётся явно в UTF8 из template0, а не с кодировкой кластера.
(
	user=flycms
	db_state='f|f'
	runuser() {
		shift 3
		case "$1" in
		psql) printf '%s\n' "$db_state" ;;
		createdb) printf '%s\n' "$*" >"$work/createdb.args" ;;
		esac
	}
	ensure_database
	args=$(cat "$work/createdb.args")
	case "$args" in *'-E UTF8'*) ;; *) fail "createdb без -E UTF8: $args" ;; esac
	case "$args" in *'--locale=C.UTF-8'*) ;; *) fail "createdb без локали C.UTF-8: $args" ;; esac
	case "$args" in *'-T template0'*) ;; *) fail "createdb без template0: $args" ;; esac
	case "$args" in *'-O flycms'*) ;; *) fail "createdb без владельца: $args" ;; esac
)

# Кластер, созданный apt при LANG=C, пересоздаётся в UTF8; готовый UTF8 не
# трогаем.
(
	pg=18
	warn() { :; }
	pg_lsclusters() {
		printf 'Ver Cluster Port Status Owner Data directory Log file\n'
		printf '18  main    5432 online postgres /var/lib/postgresql/18/main /var/log/postgresql/postgresql-18-main.log\n'
	}
	psql_encoding=SQL_ASCII
	dropped=false created=false
	runuser() {
		shift 3
		case "$1" in psql) printf '%s\n' "$psql_encoding" ;; esac
	}
	pg_dropcluster() {
		[ "$1:$2:$3" = '--stop:18:main' ] || fail "pg_dropcluster $*"
		dropped=true
	}
	pg_createcluster() {
		[ "$1:$2:$3:$4:$5" = '--start:--encoding=UTF8:--locale=C.UTF-8:18:main' ] || fail "pg_createcluster $*"
		created=true
		psql_encoding=UTF8
	}
	ensure_utf8_cluster
	[ "$dropped" = true ] && [ "$created" = true ] || fail 'SQL_ASCII-кластер не пересоздан'
)
(
	pg=18
	warn() { :; }
	pg_lsclusters() { printf '18 main 5432 online postgres /var/lib/postgresql/18/main -\n'; }
	psql_encoding=UTF8
	runuser() {
		shift 3
		case "$1" in psql) printf '%s\n' "$psql_encoding" ;; esac
	}
	pg_dropcluster() { fail 'UTF8-кластер удалён'; }
	pg_createcluster() { fail 'UTF8-кластер пересоздан'; }
	ensure_utf8_cluster
)
echo 'ok: UTF8-кластер и база, отказ базе не в UTF8, http-ссылки без TLS'
