#!/bin/sh
# Только функции установщика: prepare_settings пишет FLYCMS_THEME в
# /etc/flycms.env и не трогает значение, выбранное владельцем.
set -eu
script=${1:-./install.sh}
eval "$(sed '$d' "$script")"

tmp=$(mktemp -d "${TMPDIR:-/var/tmp}/install-theme-XXXXXX")
envfile=$tmp/flycms.env
dir=/opt/flycms
user=flycms
guess=203.0.113.7

# Свежая установка: файл уже есть (адрес и код задавались раньше).
printf 'FLYCMS_HOST=shop.example.ru\nFLYCMS_INSTALL_TOKEN=0123456789abcdef0123456789abcdef\n' >"$envfile"
prepare_settings
[ "$(env_value "$envfile" FLYCMS_THEME '')" = /opt/flycms/theme ] || { echo 'FAIL: FLYCMS_THEME не записан'; exit 1; }

# Повторный запуск (обновление) значение не меняет и не дублирует строку.
prepare_settings
[ "$(grep -c '^FLYCMS_THEME=' "$envfile")" = 1 ] || { echo 'FAIL: FLYCMS_THEME продублирован'; exit 1; }

# Своя папка владельца сохраняется.
printf 'FLYCMS_HOST=shop.example.ru\nFLYCMS_THEME=/srv/shop-theme\n' >"$envfile"
prepare_settings
[ "$(env_value "$envfile" FLYCMS_THEME '')" = /srv/shop-theme ] || { echo 'FAIL: выбор владельца затёрт'; exit 1; }

# Установщик проверяет папку темы на симлинк и создаёт её root:root 0755.
grep -q '\$dir/theme" "\$dir/certs"' "$script" || { echo 'FAIL: папка темы не проверяется на симлинк'; exit 1; }
grep -q 'install -d -o root -g root -m 755 "\$dir/theme"' "$script" || { echo 'FAIL: папка темы создаётся не root:root 0755'; exit 1; }
echo 'ok: FLYCMS_THEME в настройках и папка темы'
