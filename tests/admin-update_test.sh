#!/bin/sh
# Протокол службы с настоящей блокировкой, без systemd и сетевых загрузок.
set -eu
testdir=$(mktemp -d "${TMPDIR:-/var/tmp}/flycms-update-test-XXXXXX")
# Служба обязана сама включить C-локаль: flock -w 0.3 при LC_NUMERIC=ru_RU
# считает точку разделителем тысяч и отвечает busy. Проверяем это без
# зависимости от локали, в которой запущен сам тест.
(
	eval "$(sed '$d' ./admin-update.sh)"
	[ "${LC_ALL-}" = C ]
) || { echo 'FAIL: admin-update.sh не включает LC_ALL=C'; exit 1; }
eval "$(sed '$d' ./admin-update.sh)"
state_dir=$testdir
lock=$testdir/lock
installed_version() { echo v0.9.0; }
latest_version() { echo v0.10.0; }
install_version() { printf '%s\n' "$1" >>"$testdir/installed"; return "${result:-0}"; }
send() { printf '%s\n' "$1" | (serve); }
expect() { got=$(send "$1"); [ "$got" = "$2" ] || { echo "FAIL: $1 => $got, ждали $2"; exit 1; }; }
expect status idle
expect check 'available v0.10.0'
expect 'apply v0.8.0' changed
expect 'apply latest' invalid
expect 'apply v0.10.0' accepted
expect status 'done v0.10.0'
for pair in '21 license' '22 incompatible' '23 refused' '24 rolled_back' '25 rollback_failed'; do
	set -- $pair
	result=$1
	expect 'apply v0.10.0' accepted
	expect status "$2 v0.10.0"
done
result=1
expect 'apply v0.10.0' accepted
expect status 'failed v0.10.0'
[ "$(wc -l <"$testdir/installed")" -eq 7 ]
latest_version() { echo v0.8.0; }
expect check 'current v0.8.0'
expect 'apply v0.8.0' changed
latest_version() { return 1; }
expect check network
(
	exec 8>"$lock"
	flock -n 8
	expect 'apply v0.10.0' busy
	expect status busy
)
printf 'running v0.10.0\n' >"$state_dir/state"
expect status 'interrupted v0.10.0'
# Пустой или обрезанный файл состояния не должен ронять службу под set -e.
: >"$state_dir/state"
expect status idle
: >"$state_dir/state"
printf 'done' >"$state_dir/state"
expect status 'done'

eval "$(sed '$d' ./install.sh)"
report='status: valid
active: true
released: 2026-12-01
postgres: 180004
postgres_required: 18
schema: 31
schema_required: 20
postgres_encoding: UTF8'
check_admin_report
valid_report=$report
reject_report() {
	report=$1
	rc=0
	(check_admin_report) 2>"$testdir/diagnostic" || rc=$?
	[ "$rc" = "$2" ] || { echo "FAIL: проверка совместимости вернула $rc вместо $2"; exit 1; }
}
reject_report 'status: outdated
active: false' 21
reject_report 'status: none
active: false' 21
reject_report "$(printf '%s\n' "$valid_report" | sed 's/^status: valid$/status: outdated/')" 21
# Негодная дата версии: срок обновлений ключом не проверяется, из админки
# такое обновление не ставим (в терминале — предупреждение с отсчётом).
reject_report "$(printf '%s\n' "$valid_report" | sed 's/^status: valid$/status: invalid_release/')" 22
# Бесплатный магазин (v0.9.0+, без ключа или с негодным ключом) обновляется из админки.
for status in none wrong_domain broken; do
	report=$(printf '%s\nlimit: 200\n' "$valid_report" | sed "s/^status: valid\$/status: $status/")
	(check_admin_report) || { echo "FAIL: бесплатный магазин ($status) не обновляется из админки"; exit 1; }
done
reject_report '' 22
reject_report 'status: unknown' 22
reject_report "$(printf '%s\n' "$valid_report" | sed '/^released:/d')" 22
for conflict in postgres schema encoding; do
	reject_report "$valid_report
${conflict}_conflict: несовместимая база" 22
done

# --from-admin приходит с унаследованной блокировкой на fd 9; CLI открывает
# её сам. Чужой fd и неизвестный режим должны останавливать установщик.
if (exec 9>&-; parse_args --from-admin) 2>/dev/null; then
	echo 'FAIL: --from-admin без fd 9 пошёл без блокировки'
	exit 1
fi
if (parse_args --unknown) 2>/dev/null; then
	echo 'FAIL: неизвестный аргумент принят'
	exit 1
fi
if (exec 8>"$lock"; flock -n 8; parse_args) 2>/dev/null; then
	echo 'FAIL: CLI не заметил занятую блокировку'
	exit 1
fi
(parse_args) || { echo 'FAIL: CLI не взял свободную блокировку'; exit 1; }
(
	exec 9>"$lock"
	flock -n 9
	parse_args --from-admin
	[ "$admin_update" = true ]
) || { echo 'FAIL: --from-admin не принял унаследованную блокировку'; exit 1; }

# Коды возврата установщика для службы: 23 — отказ до замены, 24 — откат
# удался, 25 — откат не удался. Сам finish_install проверяем на подделках.
finish_case() {
	# $1 — ожидаемый код, $2 — restore_needed, $3 — crashed, $4 — systemctl stop,
	# $5 — resume_needed, $6 — systemctl start.
	code=0
	(
		restore_needed=$2 crashed=$3 resume_needed=${5:-false} stop_ok=$4 start_ok=${6:-true} unit_saved=false
		bin=/tmp/flycms-test
		unit=/tmp/flycms-test.service unit_prev=/tmp/flycms-test.service.prev
		old_binary=/tmp/flycms-test.old dump=/tmp/flycms-test.sql.gz dir=/tmp
		rm() { :; }
		warn() { :; }
		systemctl() {
			[ "$1" = stop ] && [ "$stop_ok" = false ] && return 1
			[ "$1" = start ] && [ "$start_ok" = false ] && return 1
			return 0
		}
		install() { return 0; }
		wait_ready() { return 0; }
		false || finish_install
	) || code=$?
	[ "$code" = "$1" ] || { echo "FAIL: finish_install вернул $code вместо $1"; exit 1; }
}
finish_case 23 false false true
finish_case 24 true true true
finish_case 25 true true false
finish_case 25 false false true true false

# postgres-upgrade.sh берёт ту же блокировку, что установщик и служба.
if (
	eval "$(sed '$d' ./postgres-upgrade.sh)"
	lock=$testdir/lock
	exec 8>"$lock"
	flock -n 8
	open_lock
) 2>/dev/null; then
	echo 'FAIL: postgres-upgrade.sh не заметил общую блокировку'
	exit 1
fi
(
	eval "$(sed '$d' ./postgres-upgrade.sh)"
	lock=$testdir/lock
	open_lock
) || { echo 'FAIL: postgres-upgrade.sh не взял свободную блокировку'; exit 1; }

# Тег со старым unit не должен требовать служебный файл из будущего.
work=$testdir
version=v0.10.0
unit_new=$testdir/unit
echo '[Service]' >"$unit_new"
prepare_admin_worker
[ -z "$admin_worker" ]
cp flycms.service "$unit_new"
curl() {
	[ "$4" = "https://raw.githubusercontent.com/$repo/$version/admin-update.sh" ]
	cp ./admin-update.sh "$3"
}
prepare_admin_worker
cmp -s ./admin-update.sh "$admin_worker"
echo 'ok: обновление из админки'
