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
# v0.9.0+: без ключа магазин открыт и бесплатен — обновление без предупреждений.
report='status: none
limit: 200
active: true'
[ -z "$(check_license 2>&1)" ] || { echo 'FAIL: бесплатный магазин получил предупреждение'; exit 1; }
report='status: wrong_domain
limit: 200
active: true'
[ -z "$(check_license 2>&1)" ] || { echo 'FAIL: чужой домен в бесплатной версии получил отсчёт'; exit 1; }
report='status: outdated
limit: 200
active: true
message: Эта версия вышла после срока'
out=$(check_license 2>&1)
case "$out" in *'как бесплатный: до 200 товаров'*) ;; *) echo 'FAIL: версия после срока не названа бесплатной'; exit 1 ;; esac
case "$out" in *'kind=renewal'*) ;; *) echo 'FAIL: нет пути продления'; exit 1 ;; esac
case "$out" in *'будут закрыты'*) echo 'FAIL: бесплатная версия обещает закрытие'; exit 1 ;; esac
report='status: outdated
active: false'
case "$(check_license 2>&1)" in *'будут закрыты'*) ;; *) echo 'FAIL: v0.8 после срока закрывает магазин'; exit 1 ;; esac
# Негодная дата версии: срок обновлений ключом не проверяется, платный
# магазин молча стал бы бесплатным — предупреждение с отсчётом.
report='status: invalid_release
limit: 200
active: true
message: Негодная дата версии'
out=$(check_license 2>&1)
case "$out" in *'негодная дата версии'*) ;; *) echo 'FAIL: invalid_release пропущен'; exit 1 ;; esac
case "$out" in *'как бесплатный: до 200 товаров'*) ;; *) echo 'FAIL: invalid_release не назван бесплатным'; exit 1 ;; esac
case "$out" in *'Обновление продолжится через 30 секунд'*) ;; *) echo 'FAIL: invalid_release без отсчёта'; exit 1 ;; esac

# Тексты установки: ключ обязателен только выпускам v0.8.x.
say() { printf '%s\n' "$*"; }
for v in v0.8.0 v0.8.3; do
	version=$v
	case "$(license_intro)" in *'нужен лицензионный ключ'*) ;; *) echo "FAIL: $v без обязательного ключа"; exit 1 ;; esac
done
for v in v0.7.2 v0.9.0 v0.10.0 dev-build; do
	version=$v
	case "$(license_intro)" in *'не обязателен'*'200 товаров'*) ;; *) echo "FAIL: $v требует ключ"; exit 1 ;; esac
done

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
