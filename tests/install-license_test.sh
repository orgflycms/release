#!/bin/sh
# Только функции установщика: сеть, systemd и задержки заменены подделками.
set -eu
script=${1:-./install.sh}
FLYCMS_SITE_URL=https://flycms.example
export FLYCMS_SITE_URL
eval "$(sed '$d' "$script")"
version=v99.0.0
sleep() { :; }
report='status: none
active: false
message: Для работы магазина нужен ключ'
out=$(check_license 2>&1)
case "$out" in *'https://flycms.example/pricing'*) ;; *) echo 'FAIL: нет пути покупки'; exit 1 ;; esac
case "$out" in *'/admin/license'*) ;; *) echo 'FAIL: нет пути активации'; exit 1 ;; esac
report='status: valid
active: true'
[ -z "$(check_license 2>&1)" ] || { echo 'FAIL: действующий ключ вызвал предупреждение'; exit 1; }
report='status: none'
[ -z "$(check_license 2>&1)" ] || { echo 'FAIL: старый бинарник без active трактуется как закрытый'; exit 1; }
report='status: outdated'
case "$(check_license 2>&1)" in *'после срока обновлений'*) ;; *) echo 'FAIL: потерян контракт outdated'; exit 1 ;; esac

health_port=18110
health_url=http://127.0.0.1:18110
systemctl() { if [ "$1" = show ]; then echo 12345; fi; }
ss() { echo 'LISTEN users:(("flycms",pid=12345,fd=3))'; }
curl() { printf '%s\n' "$reply"; }
reply='HTTP/1.1 503 Service Unavailable
X-Flycms-License: required

flycms_status:503'
service_responds || { echo 'FAIL: закрытый лицензией процесс не готов'; exit 1; }
reply='HTTP/1.1 503 Service Unavailable

flycms_status:503'
if service_responds; then echo 'FAIL: чужая ошибка 503 признана готовностью'; exit 1; fi
reply='HTTP/1.1 200 OK

flycms_status:200'
service_responds || { echo 'FAIL: обычная готовность потеряна'; exit 1; }
echo 'ok: лицензия, совместимость диагностики и готовность закрытого магазина'
