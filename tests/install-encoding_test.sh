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

# Кластер, созданный apt при LANG=C, пересоздаётся в UTF8 только если его не
# было до установки и он пуст; чужие и непустые кластеры не трогаем никогда
# (ревью 08: pg_dropcluster мог удалить чужие данные).
cluster_case() { # $1 кодировка, $2 существовал ли, $3 лишних объектов, $4 порт, $5 состояние
	: >"$work/calls"
	(
		pg=18 repo=orgflycms/release
		psql_encoding=$1 leftovers=$3 port=$4 state=$5
		pg_lsclusters() {
			printf 'Ver Cluster Port Status Owner Data directory Log file\n'
			printf '18  main    %s %s postgres /var/lib/postgresql/18/main /var/log/postgresql/postgresql-18-main.log\n' "$port" "$state"
		}
		runuser() {
			shift 3
			printf 'psql %s\n' "$*" >>"$work/calls"
			case "$*" in
			*'show server_encoding'*) printf '%s\n' "$psql_encoding" ;;
			*'FROM pg_database WHERE'*) [ "$leftovers" != fail ] || return 1; printf '%s\n' "$leftovers" ;;
			esac
		}
		pg_dropcluster() { echo "drop $*" >>"$work/calls"; }
		pg_createcluster() { echo "create $*" >>"$work/calls"; psql_encoding=UTF8; }
		ensure_utf8_cluster "$2"
	) >"$work/cluster.out" 2>&1
}
cluster_case SQL_ASCII false 0 5432 online || fail 'пустой свежий SQL_ASCII-кластер не пересоздан'
grep -q '^drop --stop 18 main$' "$work/calls" && grep -q '^create --start --encoding=UTF8 --locale=C.UTF-8 18 main$' "$work/calls" ||
	fail 'SQL_ASCII-кластер не пересоздан'
cluster_case UTF8 false 0 5432 online || fail 'UTF8-кластер отклонён'
! grep -qE '^(drop|create)' "$work/calls" || fail 'UTF8-кластер пересоздан'
code=0
cluster_case SQL_ASCII true 0 5432 online || code=$?
[ "$code" = 1 ] || fail "кластер, бывший до установки, не остановил установщик: $code"
! grep -qE '^(drop|create)' "$work/calls" || fail 'кластер, бывший до установки, удалён'
grep -q 'update.md#кодировка-базы' "$work/cluster.out" || fail 'нет инструкции для чужого кластера'
code=0
cluster_case SQL_ASCII false 3 5432 online || code=$?
[ "$code" = 1 ] || fail "непустой кластер не остановил установщик: $code"
! grep -qE '^(drop|create)' "$work/calls" || fail 'непустой кластер удалён'
grep -q 'не пуст' "$work/cluster.out" || fail 'нет причины для непустого кластера'
code=0
cluster_case SQL_ASCII false fail 5432 online || code=$?
[ "$code" = 1 ] || fail "не проверенная пустота не остановила установщик: $code"
! grep -qE '^(drop|create)' "$work/calls" || fail 'кластер с непроверенной пустотой удалён'
code=0
cluster_case SQL_ASCII false 0 5432 down || code=$?
[ "$code" = 1 ] || fail "остановленный кластер не остановил установщик: $code"
! grep -qE '^(drop|create)' "$work/calls" || fail 'остановленный кластер удалён'
# Кластер на другом порту: спрашиваем именно его, а не сервер на 5432.
cluster_case SQL_ASCII false 2 5433 online || true
grep -q -- '-p 5433 ' "$work/calls" && ! grep -q -- '-p 5432 ' "$work/calls" || fail 'кластер на порту 5433 опрошен не по своему порту'
! grep -qE '^(drop|create)' "$work/calls" || fail 'непустой кластер на порту 5433 удалён'

# «Кластер уже был»: по каталогам пакета (остатки без purge) и по pg_lsclusters.
(
	pg=18 pg_dirs="$work/etc $work/lib"
	pg_lsclusters() { :; }
	cluster_existed && fail 'кластера нет, а он «был»'
	mkdir -p "$work/lib/18/main"
	cluster_existed || fail 'остатки каталога данных не сочтены кластером'
)

echo 'ok: UTF8-кластер и база, отказ базе не в UTF8, http-ссылки без TLS'
