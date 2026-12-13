#!/opt/bin/sh
# WG-MANAGER v5.1.6 installer for Keenetic + Entware.
# POSIX / BusyBox ash compatible. Does not alter existing WireGuard peers or keys.
set -u
umask 077

PATH=/opt/bin:/opt/sbin:/bin:/sbin:/usr/bin:/usr/sbin
export PATH HOME=/opt/etc/wg-manager/home SHELL=/bin/sh
unset LD_LIBRARY_PATH LD_PRELOAD

BASE="/opt/etc/wg-manager"
ENDPOINT_FILE="$BASE/endpoint"
BIN="/opt/bin"
INIT="/opt/etc/init.d"
CRON_DIR="/opt/etc/crontabs"
SPOOL_DIR="/opt/var/spool/cron/crontabs"
STAMP="$(date +%Y%m%d-%H%M%S 2>/dev/null || echo unknown)"
BACKUP="$BASE/backup/v5.1.6-$STAMP-$$"

say() { printf '%s\n' "$*"; }
hr() { say '------------------------------------------------------------'; }
step_header() {
    printf '\n\n'
    say '######################################################################'
    say "  $1"
    say '######################################################################'
    say
}
sub_header() {
    printf '\n'
    hr
    say "  $1"
    hr
}
ask() {
    _prompt="$1"; _default="${2-}"
    if [ -n "$_default" ]; then
        printf '%s [%s]: ' "$_prompt" "$_default" >&2
    else
        printf '%s: ' "$_prompt" >&2
    fi
    IFS= read -r _answer || _answer=""
    [ -n "$_answer" ] || _answer="$_default"
    printf '%s' "$_answer"
}
ask_yes() {
    _prompt="$1"; _default="${2-y}"
    while :; do
        if [ "$_default" = y ]; then printf '%s [Y/n]: ' "$_prompt"; else printf '%s [y/N]: ' "$_prompt"; fi
        IFS= read -r _answer || _answer=""
        _answer="$(printf '%s' "$_answer" | tr '[:upper:]' '[:lower:]')"
        [ -n "$_answer" ] || _answer="$_default"
        case "$_answer" in y|yes) return 0;; n|no) return 1;; *) say 'Ответь y или n.';; esac
    done
}
ask_secret() {
    _prompt="$1"
    printf '%s: ' "$_prompt" >&2
    IFS= read -r -s _secret || _secret=""
    printf '\n' >&2
    printf '%s' "$_secret"
}
valid_atom() {
    case "$1" in ''|*[!A-Za-z0-9_.-]*) return 1;; *) return 0;; esac
}
valid_ipv4_prefix() {
    printf '%s\n' "$1" | awk -F. 'NF==3 {for(i=1;i<=3;i++) if($i !~ /^[0-9]+$/ || $i<0 || $i>255) exit 1; exit 0} {exit 1}'
}
valid_email() {
    printf '%s\n' "$1" | grep -Eq '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z][A-Za-z]+$'
}
backup_file() {
    _src="$1"
    [ -f "$_src" ] || return 0
    _rel="$(printf '%s' "$_src" | sed 's#^/##; s#/#_#g')"
    mkdir -p "$BACKUP/files" || return 1
    cp -p "$_src" "$BACKUP/files/$_rel" || return 1
}

say '============================================================'
say '             WG-MANAGER v5.1.6 — УСТАНОВЩИК'
say '============================================================'
say 'Этот установщик объединяет WireGuard-менеджер, DuckDNS и уведомления.'
say 'Существующие WireGuard-пиры, ключи и SSH-пароль он не меняет.'
say 'Все старые файлы, которые будут заменены, копируются в резервную папку.'
say 'КАК ОТВЕЧАТЬ: нажми Enter, чтобы принять значение в квадратных скобках. В вопросах [Y/n] Enter означает «да», а в [y/N] Enter означает «нет». Пароли и токены вводятся скрыто.'
say

[ "$(id -u 2>/dev/null || echo 1)" = 0 ] || { say 'ОШИБКА: запусти установщик от root из Entware.'; exit 1; }
[ -d /opt/bin ] && [ -w /opt ] || { say 'ОШИБКА: /opt не смонтирован или недоступен для записи.'; exit 1; }
command -v opkg >/dev/null 2>&1 || { say 'ОШИБКА: opkg не найден. Entware не готов.'; exit 1; }
mkdir -p "$BASE" "$BIN" "$INIT" "$CRON_DIR" "$BASE/secrets" "$BASE/state" "$BASE/clients" "$BASE/backup" "$BASE/home/.ssh" || exit 1
chmod 700 "$BASE" "$BASE/secrets" "$BASE/state" "$BASE/home" "$BASE/home/.ssh"

step_header 'ШАГ 1/7 — SSH-доступ к Keenetic'
say 'Нужен SSH-доступ к самому Keenetic, а не пароль Entware или Bloom.'
say 'Где включить SSH: веб-интерфейс Keenetic → Настройки системы → Обновление и компоненты KeeneticOS → Параметры компонентов.'
say 'Установи системный компонент «SSH-сервер». После установки он включается автоматически.'
say 'Доступ оставь только из домашней сети (уровень безопасности private); открывать SSH в Интернет не требуется.'
say 'Для входа используется пользователь admin и пароль администратора Keenetic, а не пароль Entware или Bloom.'
say 'Официальная инструкция: https://support.keenetic.com/hero/kn-1013/en/22340-ssh-remote-access-to-the-router-command-line.html'
say 'Пароль вводится скрыто и сохраняется только в /opt/etc/wg-manager/ssh.pass.'
say 'Не отправляй этот пароль в чат и не включай его в резервные копии.'
if [ -s "$BASE/ssh.pass" ]; then
    say 'Найден существующий пароль SSH администратора Keenetic. Обычно его менять не нужно.'
    say 'Y — заменить сохранённый пароль, если пароль администратора Keenetic изменился. N/Enter — оставить прежний.'
    if ask_yes 'Заменить сохранённый пароль SSH новым?' n; then
        _sshpass="$(ask_secret 'Введи новый пароль администратора Keenetic')"
        [ -n "$_sshpass" ] || { say 'Пустой пароль недопустим. Установка остановлена.'; exit 1; }
        printf '%s\n' "$_sshpass" > "$BASE/ssh.pass.tmp" || exit 1
        unset _sshpass
        chmod 600 "$BASE/ssh.pass.tmp"
        mv "$BASE/ssh.pass.tmp" "$BASE/ssh.pass" || exit 1
    else
        say 'Существующий пароль оставлен без изменений.'
    fi
else
    _sshpass="$(ask_secret 'Введи пароль администратора Keenetic')"
    [ -n "$_sshpass" ] || { say 'Пустой пароль недопустим. Установка остановлена.'; exit 1; }
    printf '%s\n' "$_sshpass" > "$BASE/ssh.pass" || exit 1
    unset _sshpass
    chmod 600 "$BASE/ssh.pass"
fi

[ ! -s "$BASE/ssh.pass" ] || chmod 600 "$BASE/ssh.pass"
_SSH_PORT_DEFAULT=22
if [ -s "$BASE/ssh-port" ]; then
    _v="$(cat "$BASE/ssh-port" 2>/dev/null || true)"
    case "$_v" in ''|*[!0-9]*) ;; *) _SSH_PORT_DEFAULT="$_v";; esac
fi
say 'Обычно используется порт 22. Если ты отдельно не менял SSH-порт Keenetic, просто нажми Enter.'
SSH_PORT="$(ask 'SSH-порт локального Keenetic CLI' "$_SSH_PORT_DEFAULT")"
case "$SSH_PORT" in ''|*[!0-9]*) say 'SSH-порт должен быть числом.'; exit 1;; esac
[ "$SSH_PORT" -ge 1 ] && [ "$SSH_PORT" -le 65535 ] || { say 'SSH-порт вне диапазона 1–65535.'; exit 1; }

step_header 'ШАГ 2/7 — Проверка зависимостей'
say 'Архитектуры Entware (opkg сам выберет совместимые пакеты):'
opkg print-architecture 2>/dev/null || true
OPKG_UPDATED='no'
ensure_opkg_index() {
    if [ "$OPKG_UPDATED" = no ]; then
        say 'Обновляю список пакетов Entware...'
        opkg update || say 'ВНИМАНИЕ: opkg update не удался; попробую использовать имеющийся кэш пакетов.'
        OPKG_UPDATED='yes'
    fi
}
install_pkg_for() {
    _cmd="$1"; _pkg="$2"; _required="$3"
    _found="$(command -v "$_cmd" 2>/dev/null || true)"
    case "$_found" in
        /opt/*) say "OK: $_cmd ($_found)"; return 0 ;;
    esac
    if [ "$_required" = optional ]; then
        say "Не найден Entware-бинарник $_cmd (необязательный компонент)."
        return 1
    fi
    say "Entware-бинарник $_cmd не найден${_found:+ (есть только $_found)}. Устанавливаю пакет $_pkg ..."
    ensure_opkg_index
    opkg install "$_pkg" || { say "ОШИБКА: не удалось установить $_pkg."; return 1; }
    _found="$(command -v "$_cmd" 2>/dev/null || true)"
    case "$_found" in /opt/*) say "OK: $_cmd ($_found)";; *) say "ОШИБКА: после установки $_pkg Entware-команда $_cmd не появилась (найдено: ${_found:-ничего})."; return 1;; esac
    return 0
}
install_pkg_for expect expect required || exit 1
install_pkg_for wg wireguard-tools required || exit 1
install_pkg_for qrencode qrencode required || exit 1
install_pkg_for curl curl required || exit 1
_IP_PATH="$(command -v ip 2>/dev/null || true)"
case "$_IP_PATH" in
    /opt/*) say "OK: Entware ip ($_IP_PATH)" ;;
    *)
        say "Команда ip найдена вне Entware (${_IP_PATH:-не найдена}); устанавливаю ip-full Entware для предсказуемого синтаксиса."
        ensure_opkg_index
        opkg install ip-full || { say 'ОШИБКА: не удалось установить ip-full.'; exit 1; }
        _IP_PATH="$(command -v ip 2>/dev/null || true)"
        case "$_IP_PATH" in /opt/*) say "OK: Entware ip ($_IP_PATH)";; *) say 'ОШИБКА: после установки ip-full не найден Entware-бинарник ip.'; exit 1;; esac
        ;;
esac
if opkg list-installed 2>/dev/null | /opt/bin/busybox grep -q '^ca-bundle '; then
    say 'OK: пакет ca-bundle'
else
    say 'Не найден ca-bundle. Устанавливаю...'
    ensure_opkg_index
    opkg install ca-bundle || { say 'ОШИБКА: не удалось установить ca-bundle.'; exit 1; }
fi
CA_FILE=''
for _ca_candidate in /opt/etc/ssl/certs/ca-certificates.crt /opt/etc/ssl/cert.pem /opt/etc/ssl/certs/ca-bundle.crt /opt/etc/ssl/ca-bundle.pem /opt/etc/ssl/certs.pem; do
    if [ -s "$_ca_candidate" ]; then CA_FILE="$_ca_candidate"; break; fi
done
if [ -z "$CA_FILE" ]; then
    say 'Файл CA-сертификатов после установки ca-bundle не найден. Пробую поставить ca-certificates...'
    ensure_opkg_index
    opkg install ca-certificates || { say 'ОШИБКА: не удалось установить ca-certificates.'; exit 1; }
    for _ca_candidate in /opt/etc/ssl/certs/ca-certificates.crt /opt/etc/ssl/cert.pem /opt/etc/ssl/certs/ca-bundle.crt /opt/etc/ssl/ca-bundle.pem /opt/etc/ssl/certs.pem; do
        if [ -s "$_ca_candidate" ]; then CA_FILE="$_ca_candidate"; break; fi
    done
fi
[ -n "$CA_FILE" ] || { say 'ОШИБКА: пакет CA установлен, но пригодный файл сертификатов не найден. HTTPS/DDNS нельзя настроить безопасно.'; exit 1; }
say "CA bundle: $CA_FILE"
install_pkg_for msmtp msmtp optional

# Use the already-installed Dropbear client when present; do not install a second SSH stack.
# If no SSH client exists, install the Entware OpenSSH client.
if ! command -v ssh >/dev/null 2>&1; then
    say 'SSH-клиент не найден. Устанавливаю openssh-client...'
    ensure_opkg_index
    opkg install openssh-client || { say 'Не удалось установить openssh-client.'; exit 1; }
fi
SSH_BIN="$(command -v ssh 2>/dev/null || true)"
SSH_VERSION="$("$SSH_BIN" -V 2>&1 || true)"
case "$SSH_VERSION" in
    *Dropbear*) SSH_KIND='dropbear'; say "SSH-клиент: Dropbear ($SSH_BIN)." ;;
    *OpenSSH*) SSH_KIND='openssh'; say "SSH-клиент: OpenSSH ($SSH_BIN)." ;;
    *)
        say "ОШИБКА: не удалось определить SSH-клиент ($SSH_BIN)."
        say 'Ожидается Dropbear или OpenSSH. Выполни ssh -V и проверь пакет Entware.'
        exit 1
        ;;
esac

# BusyBox from Entware normally includes crond. Confirm the applet and recreate
# its symlink if package installation left it missing.
if [ ! -x /opt/bin/busybox ] || ! /opt/bin/busybox --list 2>/dev/null | /opt/bin/busybox grep -qx crond; then
    say 'ОШИБКА: установленный BusyBox Entware не содержит applet crond.'
    say 'Этот выпуск использует штатный BusyBox crond; установка остановлена без изменения cron.'
    exit 1
fi
if [ ! -x /opt/bin/sh ]; then
    /opt/bin/busybox --list 2>/dev/null | /opt/bin/busybox grep -qx sh || { say 'ОШИБКА: BusyBox не содержит applet sh.'; exit 1; }
    ln -s /opt/bin/busybox /opt/bin/sh || { say 'Не удалось создать /opt/bin/sh.'; exit 1; }
fi
if [ ! -x /opt/sbin/crond ]; then
    ln -s /opt/bin/busybox /opt/sbin/crond || { say 'Не удалось создать ссылку /opt/sbin/crond.'; exit 1; }
fi
if [ ! -r "$INIT/rc.func" ] || [ ! -x "$INIT/rc.unslung" ]; then
    say 'Не найден полный механизм автозапуска Entware. Восстанавливаю пакет opt-ndmsv2...'
    ensure_opkg_index
    if opkg list-installed 2>/dev/null | /opt/bin/busybox grep -q '^opt-ndmsv2 '; then
        opkg install --force-reinstall opt-ndmsv2 || { say 'Не удалось восстановить opt-ndmsv2; автозапуск не может быть настроен.'; exit 1; }
    else
        opkg install opt-ndmsv2 || { say 'Не удалось установить opt-ndmsv2; автозапуск не может быть настроен.'; exit 1; }
    fi
fi
[ -r "$INIT/rc.func" ] && [ -x "$INIT/rc.unslung" ] || { say 'ОШИБКА: rc.func или rc.unslung отсутствует после установки opt-ndmsv2.'; exit 1; }
# Populate missing command links from the already installed Entware BusyBox.
# Do not overwrite any existing command or symlink.
for _cmd in awk sed grep sort tr head tail date wc tar find chmod killall pidof ps cp ln mkdir mv rm rmdir sleep cat; do
    if ! command -v "$_cmd" >/dev/null 2>&1; then
        if /opt/bin/busybox --list 2>/dev/null | /opt/bin/busybox grep -qx "$_cmd" && [ ! -e "$BIN/$_cmd" ] && [ ! -L "$BIN/$_cmd" ]; then
            ln -s /opt/bin/busybox "$BIN/$_cmd" 2>/dev/null || true
        fi
    fi
done
for _cmd in ip awk sed grep sort tr head tail date wc tar find chmod killall pidof ps cp ln mkdir mv rm rmdir sleep cat; do
    command -v "$_cmd" >/dev/null 2>&1 || { say "ОШИБКА: системная команда $_cmd отсутствует даже после проверки BusyBox. Установи пакет, предоставляющий её, затем повтори установку."; exit 1; }
done
[ -x "$BASE/keenetic-cli.exp" ] || say 'SSH helper будет создан из встроенного шаблона.'

# Backup files that the installer may replace. Secret files are never copied into this backup.
mkdir -p "$BACKUP" "$BACKUP/init" || exit 1
for f in "$BIN/wg-manager" "$BIN/wg-manager-check" "$BIN/wg-ip-watch" "$BIN/wg-manager-install-v5" "$BASE/keenetic-cli.exp" "$BASE/ssh-port" "$BASE/manager.conf" "$BASE/ip-watch.conf" "$BASE/endpoint" "$CRON_DIR/root" "$SPOOL_DIR/root" "$INIT/S05crond" "$INIT/S10cron" "$INIT/S99crond" "$INIT/S99wg-manager-cron"; do
    backup_file "$f" || { say "ОШИБКА резервного копирования $f"; exit 1; }
done
say "Резервная копия заменяемых файлов: $BACKUP"
say 'Файлы ssh.pass, ddns.token и msmtprc в архив не копируются.'
printf '%s\n' "$SSH_PORT" > "$BASE/ssh-port" || exit 1
chmod 600 "$BASE/ssh-port"

step_header 'ШАГ 3/7 — WireGuard: обнаружение или создание сервера'
sub_header 'Что мастер сделает автоматически'
say 'WG-MANAGER работает с классическим нативным WireGuard Keenetic: «Другие подключения → WireGuard». Отдельное приложение WireGuard VPN Server пока не поддерживается.'
say 'Если классический WireGuard уже существует, мастер обнаружит его и НЕ будет пересоздавать ключи или удалять пиры.'
say 'Если интерфейса нет, мастер сможет создать его сам через Keenetic CLI: сгенерирует ключи, задаст адрес, MTU, UDP-порт, private и NAT.'
say 'Для создания нужен установленный системный компонент Keenetic «WireGuard VPN» и рабочий SSH-доступ администратора.'
say 'Адрес сервера и подсеть клиентов связаны. По умолчанию: 10.77.77.1/24; клиенты получат адреса 10.77.77.2, 10.77.77.3 и далее.'
say 'Нажимай Enter для рекомендованного значения. Если интерфейс уже есть, его реальные IP, MTU и порт будут предложены как значения по умолчанию.'
say 'Если интерфейса нет, ответ Y ниже создаст его на Keenetic; N пропустит создание и оставит только DDNS/уведомления.'

sub_header 'Имена интерфейсов'
_cli_default='Wireguard0'
_old_linux=''
_old_subnet=''
_old_mtu=''
_old_dns='1.1.1.1'
_old_port='51820'
_old_server_addr=''
_old_auto_create='yes'
if [ -r "$BASE/manager.conf" ]; then
    _v="$(sed -n 's/^WG_CLI_IFACE=//p' "$BASE/manager.conf" | head -n 1)"; [ -n "$_v" ] && _cli_default="$_v"
    _old_linux="$(sed -n 's/^WG_LINUX_IFACE=//p' "$BASE/manager.conf" | head -n 1)"
    _old_subnet="$(sed -n 's/^WG_SUBNET=//p' "$BASE/manager.conf" | head -n 1)"
    _old_mtu="$(sed -n 's/^WG_MTU=//p' "$BASE/manager.conf" | head -n 1)"
    _v="$(sed -n 's/^WG_DNS=//p' "$BASE/manager.conf" | head -n 1)"; [ -n "$_v" ] && _old_dns="$_v"
    _v="$(sed -n 's/^WG_PORT=//p' "$BASE/manager.conf" | head -n 1)"; [ -n "$_v" ] && _old_port="$_v"
    _old_server_addr="$(sed -n 's/^WG_SERVER_ADDR=//p' "$BASE/manager.conf" | head -n 1)"
    _v="$(sed -n 's/^WG_AUTO_CREATE=//p' "$BASE/manager.conf" | head -n 1)"; [ -n "$_v" ] && _old_auto_create="$_v"
fi

# Detect Linux WireGuard interfaces. ip -o adds a colon after the device name.
_detected_ifaces="$(wg show interfaces 2>/dev/null | tr ' ' '\n' | awk 'NF{print}')"
if [ -z "$_detected_ifaces" ]; then
    _detected_ifaces="$(ip -o link show 2>/dev/null | awk -F': ' '{name=$2; sub(/:.*/, "", name); sub(/@.*/, "", name); if(name ~ /^(nwg|wg)[0-9]+$/) print name}')"
fi
_detected_count="$(printf '%s\n' "$_detected_ifaces" | awk 'NF{n++} END{print n+0}')"
_linux_default='nwg0'
if [ -n "$_old_linux" ] && ip link show "$_old_linux" >/dev/null 2>&1; then
    _linux_default="$_old_linux"
elif [ "$_detected_count" -eq 1 ]; then
    _linux_default="$(printf '%s\n' "$_detected_ifaces" | awk 'NF{print; exit}')"
elif [ -n "$_old_linux" ]; then
    _linux_default="$_old_linux"
fi

say 'Имя интерфейса в CLI — системное имя подключения Keenetic. Для первого сервера обычно Wireguard0; Enter оставляет его.'
WG_CLI_IFACE="$(ask 'Имя интерфейса в Keenetic CLI' "$_cli_default")"
valid_atom "$WG_CLI_IFACE" || { say 'Некорректное имя интерфейса CLI.'; exit 1; }
if [ "$_detected_count" -eq 1 ]; then
    WG_LINUX_IFACE="$_linux_default"
    say "Linux-интерфейс обнаружен автоматически: $WG_LINUX_IFACE. Вручную вводить его не нужно."
elif [ "$_detected_count" -eq 0 ] && { [ -z "$_old_linux" ] || ! ip link show "$_old_linux" >/dev/null 2>&1; }; then
    WG_LINUX_IFACE='nwg0'
    say 'Linux-интерфейса WireGuard пока нет. Для нового Wireguard0 ожидается nwg0; после создания мастер сам проверит фактическое имя и при необходимости исправит его.'
else
    say 'Это внутреннее имя WireGuard в Linux/Entware. Если не знаешь, оставь предложенное значение; при единственном обнаруженном интерфейсе оно уже определено автоматически.'
    WG_LINUX_IFACE="$(ask 'Имя Linux-интерфейса WireGuard' "$_linux_default")"
fi
valid_atom "$WG_LINUX_IFACE" || { say 'Некорректное имя Linux-интерфейса.'; exit 1; }

# Existing live interface is authoritative. Old manager.conf must never override it.
sub_header 'Адрес и сетевые параметры'
_server_addr_default="${_old_server_addr:-}"
[ -n "$_server_addr_default" ] || { [ -n "$_old_subnet" ] && _server_addr_default="$_old_subnet.1/24"; }
[ -n "$_server_addr_default" ] || _server_addr_default='10.77.77.1/24'
_mtu_default="${_old_mtu:-1324}"
_port_default="${_old_port:-51820}"
if ip link show "$WG_LINUX_IFACE" >/dev/null 2>&1; then
    _live_addr="$(ip -4 -o addr show dev "$WG_LINUX_IFACE" 2>/dev/null | awk 'NR==1 {print $4}')"
    case "$_live_addr" in */*) _server_addr_default="$_live_addr";; esac
    _live_mtu="$(ip link show "$WG_LINUX_IFACE" 2>/dev/null | sed -n 's/.*mtu \([0-9][0-9]*\).*/\1/p' | head -n 1)"
    case "$_live_mtu" in ''|*[!0-9]*) ;; *) _mtu_default="$_live_mtu";; esac
    _live_port="$(wg show "$WG_LINUX_IFACE" listen-port 2>/dev/null || true)"
    case "$_live_port" in ''|*[!0-9]*) ;; *) [ "$_live_port" -gt 0 ] 2>/dev/null && _port_default="$_live_port";; esac
fi
say 'Это внутренний адрес самого роутера внутри VPN, а не внешний IP провайдера. Рекомендуемое значение: 10.77.77.1/24; клиентам будут выдаваться 10.77.77.2, .3 и далее.'
say 'Если WireGuard уже существует, мастер подставит его фактический адрес. Оставь его без изменений: адрес интерфейса и адреса клиентов обязаны быть в одной подсети.'
WG_SERVER_ADDR="$(ask 'IPv4-адрес WireGuard на роутере' "$_server_addr_default")"
printf '%s\n' "$WG_SERVER_ADDR" | awk -F'[./]' 'NF==5 {for(i=1;i<=4;i++) if($i !~ /^[0-9]+$/ || $i<0 || $i>255) exit 1; if($5 != 24 || $1==0 || $1>=224 || $1==127 || ($1==169 && $2==254) || $4==0 || $4==255) exit 1; exit 0} {exit 1}' || { say 'Нужен обычный IPv4-адрес хоста с маской /24, например 10.77.77.1/24. Нельзя указывать адрес сети (.0), broadcast (.255), loopback или multicast.'; exit 1; }
WG_SERVER_IP="${WG_SERVER_ADDR%/*}"
WG_SUBNET="$(printf '%s\n' "$WG_SERVER_IP" | awk -F. '{print $1 "." $2 "." $3}')"

say 'MTU — размер пакета в VPN-туннеле. Для нового сервера рекомендуем 1324; если WireGuard уже работает, мастер подставит фактическое значение и не будет сам менять MTU существующего интерфейса.'
WG_MTU="$(ask 'MTU клиентских профилей и нового интерфейса' "$_mtu_default")"
case "$WG_MTU" in *[!0-9]*|'') say 'MTU должен быть числом.'; exit 1;; esac
[ "$WG_MTU" -ge 576 ] && [ "$WG_MTU" -le 9000 ] || { say 'MTU должен быть в диапазоне 576–9000.'; exit 1; }
say 'DNS будет записан в конфигурации телефона/ПК. Это не меняет DNS самого Keenetic или Bloom.'
WG_DNS="$(ask 'DNS для клиентских профилей' "$_old_dns")"
printf '%s\n' "$WG_DNS" | awk -F. 'NF==4 {for(i=1;i<=4;i++) if($i !~ /^[0-9]+$/ || $i<0 || $i>255) exit 1; exit 0} {exit 1}' || { say 'Укажи корректный IPv4 DNS-сервер.'; exit 1; }
say 'Это UDP-порт, который будет слушать WireGuard на роутере. Для нового сервера по умолчанию 51820; у существующего интерфейса мастер сам подставит его реальный порт. Этот же порт попадёт в endpoint новых клиентских профилей.'
say 'Если перед роутером есть отдельный NAT/порт-форвардинг, внешний UDP-порт должен быть перенаправлен на этот локальный порт.'
WG_PORT="$(ask 'UDP-порт WireGuard для endpoint' "$_port_default")"
case "$WG_PORT" in *[!0-9]*|'') say 'Порт должен быть числом.'; exit 1;; esac
[ "$WG_PORT" -ge 1 ] && [ "$WG_PORT" -le 65535 ] || { say 'Порт вне диапазона 1–65535.'; exit 1; }
sub_header 'Создание сервера'
say 'Y (рекомендуется) — мастер сам создаст классический WireGuard на роутере, если его ещё нет: Keenetic сгенерирует серверные ключи, а скрипт задаст адрес, MTU, UDP-порт, private и NAT.'
say 'N — пропустить создание. Выбирай только если сейчас нужен один DDNS/почта или ты намеренно создашь WireGuard позже вручную.'
say 'Создание произойдёт на шаге 7/7 после проверки SSH. Если сервер уже существует, он не пересоздаётся независимо от ответа: ключи и пиры сохраняются.'
if [ "$_old_auto_create" = no ]; then _auto_default='n'; else _auto_default='y'; fi
if ask_yes 'Автоматически создать классический WireGuard-интерфейс, если он ещё не существует?' "$_auto_default"; then WG_AUTO_CREATE='yes'; else WG_AUTO_CREATE='no'; fi

cat > "$BASE/manager.conf.tmp" <<EOF
WG_CLI_IFACE=$WG_CLI_IFACE
WG_LINUX_IFACE=$WG_LINUX_IFACE
WG_SUBNET=$WG_SUBNET
WG_SERVER_ADDR=$WG_SERVER_ADDR
WG_MTU=$WG_MTU
WG_DNS=$WG_DNS
WG_PORT=$WG_PORT
WG_AUTO_CREATE=$WG_AUTO_CREATE
EOF
mv "$BASE/manager.conf.tmp" "$BASE/manager.conf"
chmod 600 "$BASE/manager.conf"
if ip link show "$WG_LINUX_IFACE" >/dev/null 2>&1; then
    say "Существующий Linux WireGuard-интерфейс $WG_LINUX_IFACE обнаружен. Его ключи и пиры не будут пересоздаваться."
else
    say "Linux-интерфейс $WG_LINUX_IFACE пока не найден. Если в Keenetic его тоже нет, мастер создаст его на шаге 7/7."
fi

[ ! -f "$BASE/endpoint" ] || chmod 600 "$BASE/endpoint"

step_header 'ШАГ 4/7 — DDNS (динамический DNS)'
sub_header 'Выбор WAN-интерфейса'
say 'DDNS нужен, чтобы телефон/ПК находили этот роутер по постоянному доменному имени, даже когда провайдер меняет публичный IP.'
say 'Если DuckDNS включён, endpoint для новых клиентов будет взят из домена и UDP-порта выше. Не используй имя, которое уже обслуживает другой роутер.'
say 'НАСТРОЙКА DUCKDNS — ПО ПУНКТАМ:'
say '  1) Открой сайт: https://www.duckdns.org/'
say '  2) Войди в DuckDNS тем аккаунтом, которым будешь управлять доменом.'
say '  3) На этой же странице найди поле Token и скопируй токен. Это длинная строка; пароль от почты здесь не нужен.'
say '  4) В блоке Domains создай отдельное имя для ЭТОГО роутера, нажми Add Domain и проверь, что оно появилось в списке.'
say '  5) В следующем вопросе введи только имя до .duckdns.org. Например, для my-router.duckdns.org введи my-router.'
say '  6) Вставь скопированный Token в скрытое поле. Не отправляй токен в чат и не публикуй его.'
say 'ВАЖНО: не используй один домен на двух роутерах. Каждый роутер должен обновлять собственную запись, иначе они будут перезаписывать IP друг друга.'
say 'Если WAN показывает 100.64.x.x–100.127.x.x или другой частный адрес, это CGNAT/серый IPv4. Мастер не отправит его в DuckDNS и не подменит VPN-адресом. При включённом PPPoE watcher попробует переподключить WAN и обновит домен после получения публичного IPv4.'

# Select the physical WAN interface explicitly when a policy VPN changes the default route.
_detected_wan="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}')"
_old_wan=''
if [ -r "$BASE/ip-watch.conf" ]; then
    _old_wan="$(sed -n 's/^WAN_IFACE=//p' "$BASE/ip-watch.conf" | head -n 1)"
fi
_wan_default="${_old_wan:-${_detected_wan:-auto}}"
say 'WAN-интерфейс — физический канал провайдера. Если в твоей сети провайдер работает через PPPoE, обычно это ppp0.'
say 'Если Bloom использует VPN и меняет маршрут по умолчанию, не выбирай интерфейс VPN. Нажми Enter для показанного физического WAN, например ppp0.'
WAN_IFACE="$(ask 'WAN-интерфейс (auto или имя, например ppp0)' "$_wan_default")"
case "$WAN_IFACE" in auto) ;; *) valid_atom "$WAN_IFACE" || { say 'Некорректное имя WAN-интерфейса.'; exit 1; };; esac
if [ "$WAN_IFACE" != auto ] && ! ip link show "$WAN_IFACE" >/dev/null 2>&1; then
    say "ВНИМАНИЕ: интерфейс $WAN_IFACE сейчас не найден. Проверь имя; можно продолжить, если интерфейс поднимается не постоянно."
    ask_yes 'Оставить это имя WAN-интерфейса?' n || exit 1
fi
if [ "$WAN_IFACE" = auto ]; then _test_wan_iface="$_detected_wan"; else _test_wan_iface="$WAN_IFACE"; fi
WAN_TEST_IP='0.0.0.0'
if [ -n "$_test_wan_iface" ]; then
    WAN_TEST_IP="$(ip -4 -o addr show dev "$_test_wan_iface" scope global 2>/dev/null | awk 'NR==1 {sub(/\/.*/, "", $4); print $4}')"
fi
[ -n "$WAN_TEST_IP" ] || WAN_TEST_IP='0.0.0.0'
is_non_public_installer() {
    printf '%s\n' "$1" | awk -F. '
        NF != 4 { exit 0 }
        { for(i=1;i<=4;i++) if($i !~ /^[0-9]+$/ || $i<0 || $i>255) exit 0 }
        { a=$1; b=$2; c=$3
          if(a==0 || a==10 || a==127 || a>=224 || (a==169 && b==254) ||
             (a==172 && b>=16 && b<=31) || (a==192 && b==168) ||
             (a==100 && b>=64 && b<=127) || (a==192 && b==0 && c==0) ||
             (a==192 && b==0 && c==2) || (a==198 && (b==18 || b==19)) ||
             (a==198 && b==51 && c==100) || (a==203 && b==0 && c==113)) exit 0
          exit 1
        }'
}
say "WAN для проверки: ${_test_wan_iface:-не определён}, IPv4: $WAN_TEST_IP"
DDNS_ENABLED='no'
DDNS_PROVIDER='none'
DDNS_DOMAIN=''
_old_reconnect_method='none'
if [ -r "$BASE/ip-watch.conf" ]; then
    _v="$(sed -n 's/^RECONNECT_METHOD=//p' "$BASE/ip-watch.conf" | head -n 1)"
    [ -n "$_v" ] && _old_reconnect_method="$_v"
fi
sub_header 'Домен DuckDNS и токен'
DDNS_TOKEN_FILE="$BASE/secrets/duckdns.token"
_ddns_default='y'
if [ -r "$BASE/ip-watch.conf" ]; then
    _old_ddns_enabled="$(sed -n 's/^DDNS_ENABLED=//p' "$BASE/ip-watch.conf" | head -n 1)"
    [ "$_old_ddns_enabled" = no ] && _ddns_default='n'
fi
_old_domain=''
if [ -r /opt/ip_check.sh ]; then
    _old_domain="$(sed -n "s/.*domains=\([A-Za-z0-9-]*\).*/\1/p" /opt/ip_check.sh | head -n 1)"
fi
if [ -r "$BASE/ip-watch.conf" ]; then
    _v="$(sed -n 's/^DDNS_DOMAIN=//p' "$BASE/ip-watch.conf" | head -n 1)"; [ -n "$_v" ] && _old_domain="$_v"
fi
if [ -s "$DDNS_TOKEN_FILE" ]; then
    say 'Найден сохранённый токен DuckDNS в каталоге менеджера.'
elif [ -s /opt/etc/duckdns.token ]; then
    cp /opt/etc/duckdns.token "$DDNS_TOKEN_FILE" || exit 1
    chmod 600 "$DDNS_TOKEN_FILE"
    say 'Найден старый /opt/etc/duckdns.token. Он скопирован в защищённый каталог менеджера; исходный файл оставлен без изменений.'
fi
if ask_yes 'Включить автоматическое обновление DuckDNS?' "$_ddns_default"; then
    DDNS_ENABLED='yes'
    DDNS_PROVIDER='duckdns'
    say 'Введи только левую часть домена: например my-router, а не my-router.duckdns.org.'
    DDNS_DOMAIN="$(ask 'Имя домена DuckDNS без .duckdns.org' "$_old_domain")"
    DDNS_DOMAIN="$(printf '%s' "$DDNS_DOMAIN" | sed 's/\.duckdns\.org$//')"
    case "$DDNS_DOMAIN" in ''|[-]*|*-|*[!A-Za-z0-9-]*) say 'Недопустимое имя домена DuckDNS: разрешены буквы, цифры и дефис; первый и последний символ должны быть буквой или цифрой.'; exit 1;; esac
    [ "${#DDNS_DOMAIN}" -le 63 ] || { say 'Имя домена DuckDNS слишком длинное.'; exit 1; }
    if [ ! -s "$DDNS_TOKEN_FILE" ] || ask_yes 'Заменить сохранённый токен новым?' n; then
        say 'Скопируй Token со страницы DuckDNS. Ввод не будет отображаться на экране.'
        _token="$(ask_secret 'Токен DuckDNS')"
        [ -n "$_token" ] || { say 'Токен пустой. Установка остановлена.'; exit 1; }
        umask 077
        printf '%s\n' "$_token" > "$DDNS_TOKEN_FILE" || exit 1
        unset _token
        chmod 600 "$DDNS_TOKEN_FILE"
    fi
    _ddns_first=''
    if is_non_public_installer "$WAN_TEST_IP"; then
        say 'Проверку обновления DuckDNS сейчас пропускаю: на выбранном WAN нет публичного IPv4.'
        say 'Важно: я не отправляю пустой IP и не позволяю DuckDNS определить адрес через VPN-маршрут.'
        say 'После появления публичного IPv4 watcher передаст DuckDNS именно адрес выбранного WAN.'
        say 'Ответ Y здесь означает: сохранить домен и токен, но НЕ отправлять сейчас адрес 100.64.x.x. На шаге 6 можно разрешить watcher переподключать PPPoE через pppd.'
        ask_yes 'Сохранить токен и продолжить без проверки обновления?' y || exit 1
    else
        say "Проверяю DuckDNS, передавая явно WAN IPv4 $WAN_TEST_IP. Запись домена может обновиться на этот адрес."
        _ddns_token_tmp="$BASE/secrets/duckdns-check.$$"
        tr -d '\015\012\011\040' < "$DDNS_TOKEN_FILE" > "$_ddns_token_tmp" || exit 1
        chmod 600 "$_ddns_token_tmp"
        _ddns_answer="$(curl --cacert "$CA_FILE" -fsS --max-time 20 --get 'https://www.duckdns.org/update' \
            --data-urlencode "domains=$DDNS_DOMAIN" \
            --data-urlencode "token@$_ddns_token_tmp" \
            --data-urlencode "ip=$WAN_TEST_IP" \
            --data-urlencode 'verbose=true' 2>/dev/null || true)"
        rm -f "$_ddns_token_tmp"
        _ddns_first="$(printf '%s\n' "$_ddns_answer" | sed -n '1p' | tr -d '\r')"
        if [ "$_ddns_first" = OK ]; then
            say 'DuckDNS ответил OK. Токен, домен и WAN IPv4 приняты.'
            printf '%s\n' "$_ddns_answer" | sed -n '2,3p'
        else
            say "ВНИМАНИЕ: DuckDNS не подтвердил обновление (ответ: ${_ddns_answer:-пусто})."
            say 'Проверь домен и токен. Автоматическая проверка будет повторяться после настройки.'
            ask_yes 'Продолжить установку с сохранёнными данными?' y || exit 1
        fi
    fi
fi
if [ "$DDNS_ENABLED" = yes ]; then
    _new_endpoint="$DDNS_DOMAIN.duckdns.org:$WG_PORT"
    _current_endpoint="$(cat "$BASE/endpoint" 2>/dev/null || true)"
    if [ -z "$_current_endpoint" ]; then
        printf '%s\n' "$_new_endpoint" > "$BASE/endpoint"
        chmod 600 "$BASE/endpoint"
        say "Endpoint установлен: $_new_endpoint"
    else
        # When changing the DDNS hostname, preserve the saved external port.
        # It may intentionally differ from the local WireGuard listen-port
        # because an upstream NAT forwards a different public UDP port.
        case "$_current_endpoint" in
            *:*)
                _saved_endpoint_port="${_current_endpoint##*:}"
                case "$_saved_endpoint_port" in
                    ''|*[!0-9]*) ;;
                    *) _new_endpoint="$DDNS_DOMAIN.duckdns.org:$_saved_endpoint_port" ;;
                esac
                ;;
        esac
        if [ "$_current_endpoint" = "$_new_endpoint" ]; then
            say "Endpoint уже указывает на $_new_endpoint."
        elif ask_yes "Обновить endpoint для новых клиентов на $_new_endpoint (с сохранением внешнего UDP-порта)?" y; then
            printf '%s\n' "$_new_endpoint" > "$BASE/endpoint"
            chmod 600 "$BASE/endpoint"
            say "Endpoint обновлён: $_new_endpoint"
        else
            say "Существующий endpoint оставлен без изменений: $_current_endpoint"
        fi
    fi
elif [ ! -s "$BASE/endpoint" ]; then
    if ip link show "$WG_LINUX_IFACE" >/dev/null 2>&1; then
        say 'DDNS отключён. Для подключения извне нужен публичный статический IP или отдельное доменное имя.'
        say 'Endpoint — адрес, по которому телефон/ПК будет находить этот роутер, и UDP-порт. Это НЕ внутренний VPN-IP 10.77.77.1. Формат: имя-домена-или-публичный-IP:порт.'
        say 'Если публичного адреса пока нет или ты на CGNAT, оставь поле пустым и настрой endpoint после получения публичного адреса.'
        _static_endpoint="$(ask 'Endpoint для новых клиентских профилей (host:port)' '')"
    elif ask_yes 'WireGuard-сервер ещё не создан. Пропустить endpoint и задать его позднее?' y; then
        _static_endpoint=''
        say 'Endpoint пока не задан. Его можно добавить через пункт 6 меню после настройки WireGuard.'
    else
        _static_endpoint="$(ask 'Введи endpoint в формате host:port' '')"
    fi
    if [ -n "$_static_endpoint" ]; then
        case "$_static_endpoint" in *:*) ;; *) say 'Endpoint должен иметь формат host:port.'; exit 1;; esac
        _static_host="${_static_endpoint%:*}"
        case "$_static_host" in ''|*[!A-Za-z0-9.-]*) say 'Некорректное имя endpoint.'; exit 1;; esac
        _static_port="${_static_endpoint##*:}"
        case "$_static_port" in ''|*[!0-9]*) say 'Порт endpoint должен быть числом.'; exit 1;; esac
        [ "$_static_port" -ge 1 ] && [ "$_static_port" -le 65535 ] || { say 'Порт вне диапазона.'; exit 1; }
        printf '%s\n' "$_static_endpoint" > "$BASE/endpoint"
    else
        : > "$BASE/endpoint"
    fi
    chmod 600 "$BASE/endpoint"
fi
[ -f "$BASE/endpoint" ] || : > "$BASE/endpoint"
chmod 600 "$BASE/endpoint"

# A stable human-readable label is included in every notification. Keep it shell-safe.
_old_device_name=''
if [ -r "$BASE/ip-watch.conf" ]; then
    _old_device_name="$(sed -n 's/^DEVICE_NAME=//p' "$BASE/ip-watch.conf" | head -n 1)"
fi
_device_default="${_old_device_name:-${DDNS_DOMAIN:-}}"
if [ -z "$_device_default" ]; then
    _device_default="$(hostname 2>/dev/null | tr -cd 'A-Za-z0-9_.-' | cut -c1-32)"
fi
[ -n "$_device_default" ] || _device_default='Keenetic-router'
say 'ИМЯ ЭТОГО УСТРОЙСТВА: оно будет добавляться в тему и текст каждого письма с IP.'
say 'Задай отдельное короткое имя для каждого роутера, например Home-Router, Router-2 или Home-Router.'
DEVICE_NAME="$(ask 'Название устройства (латиница, цифры, точка, дефис или подчёркивание)' "$_device_default")"
case "$DEVICE_NAME" in ''|*[!A-Za-z0-9_.-]*) say 'Недопустимое имя. Используй латиницу, цифры, точку, дефис или подчёркивание.'; exit 1;; esac
[ "${#DEVICE_NAME}" -le 32 ] || { say 'Имя устройства должно быть не длиннее 32 символов.'; exit 1; }

step_header 'ШАГ 5/7 — Почтовые уведомления'
sub_header 'Настройка SMTP'
say 'Почта нужна для уведомлений о смене публичного IP, проблемах с доступом и серии неудачных переподключений.'
say 'МОЖНО ПРОПУСТИТЬ: если сейчас не хочешь настраивать почту, ответь n. Остальные функции WG-MANAGER продолжат работать.'
say 'Если msmtprc уже существует, установщик сохранит его и не будет спрашивать SMTP-пароль повторно.'
say 'GMAIL — КАК ПОЛУЧИТЬ ПАРОЛЬ ДЛЯ СКРИПТА:'
say '  1) Не закрывая это окно SSH, открой браузер на компьютере и перейди: https://myaccount.google.com/security'
say '  2) В разделе «Как вы входите в Google» включи «Двухэтапную аутентификацию», если она ещё не включена.'
say '  3) Затем открой ПАРОЛИ ПРИЛОЖЕНИЙ по прямой ссылке: https://myaccount.google.com/apppasswords'
say '  4) Войди в тот же Google-аккаунт, если потребуется. Создай пароль приложения; Google покажет одноразово код из 16 символов.'
say '  5) Назови его, например, WG-MANAGER. Скопируй код сразу: повторно посмотреть этот пароль Google обычно не позволяет, можно создать новый.'
say '  6) Вернись в ожидающий установщик SSH. В поле SMTP-пароля вставь именно 16-символьный пароль приложения без пробелов. Ввод скрыт. Обычный пароль Google вводить нельзя.'
say 'Если страница паролей приложений недоступна, Google может не разрешать их для этого типа аккаунта или при включённой Advanced Protection. Не присылай сюда пароль.'
say 'НАСТРОЙКИ GMAIL ПО УМОЛЧАНИЮ: сервер smtp.gmail.com, порт 587, STARTTLS. Для Gmail адрес отправителя и имя пользователя обычно одинаковые — полный адрес @gmail.com; на вопрос об имени пользователя можно просто нажать Enter.'
say 'Адрес отправителя — почта, от имени которой будут уходить сообщения. Адрес получателя — куда WG-MANAGER присылать уведомления; можешь указать тот же адрес.'
say 'Если используешь Gmail, для сервера, порта, отправителя и имени пользователя можно просто оставить предложенные значения, изменив только свой адрес и вставив пароль приложения.'
say 'Для Яндекса, Mail.ru или другого провайдера нужны его SMTP-сервер, порт и пароль приложения. Не подставляй пароль от веб-почты наугад.'
EMAIL_ENABLED='no'
EMAIL_TO=''
EMAIL_FROM=''
SMTP_CONFIG="$BASE/secrets/msmtprc"
_LEGACY_SMTP_CONFIG='/opt/etc/msmtp/msmtprc'
if [ -s "$SMTP_CONFIG" ]; then
    say 'Найдена ранее созданная отдельная конфигурация SMTP WG-MANAGER. Она имеет приоритет над общей настройкой.'
elif [ -s "$_LEGACY_SMTP_CONFIG" ]; then
    say 'Найдена существующая общая конфигурация /opt/etc/msmtp/msmtprc.'
    if awk '$1=="account" && ($2=="default" || $2 ~ /^default:/) {found=1} END{exit !found}' "$_LEGACY_SMTP_CONFIG"; then
        if ask_yes 'В файле есть account default. Использовать эту конфигурацию без изменений?' y; then
            SMTP_CONFIG="$_LEGACY_SMTP_CONFIG"
        else
            say 'Создам отдельную конфигурацию только для WG-MANAGER.'
        fi
    else
        say 'В общем msmtprc не найден аккаунт default. msmtp не сможет надёжно выбрать учётную запись без явного --account.'
        say 'Чтобы не ломать чужую почтовую настройку, создам отдельную конфигурацию WG-MANAGER.'
    fi
fi
if [ -s "$SMTP_CONFIG" ] && command -v msmtp >/dev/null 2>&1; then
    _smtp_default='y'
else
    _smtp_default='n'
fi
if [ -r "$BASE/ip-watch.conf" ]; then
    _old_email_enabled="$(sed -n 's/^EMAIL_ENABLED=//p' "$BASE/ip-watch.conf" | head -n 1)"
    case "$_old_email_enabled" in yes) _smtp_default='y';; no) _smtp_default='n';; esac
fi
_old_email=''
_old_from=''
if [ -r "$BASE/ip-watch.conf" ]; then
    _v="$(sed -n 's/^EMAIL_TO=//p' "$BASE/ip-watch.conf" | head -n 1)"; [ -n "$_v" ] && _old_email="$_v"
    _v="$(sed -n 's/^EMAIL_FROM=//p' "$BASE/ip-watch.conf" | head -n 1)"; [ -n "$_v" ] && _old_from="$_v"
fi
if [ -z "$_old_from" ] && [ -r "$SMTP_CONFIG" ]; then
    _old_from="$(awk '$1=="from" {print $2; exit}' "$SMTP_CONFIG" 2>/dev/null)"
fi
if [ -z "$_old_email" ] && [ -r /opt/ip_check.sh ]; then
    _old_email="$(sed -n 's/^EMAIL_TO="\(.*\)"$/\1/p' /opt/ip_check.sh | head -n 1)"
fi
if ask_yes 'Включить почтовые уведомления?' "$_smtp_default"; then
    EMAIL_ENABLED='yes'
    if opkg list-installed 2>/dev/null | grep -q '^msmtp-nossl '; then
        say 'Обнаружен msmtp-nossl без TLS. Для SMTP через защищённое соединение нужен пакет msmtp.'
        if ask_yes 'Разрешить заменить msmtp-nossl на msmtp с TLS? Другие скрипты, использующие msmtp, тоже будут затронуты.' y; then
            opkg remove msmtp-nossl || { say 'Не удалось удалить msmtp-nossl.'; exit 1; }
        else
            say 'Замена отклонена. Почтовый модуль WG-MANAGER оставлен выключенным; остальные модули продолжат установку.'
            EMAIL_ENABLED='no'
        fi
    fi
    if [ "$EMAIL_ENABLED" = yes ]; then
    if ! command -v msmtp >/dev/null 2>&1 || ! opkg list-installed 2>/dev/null | grep -q '^msmtp '; then
        say 'Ставлю msmtp с поддержкой SSL из Entware...'
        ensure_opkg_index
        opkg install msmtp || { say 'Не удалось установить msmtp.'; exit 1; }
    fi
    if [ ! -s "$SMTP_CONFIG" ]; then
        say 'Файл msmtprc не найден. Сейчас настроим SMTP-подключение.'
        SMTP_HOST="$(ask 'SMTP-сервер (для Gmail нажми Enter: smtp.gmail.com)' 'smtp.gmail.com')"
        case "$SMTP_HOST" in ''|*[!A-Za-z0-9.-]*) say 'Некорректное имя SMTP-сервера.'; exit 1;; esac
        SMTP_PORT="$(ask 'SMTP-порт (Gmail: Enter = 587 / STARTTLS; 465 = TLS)' '587')"
        case "$SMTP_PORT" in ''|*[!0-9]*) say 'Порт SMTP должен быть числом.'; exit 1;; esac
        [ "$SMTP_PORT" -ge 1 ] && [ "$SMTP_PORT" -le 65535 ] || { say 'Порт SMTP вне диапазона.'; exit 1; }
        SMTP_FROM="$(ask 'Адрес отправителя (для Gmail введи полный адрес @gmail.com)' '')"
        valid_email "$SMTP_FROM" || { say 'Некорректный адрес отправителя.'; exit 1; }
        EMAIL_FROM="$SMTP_FROM"
        say 'Для Gmail имя пользователя — тот же полный адрес, что и адрес отправителя. Оставь значение по умолчанию клавишей Enter.'
        SMTP_USER="$(ask 'Имя пользователя SMTP' "$SMTP_FROM")"
        case "$SMTP_USER" in ''|*[!A-Za-z0-9._%+@-]*) say 'Имя пользователя SMTP содержит недопустимые символы.'; exit 1;; esac
        say 'СЕЙЧАС НУЖЕН ПАРОЛЬ ПРИЛОЖЕНИЯ, А НЕ ОБЫЧНЫЙ ПАРОЛЬ ОТ ПОЧТЫ.'
        say 'Gmail: открой в браузере прямую ссылку https://myaccount.google.com/apppasswords'
        say 'Если Google попросит, сначала включи двухэтапную аутентификацию: https://myaccount.google.com/security'
        say 'На странице паролей приложений создай пароль для WG-MANAGER, скопируй 16 символов БЕЗ пробелов и вставь их в следующее скрытое поле.'
        say 'Не закрывай SSH-окно установщика. Если используешь не Gmail, нужен пароль приложения и SMTP-данные твоего почтового провайдера.'
        SMTP_PASS="$(ask_secret 'Вставь пароль приложения (Gmail: 16 символов без пробелов)')"
        [ -n "$SMTP_HOST" ] && [ -n "$SMTP_FROM" ] && [ -n "$SMTP_USER" ] && [ -n "$SMTP_PASS" ] || { say 'Не заполнены обязательные SMTP-поля.'; exit 1; }
        case "$SMTP_PORT" in 465) SMTP_TLS_STARTTLS='off';; 587) SMTP_TLS_STARTTLS='on';; *) SMTP_TLS_STARTTLS="$(ask 'Использовать STARTTLS? (on/off)' 'on')";; esac
        case "$SMTP_TLS_STARTTLS" in on|off) ;; *) say 'Ответ STARTTLS должен быть on или off.'; exit 1;; esac
        case "$SMTP_CONFIG" in
            "$BASE"/secrets/*) mkdir -p "$BASE/secrets";;
            *) mkdir -p /opt/etc/msmtp;;
        esac
        umask 077
        printf '%s\n' "$SMTP_PASS" > "$BASE/secrets/smtp.pass"
        unset SMTP_PASS
        chmod 600 "$BASE/secrets/smtp.pass"
        cat > "$SMTP_CONFIG" <<EOF
# Created by WG-MANAGER v5.1.6. File permissions must remain 600.
defaults
tls on
auth on
tls_starttls $SMTP_TLS_STARTTLS
tls_trust_file $CA_FILE
account default
host $SMTP_HOST
port $SMTP_PORT
from $SMTP_FROM
user $SMTP_USER
passwordeval cat $BASE/secrets/smtp.pass < /dev/null
EOF
        chmod 600 "$SMTP_CONFIG"
    else
        say 'Найден существующий msmtprc. Он будет сохранён без изменений.'
        EMAIL_FROM="$(ask 'Email отправителя (для заголовка письма)' "${_old_from:-}")"
        if [ -n "$EMAIL_FROM" ]; then valid_email "$EMAIL_FROM" || { say 'Некорректный email отправителя.'; exit 1; }; fi
    fi
    EMAIL_TO="$(ask 'Email получателя уведомлений' "${_old_email:-}")"
    valid_email "$EMAIL_TO" || { say 'Некорректный email получателя.'; exit 1; }
    chmod 600 "$SMTP_CONFIG"
    EMAIL_ENABLED='yes'
    fi
else
    say 'Почтовые уведомления отключены. Их можно включить позднее повторной настройкой.'
fi

# Optional SMTP test, deliberately requires explicit confirmation.
if [ "$EMAIL_ENABLED" = yes ]; then say 'После сохранения SMTP можно сразу проверить отправку письма. По умолчанию тест не отправляется.'; fi
if [ "$EMAIL_ENABLED" = yes ] && ask_yes 'Отправить проверочное письмо сейчас?' n; then
    {
        [ -z "$EMAIL_FROM" ] || printf 'From: %s\n' "$EMAIL_FROM"
        printf 'To: %s\n' "$EMAIL_TO"
        printf 'Subject: [%s] WG-MANAGER SMTP test\n' "$DEVICE_NAME"
        printf 'Content-Type: text/plain; charset=UTF-8\n\n'
        printf 'Устройство: %s\nПроверка почтовых уведомлений WG-MANAGER v5.1.6 выполнена успешно.\n' "$DEVICE_NAME"
    } | msmtp --file="$SMTP_CONFIG" "$EMAIL_TO"
    _mail_rc=$?
    if [ "$_mail_rc" -eq 0 ]; then say 'Проверочное письмо принято SMTP-сервером.'; else say "ОШИБКА отправки тестового письма (код $_mail_rc). Проверь msmtprc."; fi
fi

cat > "$BASE/ip-watch.conf.tmp" <<EOF
DDNS_ENABLED=$DDNS_ENABLED
DDNS_PROVIDER=$DDNS_PROVIDER
DDNS_DOMAIN=$DDNS_DOMAIN
DDNS_TOKEN_FILE=$DDNS_TOKEN_FILE
DEVICE_NAME=$DEVICE_NAME
EMAIL_ENABLED=$EMAIL_ENABLED
EMAIL_TO=$EMAIL_TO
EMAIL_FROM=$EMAIL_FROM
SMTP_CONFIG=$SMTP_CONFIG
CA_FILE=$CA_FILE
WAN_IFACE=$WAN_IFACE
RECONNECT_METHOD=none
MAX_ATTEMPTS=15
GREY_COOLDOWN=600
EOF
mv "$BASE/ip-watch.conf.tmp" "$BASE/ip-watch.conf"
chmod 600 "$BASE/ip-watch.conf"

step_header 'ШАГ 6/7 — Автоматическое переподключение WAN'
sub_header 'Действие при сером IPv4 / CGNAT'
say 'Серым считается частный IPv4, CGNAT (100.64.0.0/10), link-local или отсутствие адреса.'
say 'Если выбран pppd, при обнаружении серого адреса watcher остановит только процесс pppd, подождёт переподключения и снова проверит IP. Интернет на этом роутере на время переподключения прервётся.'
say 'Включай это только для PPPoE. Не включай для DHCP, мобильного модема или другого типа WAN.'
_reconnect_default='n'
if [ "$WAN_IFACE" = ppp0 ] && pidof pppd >/dev/null 2>&1; then _reconnect_default='y'; fi
[ "$_old_reconnect_method" = pppd ] && _reconnect_default='y'
if ask_yes 'Разрешить watcher переподключать PPPoE через killall pppd при сером IP?' "$_reconnect_default"; then
    RECONNECT_METHOD='pppd'
    say 'Выбран killall pppd. Скрипт дополнительно проверит наличие процесса pppd перед остановкой.'
else
    RECONNECT_METHOD='none'
    say 'Автоматическое переподключение отключено. Скрипт будет только обнаруживать серый IP и вести лог.'
fi
# Rewrite only this validated setting; do not source user-provided text from files.
sed "s/^RECONNECT_METHOD=.*/RECONNECT_METHOD=$RECONNECT_METHOD/" "$BASE/ip-watch.conf" > "$BASE/ip-watch.conf.tmp"
mv "$BASE/ip-watch.conf.tmp" "$BASE/ip-watch.conf"
chmod 600 "$BASE/ip-watch.conf"

# Preserve previous watcher state if available; do not overwrite existing new state.
[ -s "$BASE/state/current_ip.txt" ] || { [ ! -s /opt/current_ip.txt ] || cp /opt/current_ip.txt "$BASE/state/current_ip.txt"; }
[ -s "$BASE/state/duckdns_last_ip" ] || { [ ! -s /opt/duckdns_last_ip ] || cp /opt/duckdns_last_ip "$BASE/state/duckdns_last_ip"; }
[ -s "$BASE/state/grey_attempts.txt" ] || { [ ! -s /opt/grey_attempts.txt ] || cp /opt/grey_attempts.txt "$BASE/state/grey_attempts.txt"; }
chmod 600 "$BASE/state"/* 2>/dev/null || true

step_header 'ШАГ 7/7 — Установка менеджера и миграция cron'
sub_header 'SSH / создание WireGuard на Keenetic'
say 'Если после SSH-подключения появится сообщение /bin/stty: not found, но затем откроется приглашение (config)> и команды выполняются, это известное предупреждение терминала Keenetic, а не ошибка авторизации.'

# Keep a tested v4 helper unless it is missing or is the earlier v5 Dropbear-incompatible template.
_REBUILD_EXPECT='no'
if [ ! -s "$BASE/keenetic-cli.exp" ]; then
    _REBUILD_EXPECT='yes'
elif ! grep -Fq "set sshport \"$SSH_PORT\"" "$BASE/keenetic-cli.exp"; then
    say 'SSH-порт изменён или старый helper его не хранит; пересоздаю Expect-helper.'
    _REBUILD_EXPECT='yes'
elif ! grep -Fq "set sshbin \"$SSH_BIN\"" "$BASE/keenetic-cli.exp"; then
    say 'Путь к SSH-клиенту изменился; пересоздаю Expect-helper.'
    _REBUILD_EXPECT='yes'
elif [ "$SSH_KIND" = dropbear ] && ! grep -q 'set sshkind "dropbear"' "$BASE/keenetic-cli.exp"; then
    say 'SSH-клиент Dropbear отличается от клиента старого helper; пересоздаю Expect-helper с корректными параметрами.'
    _REBUILD_EXPECT='yes'
elif [ "$SSH_KIND" = openssh ] && grep -q 'set sshkind "dropbear"' "$BASE/keenetic-cli.exp"; then
    say 'SSH-клиент OpenSSH отличается от клиента старого helper; пересоздаю Expect-helper.'
    _REBUILD_EXPECT='yes'
fi
if [ "$_REBUILD_EXPECT" = yes ]; then
cat > "$BASE/keenetic-cli.exp" <<EXPECT
#!/opt/bin/expect -f
set timeout 30
set passfile "/opt/etc/wg-manager/ssh.pass"
set f [open \$passfile r]
set password [string trim [read \$f]]
close \$f
if {\$password eq ""} { puts stderr "Empty Keenetic password file"; exit 2 }
set sshbin "$SSH_BIN"
set sshkind "$SSH_KIND"
set sshport "$SSH_PORT"
match_max 65536
log_user 1
if {\$sshkind eq "dropbear"} {
    # Dropbear -y accepts only an unknown host key; mismatched saved keys still fail.
    spawn \$sshbin -t -p \$sshport -y admin@127.0.0.1
} else {
    spawn \$sshbin -tt -p \$sshport -o StrictHostKeyChecking=accept-new admin@127.0.0.1
}
expect {
    -re "(?i)password:" { send -- "\$password\\r" }
    timeout { puts stderr "SSH password prompt timeout"; exit 3 }
    eof { puts stderr "SSH closed before authentication"; exit 4 }
}
expect {
    -re {\\(config[^)]*\\)>[[:space:]]*} {}
    -re {(?i)permission denied} { puts stderr "Keenetic SSH authentication failed"; exit 9 }
    timeout { puts stderr "Keenetic CLI prompt not received"; exit 5 }
    eof { puts stderr "SSH closed after authentication"; exit 6 }
}
while {[gets stdin line] >= 0} {
    if {\$line eq ""} { continue }
    send -- "\$line\\r"
    expect {
        -re {\\(config[^)]*\\)>[[:space:]]*} {}
        -re {--More--|Press any key} { send -- " "; exp_continue }
        timeout { puts stderr "Timeout waiting for Keenetic CLI after: \$line"; exit 7 }
        eof { puts stderr "SSH closed while running: \$line"; exit 8 }
    }
}
send -- "exit\\r"
expect { -re {Bye\\.} {} timeout {} eof {} }
EXPECT
fi
chmod 700 "$BASE/keenetic-cli.exp"

say 'Проверяю SSH-доступ к локальному Keenetic CLI (show version)...'
_SSH_TEST="$BASE/state/ssh-test.log"
WG_CLI_READY='no'
if printf '%s\n' 'show version' | "$BASE/keenetic-cli.exp" > "$_SSH_TEST" 2>&1; then
    chmod 600 "$_SSH_TEST"
    if grep -Eq 'release:|title:|model:|Keenetic' "$_SSH_TEST"; then
        WG_CLI_READY='yes'
        say 'SSH и Keenetic CLI отвечают. Результат проверки сохранён в state/ssh-test.log.'
        grep -E 'release:|title:|model:|arch:' "$_SSH_TEST" | head -n 8
        grep -E '^[[:space:]]*(release|title|model|arch):' "$_SSH_TEST" > "$BASE/state/keenetic-version.txt" || true
        chmod 600 "$BASE/state/keenetic-version.txt" 2>/dev/null || true
    else
        say 'ПРЕДУПРЕЖДЕНИЕ: SSH подключился, но ответ show version не похож на вывод Keenetic.'
        tail -n 12 "$_SSH_TEST"
        ask_yes 'Продолжить установку DDNS/IP-модуля без управления WireGuard через CLI?' y || exit 1
    fi
else
    _ssh_rc=$?
    say "ПРЕДУПРЕЖДЕНИЕ: локальная SSH-проверка Keenetic не прошла (код $_ssh_rc)."
    tail -n 20 "$_SSH_TEST" 2>/dev/null || true
    say 'DDNS/IP-модуль может работать отдельно. Функции управления peers будут недоступны до настройки SSH.'
    ask_yes 'Продолжить установку DDNS/IP-модуля без управления WireGuard через CLI?' y || exit 1
fi
printf 'WG_CLI_READY=%s\n' "$WG_CLI_READY" >> "$BASE/manager.conf"
chmod 600 "$BASE/manager.conf"

# Create a classic Keenetic WireGuard interface only when it is genuinely absent.
# Existing interface keys and peers are never recreated or overwritten.
WG_IFACE_READY='no'
write_manager_value() {
    _key="$1"; _value="$2"; _tmp="$BASE/manager.conf.tmp"
    awk -v k="$_key" -v v="$_value" 'BEGIN{done=0} index($0,k "=")==1 {print k "=" v; done=1; next} {print} END{if(!done) print k "=" v}' "$BASE/manager.conf" > "$_tmp" || return 1
    mv "$_tmp" "$BASE/manager.conf" && chmod 600 "$BASE/manager.conf"
}
# Keenetic show running-config may use CRLF. BusyBox awk treats the trailing CR
# as part of the last field (e.g. private\r), causing false validation failures.
# Normalize captured CLI text before any parser or grep examines it.
normalize_cli_file() {
    _cli_file="$1"
    _cli_tmp="${_cli_file}.normalized"
    tr -d '\015' < "$_cli_file" > "$_cli_tmp" || return 1
    mv "$_cli_tmp" "$_cli_file" || { rm -f "$_cli_tmp"; return 1; }
}
cli_log_has_error() {
    grep -Eiq 'Core::Configurator error|incorrect request|unknown command|invalid input|syntax error|command not found' "$1"
}

if [ "$WG_CLI_READY" = yes ]; then
    if ! grep -qi 'wireguard' "$_SSH_TEST"; then
        say 'ВНИМАНИЕ: в show version не найден компонент WireGuard. Интерфейс не создаю. Установи компонент «WireGuard VPN» в KeeneticOS и повтори мастер.'
    else
        _RUNCFG="$BASE/state/running-config-install.log"
        say 'Проверяю running-config Keenetic: существует ли выбранный интерфейс...'
        if printf '%s\n' 'show running-config' | "$BASE/keenetic-cli.exp" > "$_RUNCFG" 2>&1 && normalize_cli_file "$_RUNCFG" && ! cli_log_has_error "$_RUNCFG"; then
            chmod 600 "$_RUNCFG"
            if ! grep -Eq "^[[:space:]]*interface[[:space:]]+$WG_CLI_IFACE([[:space:]]|$)" "$_RUNCFG"; then
                _cli_wg_list="$(awk '$1=="interface" && $2 ~ /^Wireguard[0-9]+$/ {print $2}' "$_RUNCFG")"
                _cli_wg_count="$(printf '%s\n' "$_cli_wg_list" | awk 'NF{n++} END{print n+0}')"
                _linux_wg_list="$(wg show interfaces 2>/dev/null | tr ' ' '\n' | awk 'NF{print}')"
                _linux_wg_count="$(printf '%s\n' "$_linux_wg_list" | awk 'NF{n++} END{print n+0}')"
                if [ "$_cli_wg_count" -eq 1 ] && [ "$_linux_wg_count" -eq 1 ]; then
                    _detected_cli_iface="$(printf '%s\n' "$_cli_wg_list" | awk 'NF{print; exit}')"
                    say "В running-config найден единственный классический WireGuard-интерфейс $_detected_cli_iface. Выбираю его автоматически вместо отсутствующего $WG_CLI_IFACE."
                    WG_CLI_IFACE="$_detected_cli_iface"
                    write_manager_value WG_CLI_IFACE "$WG_CLI_IFACE" || exit 1
                fi
            fi
            if grep -Eq "^[[:space:]]*interface[[:space:]]+$WG_CLI_IFACE([[:space:]]|$)" "$_RUNCFG"; then
                say "Найден существующий Keenetic-интерфейс $WG_CLI_IFACE. Его серверный ключ и список peers сохраняю без изменений."
                if ! ip link show "$WG_LINUX_IFACE" >/dev/null 2>&1; then
                    say "Linux-интерфейс $WG_LINUX_IFACE пока не виден. Пробую включить уже существующее подключение командой up, без пересоздания."
                    { printf '%s\n' "interface $WG_CLI_IFACE"; printf '%s\n' 'up' 'exit' 'system configuration save'; } | "$BASE/keenetic-cli.exp" > "$BASE/state/wg-activate.log" 2>&1 || true
                    chmod 600 "$BASE/state/wg-activate.log" 2>/dev/null || true
                    _wait=0
                    while [ "$_wait" -lt 10 ] && ! ip link show "$WG_LINUX_IFACE" >/dev/null 2>&1; do sleep 1; _wait=$((_wait + 1)); done
                    if ! ip link show "$WG_LINUX_IFACE" >/dev/null 2>&1; then
                        _wg_live_list="$(wg show interfaces 2>/dev/null | tr ' ' '\n' | awk 'NF{print}')"
                        _wg_live_count="$(printf '%s\n' "$_wg_live_list" | awk 'NF{n++} END{print n+0}')"
                        if [ "$_wg_live_count" -eq 1 ]; then
                            WG_LINUX_IFACE="$(printf '%s\n' "$_wg_live_list" | awk 'NF{print; exit}')"
                            write_manager_value WG_LINUX_IFACE "$WG_LINUX_IFACE" || exit 1
                        fi
                    fi
                fi
                if ip link show "$WG_LINUX_IFACE" >/dev/null 2>&1; then
                    _live_addr="$(ip -4 -o addr show dev "$WG_LINUX_IFACE" 2>/dev/null | awk 'NR==1 {print $4}')"
                    _live_mtu="$(ip link show "$WG_LINUX_IFACE" 2>/dev/null | sed -n 's/.*mtu \([0-9][0-9]*\).*/\1/p' | head -n 1)"
                    _live_port="$(wg show "$WG_LINUX_IFACE" listen-port 2>/dev/null || true)"
                    _live_prefixlen=0
                    case "$_live_addr" in */*) _live_prefixlen="${_live_addr##*/}";; esac
                    if [ -n "$_live_addr" ] && [ "$_live_prefixlen" = 24 ] && [ -n "$_live_port" ] && [ "$_live_port" -gt 0 ] 2>/dev/null; then
                        WG_IFACE_READY='yes'
                    elif [ -n "$_live_addr" ] && [ "$_live_prefixlen" != 24 ]; then
                        say "ОШИБКА: найден адрес $_live_addr, а WG-MANAGER сейчас поддерживает пул клиентов /24. Адрес и маску существующего интерфейса автоматически не меняю."
                    else
                        say 'ОШИБКА: Linux WireGuard найден, но у него нет IPv4-адреса /24 или активного UDP listen-port. Управление клиентами пока не включаю.'
                    fi
                    if [ -n "$_live_addr" ]; then
                        _live_ip="${_live_addr%/*}"
                        _live_prefix="$(printf '%s\n' "$_live_ip" | awk -F. '{print $1 "." $2 "." $3}')"
                        if [ "$_live_ip" != "$WG_SERVER_IP" ]; then
                            say "ВНИМАНИЕ: адрес существующего сервера ($_live_addr) отличается от введённого $WG_SERVER_ADDR. Чтобы не ломать активные подключения, адрес сервера не меняю."
                            say "Пул новых клиентов будет автоматически приведён к существующей подсети $_live_prefix."
                            WG_SERVER_ADDR="$_live_addr"
                            WG_SERVER_IP="$_live_ip"
                            WG_SUBNET="$_live_prefix"
                            write_manager_value WG_SERVER_ADDR "$WG_SERVER_ADDR" || exit 1
                            write_manager_value WG_SUBNET "$WG_SUBNET" || exit 1
                        fi
                    fi
                    if [ -n "$_live_mtu" ]; then
                        if [ "$WG_MTU" != "$_live_mtu" ]; then say "MTU существующего интерфейса $_live_mtu отличается от введённого $WG_MTU; использую фактический MTU."; fi
                        WG_MTU="$_live_mtu"
                        write_manager_value WG_MTU "$WG_MTU" || exit 1
                    fi
                    case "$_live_port" in ''|*[!0-9]*) ;; *)
                        if [ "$WG_PORT" != "$_live_port" ]; then say "Порт существующего интерфейса $_live_port отличается от введённого $WG_PORT; использую фактический порт для новых профилей."; fi
                        WG_PORT="$_live_port"
                        write_manager_value WG_PORT "$WG_PORT" || exit 1
                        ;;
                    esac
                    say "Существующий WireGuard обнаружен: $WG_LINUX_IFACE, адрес ${_live_addr:-не определён}, MTU ${_live_mtu:-не определён}, порт ${_live_port:-не определён}."
                    _iface_block="$BASE/state/wg-interface-block.txt"
                    awk -v target="$WG_CLI_IFACE" '$1=="interface" && $2==target {inside=1; print; next} inside && /^[^[:space:]]/ {exit} inside {print}' "$_RUNCFG" > "$_iface_block"
                    _has_private='no'; _has_nat='no'
                    grep -Eq '^[[:space:]]*security-level[[:space:]]+private([[:space:]]|$)' "$_iface_block" && _has_private='yes'
                    grep -Eq "^[[:space:]]*ip[[:space:]]+nat[[:space:]]+$WG_CLI_IFACE([[:space:]]|$)" "$_RUNCFG" && _has_nat='yes'
                    if [ "$_has_private" != yes ] || [ "$_has_nat" != yes ]; then
                        say 'Для доступа клиентов к интернету через этот роутер обычно нужны security-level private и ip nat WireGuard-интерфейса.'
                        say 'Y включает эти параметры. Учти: security-level private меняет правила доступа между сетевыми сегментами. N сохраняет текущую конфигурацию без изменений.'
                        say 'На уже существующем интерфейсе по умолчанию ничего не меняю, чтобы не менять твою сетевую политику без согласия.'
                        if ask_yes 'Включить private + NAT на существующем WireGuard-интерфейсе?' n; then
                            { printf '%s\n' "interface $WG_CLI_IFACE" 'security-level private' 'up' 'exit' "ip nat $WG_CLI_IFACE" 'system configuration save'; } | "$BASE/keenetic-cli.exp" > "$BASE/state/wg-network-settings.log" 2>&1 || true
                            chmod 600 "$BASE/state/wg-network-settings.log" 2>/dev/null || true
                            if cli_log_has_error "$BASE/state/wg-network-settings.log"; then say 'ВНИМАНИЕ: Keenetic вернул ошибку при настройке private/NAT. Проверь state/wg-network-settings.log.'; else say 'Настройки private + NAT отправлены в Keenetic.'; fi
                        else
                            say 'Текущие параметры безопасности и NAT оставлены без изменений.'
                        fi
                    fi
                else
                    say "ОШИБКА: интерфейс $WG_CLI_IFACE найден в конфигурации Keenetic, но Linux-интерфейс $WG_LINUX_IFACE не появился. Существующий интерфейс не пересоздаю. Проверь его состояние в веб-интерфейсе Keenetic."
                fi
            else
                _any_linux_wg="$(wg show interfaces 2>/dev/null | tr ' ' '\n' | awk 'NF{print; exit}')"
                if [ -n "$_any_linux_wg" ]; then
                    say "ОШИБКА: в Keenetic нет $WG_CLI_IFACE, но Linux уже содержит WireGuard-интерфейс $_any_linux_wg. Не создаю второй интерфейс автоматически, чтобы не затронуть чужое подключение."
                elif [ "$WG_AUTO_CREATE" = yes ]; then
                    say "Интерфейс $WG_CLI_IFACE не найден. Создаю классический WireGuard-сервер через Keenetic CLI..."
                    say 'Keenetic сгенерирует серверный ключ на самом роутере. Приватный ключ не передаётся в Entware и не выводится в лог.'
                    _WG_CREATE_LOG="$BASE/state/wg-create.log"
                    {
                        printf '%s\n' "interface $WG_CLI_IFACE"
                        printf '%s\n' 'wireguard private-key'
                        printf '%s\n' "wireguard listen-port $WG_PORT"
                        printf '%s\n' "ip address $WG_SERVER_IP 255.255.255.0"
                        printf '%s\n' "ip mtu $WG_MTU"
                        printf '%s\n' 'security-level private'
                        printf '%s\n' 'up' 'exit'
                        printf '%s\n' "ip nat $WG_CLI_IFACE"
                        printf '%s\n' 'system configuration save'
                    } | "$BASE/keenetic-cli.exp" > "$_WG_CREATE_LOG" 2>&1
                    _create_rc=$?
                    chmod 600 "$_WG_CREATE_LOG" 2>/dev/null || true
                    if [ "$_create_rc" -eq 0 ] && ! cli_log_has_error "$_WG_CREATE_LOG"; then
                        _wait=0
                        while [ "$_wait" -lt 15 ] && ! ip link show "$WG_LINUX_IFACE" >/dev/null 2>&1; do
                            _wg_live_list="$(wg show interfaces 2>/dev/null | tr ' ' '\n' | awk 'NF{print}')"
                            _wg_live_count="$(printf '%s\n' "$_wg_live_list" | awk 'NF{n++} END{print n+0}')"
                            if [ "$_wg_live_count" -eq 1 ]; then
                                _detected_new="$(printf '%s\n' "$_wg_live_list" | awk 'NF{print; exit}')"
                                WG_LINUX_IFACE="$_detected_new"
                                write_manager_value WG_LINUX_IFACE "$WG_LINUX_IFACE" || exit 1
                                break
                            fi
                            sleep 1
                            _wait=$((_wait + 1))
                        done
                        if ip link show "$WG_LINUX_IFACE" >/dev/null 2>&1; then
                            _actual_port="$(wg show "$WG_LINUX_IFACE" listen-port 2>/dev/null || true)"
                            _actual_addr="$(ip -4 -o addr show dev "$WG_LINUX_IFACE" 2>/dev/null | awk 'NR==1 {print $4}')"
                            _actual_mtu="$(ip link show "$WG_LINUX_IFACE" 2>/dev/null | sed -n 's/.*mtu \([0-9][0-9]*\).*/\1/p' | head -n 1)"
                            _POST_CREATE_CONFIG="$BASE/state/wg-post-create-config.log"
                            printf '%s\n' 'show running-config' | "$BASE/keenetic-cli.exp" > "$_POST_CREATE_CONFIG" 2>&1 || true
                            normalize_cli_file "$_POST_CREATE_CONFIG" || true
                            chmod 600 "$_POST_CREATE_CONFIG" 2>/dev/null || true
                            _post_private='no'; _post_nat='no'
                            awk -v target="$WG_CLI_IFACE" '{sub(/\r$/, "")} $1=="interface" && $2==target {inside=1; next} inside && /^[^[:space:]]/ {exit} inside && $1=="security-level" && $2=="private" {found=1} END{exit !found}' "$_POST_CREATE_CONFIG" && _post_private='yes'
                            grep -Eq "^[[:space:]]*ip[[:space:]]+nat[[:space:]]+$WG_CLI_IFACE([[:space:]]|$)" "$_POST_CREATE_CONFIG" && _post_nat='yes'
                            if [ "$_actual_port" = "$WG_PORT" ] && [ "${_actual_addr%/*}" = "$WG_SERVER_IP" ] && [ "$_actual_mtu" = "$WG_MTU" ] && [ "$_post_private" = yes ] && [ "$_post_nat" = yes ]; then
                                WG_IFACE_READY='yes'
                                say "ГОТОВО: создан и проверен $WG_CLI_IFACE → $WG_LINUX_IFACE, адрес $WG_SERVER_ADDR, UDP $WG_PORT, MTU $WG_MTU, private + NAT."
                            else
                                say 'ОШИБКА: Keenetic ответил на команды, но фактические адрес/порт Linux-интерфейса не совпали с настройками мастера.'
                                say "Ожидалось: IP $WG_SERVER_IP, порт $WG_PORT, MTU $WG_MTU, private=yes, NAT=yes. Получено: ${_actual_addr:-адрес не найден}, порт ${_actual_port:-не найден}, MTU ${_actual_mtu:-не найден}, private=$_post_private, NAT=$_post_nat."
                                say "Лог команд: $_WG_CREATE_LOG. Интерфейс автоматически не удаляю, чтобы не потерять ключи."
                            fi
                        else
                            say "ОШИБКА: после создания не появился Linux-интерфейс $WG_LINUX_IFACE. Проверь компонент WireGuard VPN и лог $_WG_CREATE_LOG."
                        fi
                    else
                        say 'ОШИБКА: Keenetic не принял одну или несколько команд создания WireGuard. Автоматически повторять создание не буду.'
                        tail -n 18 "$_WG_CREATE_LOG"
                    fi
                else
                    say 'Автоматическое создание отключено. DDNS и уведомления будут установлены; WireGuard можно создать позднее и повторить мастер.'
                fi
            fi
            rm -f "$BASE/state/wg-interface-block.txt" 2>/dev/null || true
        else
            say 'ВНИМАНИЕ: не удалось прочитать running-config Keenetic. Не создаю интерфейс вслепую: сначала нужно подтвердить, что его действительно нет.'
            tail -n 12 "$_RUNCFG"
        fi
    fi
else
    say 'SSH/CLI Keenetic не подтверждён. Пропускаю автоматическое создание WireGuard; DDNS и watcher продолжат установку.'
fi
write_manager_value WG_IFACE_READY "$WG_IFACE_READY" || exit 1

# The endpoint port is the externally reachable UDP port; it can intentionally
# differ from listen-port when an upstream NAT forwards another public port.
# Never rewrite it silently. Offer an explicit correction after detecting the
# actual WireGuard listener on the router.
if [ "$WG_IFACE_READY" = yes ] && [ -s "$BASE/endpoint" ]; then
    _endpoint_before="$(cat "$BASE/endpoint" 2>/dev/null || true)"
    case "$_endpoint_before" in
        *:*)
            _endpoint_host="${_endpoint_before%:*}"
            _endpoint_port="${_endpoint_before##*:}"
            case "$_endpoint_port" in
                ''|*[!0-9]*) ;;
                *)
                    if [ -n "$_endpoint_host" ] && [ "$_endpoint_port" != "$WG_PORT" ]; then
                        say "ВНИМАНИЕ: endpoint использует UDP-порт $_endpoint_port, а WireGuard на роутере слушает порт $WG_PORT."
                        say 'Это нормально, если внешний роутер/NAT перенаправляет порт endpoint на локальный порт WireGuard.'
                        say 'Если такого перенаправления нет, порты должны совпадать; можно обновить endpoint для новых клиентских профилей.'
                        if ask_yes "Заменить порт endpoint на фактический порт WireGuard ($WG_PORT)?" n; then
                            printf '%s:%s\n' "$_endpoint_host" "$WG_PORT" > "$BASE/endpoint" || exit 1
                            chmod 600 "$BASE/endpoint"
                            say "Endpoint обновлён: $_endpoint_host:$WG_PORT"
                        else
                            say "Endpoint оставлен без изменений: $_endpoint_before"
                        fi
                    fi
                    ;;
            esac
            ;;
    esac
fi

cat > "$BIN/wg-ip-watch" <<'WATCHER' 
#!/opt/bin/sh
# WG-MANAGER v5.1.6 public IPv4 / DuckDNS watcher. BusyBox ash compatible.
PATH=/opt/bin:/opt/sbin:/bin:/sbin:/usr/bin:/usr/sbin
export PATH HOME=/opt/etc/wg-manager/home SHELL=/bin/sh
umask 077
unset LD_LIBRARY_PATH
BASE=/opt/etc/wg-manager
CONF="$BASE/ip-watch.conf"
STATE="$BASE/state"
LOG="$STATE/ip-watch.log"
LOCK="$STATE/ip-watch.lock"
[ -r "$CONF" ] || { echo "Missing $CONF" >&2; exit 1; }
# Config is generated by the installer after strict input validation.
. "$CONF"
CA_FILE="${CA_FILE:-/opt/etc/ssl/certs/ca-certificates.crt}"
[ -s "$CA_FILE" ] || CA_FILE=/opt/etc/ssl/cert.pem
mkdir -p "$STATE"
chmod 700 "$STATE" 2>/dev/null || true

log() {
    _msg="$1"
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -ge 1048576 ]; then
        mv -f "$LOG" "$LOG.1" 2>/dev/null || true
    fi
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$_msg" >> "$LOG"
}

send_mail() {
    _subject="$1"; _body="$2"
    _device="${DEVICE_NAME:-Keenetic-router}"
    _subject="[$_device] $_subject"
    _body="$(printf 'Устройство: %s\n%s' "$_device" "$_body")"
    [ "${EMAIL_ENABLED:-no}" = yes ] || return 0
    [ -n "${EMAIL_TO:-}" ] || { log 'Email: получатель не задан'; return 1; }
    [ -s "${SMTP_CONFIG:-}" ] || { log 'Email: msmtprc не найден'; return 1; }
    command -v msmtp >/dev/null 2>&1 || { log 'Email: команда msmtp отсутствует'; return 1; }
    {
        [ -z "${EMAIL_FROM:-}" ] || printf 'From: %s\n' "$EMAIL_FROM"
        printf 'To: %s\n' "$EMAIL_TO"
        printf 'Subject: %s\n' "$_subject"
        printf 'Content-Type: text/plain; charset=UTF-8\n\n'
        printf '%s\n' "$_body"
    } | msmtp --file="$SMTP_CONFIG" "$EMAIL_TO" >> "$LOG" 2>&1
    _rc=$?
    if [ "$_rc" -eq 0 ]; then log 'Email: сообщение принято SMTP-сервером'; else log "Email: ошибка отправки, код $_rc"; fi
    return "$_rc"
}

get_wan_iface() {
    if [ "${WAN_IFACE:-auto}" != auto ]; then
        printf '%s\n' "$WAN_IFACE"
        return 0
    fi
    _routes="$(ip -4 route show default 2>/dev/null || true)"
    [ -n "$_routes" ] || _routes="$(ip route show default 2>/dev/null || true)"
    printf '%s\n' "$_routes" | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}'
}
get_iface_ip() {
    _iface="$1"
    [ -n "$_iface" ] || { echo 0.0.0.0; return; }
    _ip="$(ip -4 -o addr show dev "$_iface" scope global 2>/dev/null | awk 'NR==1 {sub(/\/.*/, "", $4); print $4}')"
    if [ -z "$_ip" ] && command -v ifconfig >/dev/null 2>&1; then
        _ip="$(ifconfig "$_iface" 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p; s/.*inet \([0-9.]*\).*/\1/p' | head -n 1)"
    fi
    [ -n "$_ip" ] || _ip=0.0.0.0
    printf '%s\n' "$_ip"
}

# Return success for private, CGNAT, link-local, reserved or invalid IPv4.
is_non_public() {
    printf '%s\n' "$1" | awk -F. '
        NF != 4 { exit 0 }
        { for (i=1; i<=4; i++) if ($i !~ /^[0-9]+$/ || $i < 0 || $i > 255) exit 0 }
        {
            a=$1; b=$2; c=$3
            if (a==0 || a==10 || a==127 || a>=224 ||
                (a==169 && b==254) ||
                (a==172 && b>=16 && b<=31) ||
                (a==192 && b==168) ||
                (a==100 && b>=64 && b<=127) ||
                (a==192 && b==0 && c==0) ||
                (a==192 && b==0 && c==2) ||
                (a==198 && (b==18 || b==19)) ||
                (a==198 && b==51 && c==100) ||
                (a==203 && b==0 && c==113)) exit 0
            exit 1
        }'
}

update_duckdns() {
    _ip="$1"
    [ "${DDNS_ENABLED:-no}" = yes ] || return 0
    [ "${DDNS_PROVIDER:-none}" = duckdns ] || { log 'DDNS: выбран неизвестный провайдер'; return 1; }
    [ -s "${DDNS_TOKEN_FILE:-}" ] || { log 'DDNS: файл токена отсутствует'; return 1; }
    [ -s "$CA_FILE" ] || { log "DDNS: CA bundle не найден ($CA_FILE)"; return 1; }
    _last="$(cat "$STATE/duckdns_last_ip" 2>/dev/null || true)"
    _last_domain="$(cat "$STATE/duckdns_last_domain" 2>/dev/null || true)"
    # The old watcher stored only an IP. Force one safe update after migration,
    # then bind the cached IP to the exact DuckDNS subdomain.
    [ "$_last_domain" = "$DDNS_DOMAIN" ] && [ "$_last" = "$_ip" ] && return 0
    _token_tmp="$STATE/duckdns-token.$$"
    tr -d '\015\012\011\040' < "$DDNS_TOKEN_FILE" > "$_token_tmp" || { log 'DDNS: не удалось прочитать токен'; return 1; }
    chmod 600 "$_token_tmp"
    [ -s "$_token_tmp" ] || { rm -f "$_token_tmp"; log 'DDNS: токен пустой'; return 1; }
    _answer="$(curl --cacert "$CA_FILE" -fsS --max-time 20 --get 'https://www.duckdns.org/update' \
        --data-urlencode "domains=$DDNS_DOMAIN" \
        --data-urlencode "token@$_token_tmp" \
        --data-urlencode "ip=$_ip" \
        --data-urlencode 'verbose=true' 2>/dev/null || true)"
    rm -f "$_token_tmp"
    _first="$(printf '%s\n' "$_answer" | sed -n '1p' | tr -d '\r')"
    if [ "$_first" = OK ]; then
        printf '%s\n' "$_ip" > "$STATE/duckdns_last_ip"
        printf '%s\n' "$DDNS_DOMAIN" > "$STATE/duckdns_last_domain"
        chmod 600 "$STATE/duckdns_last_ip" "$STATE/duckdns_last_domain"
        _result="$(printf '%s\n' "$_answer" | sed -n '3p' | tr -d '\r')"
        log "DuckDNS: успешно обновлено $DDNS_DOMAIN.duckdns.org -> $_ip ${_result:-}"
        return 0
    fi
    log "DuckDNS: ошибка обновления для $DDNS_DOMAIN (ответ: ${_answer:-пусто}); повтор при следующем запуске"
    return 1
}

run_test_email() {
    if [ "${EMAIL_ENABLED:-no}" != yes ]; then
        echo 'Почтовые уведомления отключены. Повторно запусти мастер настройки v5 и включи email.'
        log 'Тест email пропущен: уведомления отключены.'
        return 1
    fi
    _ip="$(get_iface_ip "$(get_wan_iface)")"
    send_mail 'WG-MANAGER SMTP test' "Проверка почтовых уведомлений WG-MANAGER v5.1.6. Текущий IP WAN: $_ip"
}

if [ "${1:-}" = --test-email ]; then
    run_test_email
    exit $?
fi

# Atomic mkdir lock prevents overlap when a PPP reconnect takes longer than one cron interval.
if ! mkdir "$LOCK" 2>/dev/null; then
    # A previous process may have been interrupted between mkdir and writing pid.
    # Wait briefly for that tiny window to close before treating the lock as stale.
    _lock_wait=0
    while [ ! -s "$LOCK/pid" ] && [ "$_lock_wait" -lt 3 ]; do
        sleep 1
        _lock_wait=$((_lock_wait + 1))
    done
    _oldpid="$(cat "$LOCK/pid" 2>/dev/null || true)"
    case "$_oldpid" in
        ''|*[!0-9]*)
            # No valid owner appeared during the grace period; remove only the stale pid marker.
            rm -f "$LOCK/pid" 2>/dev/null || exit 0
            rmdir "$LOCK" 2>/dev/null || exit 0
            mkdir "$LOCK" 2>/dev/null || exit 0
            ;;
        *)
            if kill -0 "$_oldpid" 2>/dev/null; then
                _oldcmd="$(tr '\000' ' ' < "/proc/$_oldpid/cmdline" 2>/dev/null || true)"
                case "$_oldcmd" in
                    *wg-ip-watch*) exit 0 ;;
                    *) log "Lock занят живым PID $_oldpid с неизвестной командой; параллельный запуск запрещён."; exit 0 ;;
                esac
            fi
            rm -rf "$LOCK" 2>/dev/null || exit 0
            mkdir "$LOCK" 2>/dev/null || exit 0
            ;;
    esac
fi
printf '%s\n' "$$" > "$LOCK/pid"
cleanup_lock() {
    rm -f "$LOCK/pid" 2>/dev/null
    rmdir "$LOCK" 2>/dev/null || true
}
trap 'cleanup_lock' EXIT
trap 'cleanup_lock; exit 1' HUP INT TERM

# Do not overlap a legacy ip_check.sh process during the first transition run.
if ps 2>/dev/null | grep -q '[i]p_check.sh'; then
    log 'Обнаружен ещё работающий старый /opt/ip_check.sh; пропускаю этот запуск, чтобы не делать параллельный PPPoE reconnect.'
    exit 0
fi

IFACE="$(get_wan_iface)"
CURRENT_IP="$(get_iface_ip "$IFACE")"
log "Проверка запущена: интерфейс=${IFACE:-не определён}, IPv4=$CURRENT_IP"

if is_non_public "$CURRENT_IP"; then
    COOLDOWN_FILE="$STATE/grey_cooldown_until"
    if [ -s "$COOLDOWN_FILE" ]; then
        _cooldown_until="$(cat "$COOLDOWN_FILE" 2>/dev/null || echo 0)"
        _now="$(date +%s 2>/dev/null || echo 0)"
        case "$_cooldown_until:$_now" in *[!0-9:]*) _cooldown_until=0; _now=0;; esac
        if [ "$_cooldown_until" -gt "$_now" ] 2>/dev/null; then
            _remaining=$((_cooldown_until - _now))
            log "Достигнут лимит попыток. Переподключение на паузе ещё ${_remaining} сек.; WAN не трогаю."
            exit 0
        fi
        rm -f "$COOLDOWN_FILE" "$STATE/grey_attempts.txt"
        log 'Пауза после серии неудачных попыток завершилась; начинаю новую серию проверок.'
    fi
    ATTEMPTS_FILE="$STATE/grey_attempts.txt"
    ATTEMPTS="$(cat "$ATTEMPTS_FILE" 2>/dev/null || echo 0)"
    case "$ATTEMPTS" in ''|*[!0-9]*) ATTEMPTS=0;; esac
    ATTEMPTS=$((ATTEMPTS + 1))
    printf '%s\n' "$ATTEMPTS" > "$ATTEMPTS_FILE"
    chmod 600 "$ATTEMPTS_FILE"
    log "WAN получил непубличный IPv4 ($CURRENT_IP), попытка $ATTEMPTS из ${MAX_ATTEMPTS:-15}"

    if [ "$ATTEMPTS" -ge "${MAX_ATTEMPTS:-15}" ]; then
        if [ ! -f "$STATE/grey_alerted" ]; then
            send_mail 'WG-MANAGER: нет публичного IPv4' "После ${MAX_ATTEMPTS:-15} проверок не удалось получить публичный IPv4. Текущий WAN IPv4: $CURRENT_IP. Проверь подключение и тип адреса у провайдера."
            : > "$STATE/grey_alerted"
            chmod 600 "$STATE/grey_alerted"
        fi
        _now="$(date +%s 2>/dev/null || echo 0)"
        case "$_now" in ''|*[!0-9]*) _now=0;; esac
        if [ "$_now" -gt 0 ]; then
            _cooldown=$((_now + ${GREY_COOLDOWN:-600}))
            printf '%s\n' "$_cooldown" > "$COOLDOWN_FILE"
            chmod 600 "$COOLDOWN_FILE"
        fi
        log "Достигнут предел серии из ${MAX_ATTEMPTS:-15} попыток. Включена пауза ${GREY_COOLDOWN:-600} секунд; после неё watcher попробует снова."
        rm -f "$ATTEMPTS_FILE"
        exit 0
    fi

    if [ "${RECONNECT_METHOD:-none}" = pppd ]; then
        if pidof pppd >/dev/null 2>&1; then
            log 'Перезапускаю PPPoE: остановка pppd (метод выбран пользователем при установке)'
            killall pppd 2>/dev/null || true
            sleep 20
            IFACE="$(get_wan_iface)"
            NEW_IP="$(get_iface_ip "$IFACE")"
            log "WAN после переподключения: интерфейс=${IFACE:-не определён}, IPv4=$NEW_IP"
            if is_non_public "$NEW_IP"; then
                log 'После переподключения адрес всё ещё непубличный; следующая проверка по расписанию'
                exit 0
            fi
            CURRENT_IP="$NEW_IP"
        else
            log 'Метод pppd выбран, но процесс pppd не найден. Никакие другие WAN-процессы не трогаю.'
            exit 0
        fi
    else
        log 'Автоматическое переподключение WAN отключено; ожидаю следующей проверки'
        exit 0
    fi
fi

rm -f "$STATE/grey_attempts.txt" "$STATE/grey_alerted" "$STATE/grey_cooldown_until"
update_duckdns "$CURRENT_IP" || true
OLD_IP="$(cat "$STATE/current_ip.txt" 2>/dev/null || true)"
if [ "$CURRENT_IP" != "$OLD_IP" ]; then
    printf '%s\n' "$CURRENT_IP" > "$STATE/current_ip.txt"
    chmod 600 "$STATE/current_ip.txt"
    if [ -n "$OLD_IP" ]; then
        log "Публичный IP изменился: $OLD_IP -> $CURRENT_IP"
    else
        log "Зафиксирован первый публичный IP: $CURRENT_IP"
    fi
    send_mail 'WG-MANAGER: public IP updated' "Публичный IPv4 роутера: $CURRENT_IP. Endpoint WireGuard использует доменное имя; проверь DNS-запись при необходимости."
else
    log "Публичный IP не изменился: $CURRENT_IP"
fi
log 'Проверка завершена'
WATCHER
chmod 700 "$BIN/wg-ip-watch"

cat > "$BIN/wg-manager" <<'MANAGER'
#!/opt/bin/sh
set -u
PATH=/opt/bin:/opt/sbin:/bin:/sbin:/usr/bin:/usr/sbin
export PATH HOME=/opt/etc/wg-manager/home
unset LD_LIBRARY_PATH
BASE=/opt/etc/wg-manager
BIN=/opt/bin
CLI="$BASE/keenetic-cli.exp"
ENDPOINT_FILE="$BASE/endpoint"
[ -r "$BASE/manager.conf" ] || { echo "Нет $BASE/manager.conf. Запусти установщик v5."; exit 1; }
. "$BASE/manager.conf"
IFACE="$WG_LINUX_IFACE"
CLI_IFACE="$WG_CLI_IFACE"
WG_CLI_READY="${WG_CLI_READY:-yes}"
WG_IFACE_READY="${WG_IFACE_READY:-yes}"
[ -f "$ENDPOINT_FILE" ] || : > "$ENDPOINT_FILE"
[ -s "$ENDPOINT_FILE" ] || echo 'Endpoint пока не задан. Настрой его через пункт 6 после создания WireGuard-сервера.'

need() { command -v "$1" >/dev/null 2>&1 || { echo "Не найдена команда: $1"; return 1; }; }
for x in wg qrencode ip awk sed grep sort tr head; do need "$x" || exit 1; done
cli() {
    [ "$WG_CLI_READY" = yes ] || { echo 'SSH/CLI Keenetic не подтверждён установщиком. Повтори проверку после настройки SSH.'; return 1; }
    "$CLI"
}
iface_ok() {
    if [ "$WG_IFACE_READY" != yes ]; then
        echo 'WireGuard не прошёл проверку установщика. Создание/удаление peers заблокировано, чтобы не записать их в неверный или неготовый интерфейс.'
        echo 'Запусти wg-manager-install-v5 повторно после исправления интерфейса и проверь wg-manager-check.'
        return 1
    fi
    ip link show "$IFACE" >/dev/null 2>&1 || {
        echo "Linux-интерфейс $IFACE не найден. Проверь нативный WireGuard в Keenetic."
        return 1
    }
}
server_pub() { wg show "$IFACE" public-key; }
server_port() { wg show "$IFACE" listen-port; }
server_addr() { ip -4 -o addr show dev "$IFACE" | awk '{print $4}' | head -n 1; }
server_host_ip() { ip -4 -o addr show dev "$IFACE" 2>/dev/null | awk 'NR==1 {sub(/\/.*/, "", $4); print $4}'; }
used_ips() {
    wg show "$IFACE" allowed-ips 2>/dev/null | awk -v p="$WG_SUBNET." '{n=split($NF,a,","); for(j=1;j<=n;j++){if(index(a[j],p)==1){sub(/\/32$/, "", a[j]); print a[j]}}}'
}
next_ip() {
    used="$(used_ips)"
    server_ip="$(server_host_ip)"
    n=2
    while [ "$n" -le 254 ]; do
        candidate="$WG_SUBNET.$n"
        if [ "$candidate" != "$server_ip" ] && ! printf '%s\n' "$used" | grep -qx "$candidate"; then echo "$candidate"; return 0; fi
        n=$((n + 1))
    done
    echo "Нет свободных адресов в $WG_SUBNET.0/24" >&2
    return 1
}
safe_name() {
    case "$1" in ""|*[!A-Za-z0-9_.-]*) echo 'Имя: только латиница, цифры, _, точка и дефис.'; return 1;; esac
    [ "${#1}" -le 32 ] || { echo 'Имя слишком длинное (максимум 32 символа).'; return 1; }
}
peer_rows() { wg show "$IFACE" dump | awk 'NR > 1 { printf "%s|%s|%s|%s|%s|%s\n", $1, $3, $4, $5, $6, $7 }'; }
peer_name() {
    key="$1"
    awk -v k="$key" '{line=$0; sub(/^[[:space:]]*/, "", line); prefix="wireguard peer " k; if(index(line,prefix)==1){rest=substr(line,length(prefix)+1); if(rest ~ /^[[:space:]]+!/){sub(/^[[:space:]]+!/,"",rest); sub(/[[:space:]].*$/, "", rest); print rest} exit}}' "$BASE/running-config.cache" 2>/dev/null || true
}
refresh_config() {
    raw="$BASE/running-config.raw"
    tmp="$BASE/running-config.cache.tmp"
    umask 077
    cli <<EOF > "$raw"
show running-config
EOF
    rc=$?
    chmod 600 "$raw" 2>/dev/null || true
    [ "$rc" -eq 0 ] || { rm -f "$raw" "$tmp"; echo 'Не удалось получить running-config через Keenetic CLI.'; return 1; }
    tr -d '\r' < "$raw" > "$tmp" || { rm -f "$raw" "$tmp"; return 1; }
    chmod 600 "$tmp"
    mv "$tmp" "$BASE/running-config.cache"
    rm -f "$raw"
    chmod 600 "$BASE/running-config.cache"
}
list_clients() {
    iface_ok || return 1
    echo
    printf '%s\t%s\t%s\t%s\t%s\n' '#' 'Имя' 'IP' 'Handshake' 'Трафик'
    peer_rows > "$BASE/peers.list"
    chmod 600 "$BASE/peers.list"
    now="$(date +%s 2>/dev/null || echo 0)"
    i=0
    while IFS='|' read -r key endpoint allowed hs rx tx; do
        [ -n "$key" ] || continue
        i=$((i + 1))
        ipaddr="${allowed%%,*}"; ipaddr="${ipaddr%/32}"
        name="$(peer_name "$key")"; [ -n "$name" ] || name='(без имени)'
        case "$hs" in
            ''|*[!0-9]*) hs_text='неизвестно';;
            0) hs_text='никогда';;
            *) age=$((now - hs)); if [ "$age" -lt 0 ]; then hs_text='проверь время'; elif [ "$age" -lt 60 ]; then hs_text="${age} сек назад"; elif [ "$age" -lt 3600 ]; then hs_text="$((age / 60)) мин назад"; elif [ "$age" -lt 86400 ]; then hs_text="$((age / 3600)) ч $(((age % 3600) / 60)) мин назад"; else hs_text="$((age / 86400)) дн $(((age % 86400) / 3600)) ч назад"; fi;;
        esac
        traffic="$(awk -v r="$rx" -v t="$tx" 'BEGIN {b=r+t; if (b>=1073741824) printf "%.1f GB",b/1073741824; else if (b>=1048576) printf "%.1f MB",b/1048576; else if (b>=1024) printf "%.1f KB",b/1024; else printf "%.0f B",b}')"
        printf '%s\t%s\t%s\t%s\t%s\n' "$i" "$name" "$ipaddr" "$hs_text" "$traffic"
    done < "$BASE/peers.list"
    rm -f "$BASE/peers.list"
    [ "$i" -gt 0 ] || echo 'Пиров пока нет.'
}
add_client() {
    iface_ok || return 1
    printf 'Имя устройства: '; IFS= read -r name || return 0
    safe_name "$name" || return
    refresh_config || return 1
    if awk -v wanted="$name" '$1=="wireguard" && $2=="peer" {expected="!" wanted; if ($4==expected) found=1} END{exit !found}' "$BASE/running-config.cache"; then echo 'Такое имя уже используется.'; return; fi
    ipaddr="$(next_ip)" || return 1
    echo "Свободный адрес: $ipaddr"
    printf 'Режим [1] весь трафик через VPN, [2] только подсеть WireGuard (не домашняя LAN), по умолчанию 1: '
    IFS= read -r mode || mode=''
    case "$mode" in 2) allowed="$WG_SUBNET.0/24";; *) allowed='0.0.0.0/0, ::/0';; esac
    endpoint="$(cat "$ENDPOINT_FILE" 2>/dev/null)"
    [ -n "$endpoint" ] || { echo 'Endpoint не задан. Сначала настрой пункт 6.'; return 1; }
    endpoint_port="${endpoint##*:}"
    case "$endpoint_port" in *[!0-9]*|'') echo "Неверный endpoint: $endpoint"; return 1;; esac
    [ "$endpoint_port" -ge 1 ] && [ "$endpoint_port" -le 65535 ] || { echo 'Порт endpoint вне диапазона 1–65535.'; return 1; }
    actual_listen_port="$(server_port 2>/dev/null || true)"
    case "$actual_listen_port" in
        ''|*[!0-9]*) ;;
        *)
            if [ "$endpoint_port" != "$actual_listen_port" ]; then
                echo "ВНИМАНИЕ: endpoint использует порт $endpoint_port, а сервер слушает $actual_listen_port."
                echo 'Это допустимо при внешнем UDP port-forwarding. Без такого перенаправления проверь endpoint через пункт 6.'
            fi
            ;;
    esac
    priv="$(wg genkey)" || return 1
    pub="$(printf '%s' "$priv" | wg pubkey)" || return 1
    srvpub="$(server_pub)"
    {
        echo "interface $CLI_IFACE"
        echo "wireguard peer $pub !$name"
        echo "allow-ips $ipaddr/32"
        echo connect
        echo exit
        echo 'system configuration save'
    } | cli || { echo 'Keenetic CLI вернул ошибку. Проверь peer перед повторной попыткой.'; return 1; }
    mkdir -p "$BASE/clients"; chmod 700 "$BASE/clients"
    conf="$BASE/clients/$name.conf"
    umask 077
    cat > "$conf" <<EOF
[Interface]
PrivateKey = $priv
Address = $ipaddr/32
DNS = $WG_DNS
MTU = $WG_MTU

[Peer]
PublicKey = $srvpub
Endpoint = $endpoint
AllowedIPs = $allowed
PersistentKeepalive = 25
EOF
    chmod 600 "$conf"
    echo
    echo "Клиент $name добавлен: $ipaddr"
    echo "Конфиг: $conf"
    echo
    qrencode -t ANSIUTF8 < "$conf"
    echo
    echo 'Сохрани конфиг в безопасное место. Он содержит приватный ключ.'
}
remove_client() {
    iface_ok || return 1
    refresh_config || return 1
    echo 'Пиры:'
    awk '{line=$0; sub(/^[[:space:]]*/,"",line); prefix="wireguard peer "; if(index(line,prefix)==1){rest=substr(line,length(prefix)+1); n=split(rest,fields,/[[:space:]]+/); key=fields[1]; name=""; if(n>=2 && substr(fields[2],1,1)=="!") name=substr(fields[2],2); if(key!="") printf "%s|%s\n",key,name}}' "$BASE/running-config.cache" > "$BASE/peers.tmp"
    chmod 600 "$BASE/peers.tmp"
    [ -s "$BASE/peers.tmp" ] || { echo 'Нет пиров.'; return; }
    i=0
    while IFS='|' read -r key name; do i=$((i + 1)); [ -n "$name" ] || name='(без имени)'; printf '%s) %s\n' "$i" "$name"; done < "$BASE/peers.tmp"
    printf 'Номер для удаления (0 отмена): '; IFS= read -r n || return 0
    case "$n" in ''|*[!0-9]*) echo 'Неверный номер.'; return;; esac
    [ "$n" -gt 0 ] || return
    selected="$(awk -F'|' -v n="$n" 'NR==n {print $1}' "$BASE/peers.tmp")"
    name="$(awk -F'|' -v n="$n" 'NR==n {print $2}' "$BASE/peers.tmp")"
    [ -n "$selected" ] || { echo 'Нет такого номера.'; return; }
    shown_name="$name"; [ -n "$shown_name" ] || shown_name='(без имени)'
    printf 'Точно удалить %s? [y/N]: ' "$shown_name"; IFS= read -r confirm || confirm=''
    case "$confirm" in y|Y|yes|YES) ;; *) echo 'Отменено.'; return;; esac
    { echo "interface $CLI_IFACE"; echo "no wireguard peer $selected"; echo exit; echo 'system configuration save'; } | cli || { echo 'Ошибка удаления через Keenetic CLI.'; return 1; }
    [ -n "$name" ] && rm -f "$BASE/clients/$name.conf"
    echo "Пир $shown_name удалён."
}
show_status() {
    iface_ok || return 1
    echo "Keenetic CLI interface: $CLI_IFACE"
    echo "Linux interface: $IFACE"
    echo "Адрес сервера: $(server_addr)"
    echo "Порт: $(server_port)"
    echo "Endpoint клиентов: $(cat "$ENDPOINT_FILE")"
    echo
    wg show "$IFACE"
}
export_backup() {
    dest="$BASE/backup/manual-$(date +%Y%m%d-%H%M%S).tar.gz"
    mkdir -p "$BASE/backup"
    tar -czf "$dest" -C "$BASE" clients endpoint manager.conf ip-watch.conf state 2>/dev/null || { echo 'Не удалось создать архив.'; return 1; }
    chmod 600 "$dest"
    echo "Архив создан: $dest"
    echo 'ВНИМАНИЕ: клиентские конфиги содержат приватные ключи. Храни архив как пароль.'
}
set_endpoint() {
    printf 'Текущий endpoint: '; cat "$ENDPOINT_FILE"
    printf 'Новый endpoint (например my-router.duckdns.org:51820): '; IFS= read -r ep || return 0
    case "$ep" in *:*) ;; *) echo 'Нужен формат host:port'; return;; esac
    endpoint_host="${ep%:*}"
    case "$endpoint_host" in ''|*[!A-Za-z0-9.-]*) echo 'Имя хоста должно содержать только буквы, цифры, точку и дефис.'; return;; esac
    endpoint_port="${ep##*:}"
    case "$endpoint_port" in ''|*[!0-9]*) echo 'Порт должен быть числом.'; return;; esac
    [ "$endpoint_port" -ge 1 ] && [ "$endpoint_port" -le 65535 ] || { echo 'Порт вне диапазона.'; return; }
    printf '%s\n' "$ep" > "$ENDPOINT_FILE"
    chmod 600 "$ENDPOINT_FILE"
    echo 'Endpoint сохранён. Ранее созданные профили автоматически не изменяются.'
}
ip_diagnostics() {
    echo '========== DDNS / IP WATCH =========='
    echo "DDNS: $(sed -n 's/^DDNS_ENABLED=//p' "$BASE/ip-watch.conf")"
    echo "Провайдер: $(sed -n 's/^DDNS_PROVIDER=//p' "$BASE/ip-watch.conf")"
    echo "Домен: $(sed -n 's/^DDNS_DOMAIN=//p' "$BASE/ip-watch.conf")"
    _wan="$(sed -n 's/^WAN_IFACE=//p' "$BASE/ip-watch.conf" | head -n 1)"
    [ -n "$_wan" ] || _wan=auto
    if [ "$_wan" = auto ]; then
        _routes="$(ip -4 route show default 2>/dev/null || true)"
        [ -n "$_routes" ] || _routes="$(ip route show default 2>/dev/null || true)"
        _wan="$(printf '%s\n' "$_routes" | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}')"
    fi
    echo "WAN interface: ${_wan:-не определён}"
    _wan_ip="$(ip -4 -o addr show dev "$_wan" scope global 2>/dev/null | awk 'NR==1 {sub(/\/.*/, "", $4); print $4}')"
    if [ -z "$_wan_ip" ] && command -v ifconfig >/dev/null 2>&1; then
        _wan_ip="$(ifconfig "$_wan" 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p; s/.*inet \([0-9.]*\).*/\1/p' | head -n 1)"
    fi
    echo "WAN IPv4: ${_wan_ip:-не определён}"
    echo "Последний сохранённый IP: $(cat "$BASE/state/current_ip.txt" 2>/dev/null || echo 'нет данных')"
    echo "Последний IP для DuckDNS: $(cat "$BASE/state/duckdns_last_ip" 2>/dev/null || echo 'нет данных')"
    echo "Лог: $BASE/state/ip-watch.log"
    [ -f "$BASE/state/ip-watch.log" ] && tail -n 12 "$BASE/state/ip-watch.log"
}
main() {
    iface_ok || echo 'Внимание: интерфейс WireGuard сейчас не найден. Меню диагностики доступно, управление пирами потребует исправления интерфейса.'
    while :; do
        echo
        echo '========== WG-MANAGER v5.1.6 =========='
        echo '1. Добавить устройство'
        echo '2. Список клиентов'
        echo '3. Удалить устройство'
        echo '4. Статус WireGuard'
        echo '5. Создать резервную копию'
        echo '6. Изменить endpoint'
        echo '7. Диагностика DDNS / публичного IP'
        echo '8. Запустить проверку IP сейчас'
        echo '9. Отправить тестовое письмо'
        echo '10. Повторная настройка (мастер v5)'
        echo '0. Выход'
        printf '> '; IFS= read -r choice || exit 0
        case "$choice" in
            1) add_client;;
            2) refresh_config && list_clients;;
            3) remove_client;;
            4) show_status;;
            5) export_backup;;
            6) set_endpoint;;
            7) ip_diagnostics;;
            8) "$BIN/wg-ip-watch";;
            9) "$BIN/wg-ip-watch" --test-email;;
            10) if [ -x "$BIN/wg-manager-install-v5" ]; then "$BIN/wg-manager-install-v5"; else echo 'Установщик не найден. Запусти его с исходного файла.'; fi; exit 0;;
            0) exit 0;;
            *) echo 'Неизвестный пункт.';;
        esac
    done
}
main
MANAGER
chmod 700 "$BIN/wg-manager"

cat > "$BIN/wg-manager-check" <<'CHECK'
#!/opt/bin/sh
set -u
PATH=/opt/bin:/opt/sbin:/bin:/sbin:/usr/bin:/usr/sbin
export PATH HOME=/opt/etc/wg-manager/home
unset LD_LIBRARY_PATH LD_PRELOAD
BASE=/opt/etc/wg-manager
[ -r "$BASE/manager.conf" ] || { echo 'Нет manager.conf'; exit 1; }
. "$BASE/manager.conf"
echo '===== WireGuard ====='
echo "Keenetic CLI interface: ${WG_CLI_IFACE:-не задан}"
echo "Provisioning state: ${WG_IFACE_READY:-unknown}"
if ip link show "$WG_LINUX_IFACE" >/dev/null 2>&1; then
    echo "Linux interface $WG_LINUX_IFACE: OK"
    echo "IPv4 address: $(ip -4 -o addr show dev "$WG_LINUX_IFACE" 2>/dev/null | awk 'NR==1 {print $4}')"
    echo "MTU: $(ip link show "$WG_LINUX_IFACE" 2>/dev/null | sed -n 's/.*mtu \([0-9][0-9]*\).*/\1/p' | head -n 1)"
    wg show "$WG_LINUX_IFACE" 2>&1
else
    echo "Linux interface $WG_LINUX_IFACE: НЕ НАЙДЕН"
fi
echo
echo '===== Keenetic SSH / CLI ====='
if [ "${WG_CLI_READY:-yes}" = yes ]; then
    printf '%s\n' 'show version' | "$BASE/keenetic-cli.exp"
    ssh_rc=$?
else
    echo 'Управление Keenetic CLI пока не настроено; DDNS/IP-модуль может работать отдельно.'
    ssh_rc=0
fi
echo
echo '===== IP watcher ====='
[ -x /opt/bin/wg-ip-watch ] && echo 'wg-ip-watch: установлен' || echo 'wg-ip-watch: отсутствует'
[ -f "$BASE/ip-watch.conf" ] && echo 'ip-watch.conf: OK' || echo 'ip-watch.conf: отсутствует'
echo
echo "Проверка завершена (SSH/CLI code: $ssh_rc)."
exit "$ssh_rc"
CHECK
chmod 700 "$BIN/wg-manager-check"

# Migrate cron only when explicitly accepted. The standard Entware Vixie cron
# may also serve cron.d and periodic jobs, so preserve it if such jobs exist.
hr
say 'Миграция cron:'
say 'Здесь устанавливается расписание watcher: проверка WAN/IP каждую минуту. Скрипт заранее сохраняет старые root crontab и известные init-файлы, убирает только дубли старого ip_check.sh / wg-ip-watch и не трогает посторонние задания.'
say 'Enter / Y — выполнить миграцию и включить автоматическую проверку IP. N — оставить текущий cron без изменений; тогда watcher можно запускать вручную, но сам по расписанию он работать не будет.'
say 'Проверяю и настраиваю один BusyBox crond для /opt/etc/crontabs.'
say 'Перед миграцией проверю, нет ли отдельных заданий Entware cron.d / cron.hourly и т.п.'
KEEP_VIXIE='no'
CRON_MIGRATED='no'
VIXIE_EXTRA=''
for _f in /opt/etc/crontab /opt/etc/cron.d/* /opt/etc/cron.1min/* /opt/etc/cron.5mins/* /opt/etc/cron.hourly/* /opt/etc/cron.daily/* /opt/etc/cron.weekly/* /opt/etc/cron.monthly/*; do
    [ -f "$_f" ] && [ -s "$_f" ] || continue
    if grep -Eqv '^[[:space:]]*(#|$)' "$_f"; then
        KEEP_VIXIE='yes'
        VIXIE_EXTRA="${VIXIE_EXTRA}${_f}\n"
    fi
done
# Preserve root Vixie-spool jobs if they are not the old/new IP watcher.
if [ -s "$SPOOL_DIR/root" ]; then
    _root_vixie_extra="$(awk '!/^[[:space:]]*(#|$)/ && !/\/opt\/ip_check\.sh/ && !/\/opt\/bin\/wg-ip-watch/ {print; exit}' "$SPOOL_DIR/root")"
    if [ -n "$_root_vixie_extra" ]; then
        KEEP_VIXIE='yes'
        VIXIE_EXTRA="${VIXIE_EXTRA}${SPOOL_DIR}/root\n"
    fi
fi
# Preserve per-user Vixie cron spool entries (except root, which can be merged).
for _f in "$SPOOL_DIR"/*; do
    [ -f "$_f" ] && [ -s "$_f" ] || continue
    [ "$_f" = "$SPOOL_DIR/root" ] && continue
    if grep -Eqv '^[[:space:]]*(#|$)' "$_f"; then
        KEEP_VIXIE='yes'
        VIXIE_EXTRA="${VIXIE_EXTRA}${_f}\n"
    fi
done
if [ "$KEEP_VIXIE" = yes ] && ! command -v cron >/dev/null 2>&1; then
    say 'Обнаружены задания Vixie cron, но демон cron не найден. Устанавливаю пакет cron для их сохранения.'
    ensure_opkg_index
    opkg install cron || { say 'Не удалось установить cron для сохранения дополнительных заданий.'; exit 1; }
    command -v cron >/dev/null 2>&1 || { say 'Пакет cron установлен, но команда cron не появилась.'; exit 1; }
fi
if [ "$KEEP_VIXIE" = yes ] && [ ! -e "$INIT/S10cron" ]; then
    say 'Дополнительные задания требуют Vixie cron, но его init-скрипт отсутствует. Создаю штатный Entware wrapper.'
    cat > "$INIT/S10cron" <<'VIXIEINIT'
#!/bin/sh
ENABLED=yes
PROCS=cron
ARGS="-s"
DESC="Entware Vixie cron"
PATH=/opt/sbin:/opt/bin:/opt/usr/sbin:/opt/usr/bin:/usr/sbin:/usr/bin:/sbin:/bin
. /opt/etc/init.d/rc.func
VIXIEINIT
    chmod 700 "$INIT/S10cron" || exit 1
fi
if [ "$KEEP_VIXIE" = yes ]; then
    say 'Найдены дополнительные задания Entware cron:'
    printf '%b' "$VIXIE_EXTRA"
    say 'Сохраню штатный Vixie cron для этих заданий. Он останется отдельным сервисом.'
    say 'Старый /opt/ip_check.sh будет удалён из обоих root crontab, новый watcher останется только в BusyBox crond.'
else
    say 'Дополнительных заданий cron.d/cron.* не найдено.'
    say 'Задания из двух root-файлов можно объединить и оставить один BusyBox crond.'
fi
say 'Перед изменениями root crontab и init-скрипты уже скопированы в резервную папку.'
CRON_UNKNOWN='no'
# Do not disable or duplicate a third-party init service that may launch cron.
for _init_file in "$INIT"/S*; do
    [ -x "$_init_file" ] || continue
    _init_name="${_init_file##*/}"
    case "$_init_name" in
        S05crond|S10cron|S99crond|S99wg-manager-cron) continue ;;
    esac
    if grep -Eq 'crond|PROCS=cron|(^|[[:space:]])cron([[:space:]]|$)' "$_init_file" 2>/dev/null; then
        CRON_UNKNOWN='yes'
        say "Неизвестный cron-init скрипт $_init_file. Не буду автоматически менять его."
    fi
done
for _pid in $(pidof crond 2>/dev/null); do
    _cmdline="$(tr '\000' ' ' < "/proc/$_pid/cmdline" 2>/dev/null || true)"
    case " $_cmdline " in
        *' -c /opt/etc/crontabs '*)
            if [ ! -x "$INIT/S99crond" ] && [ ! -x "$INIT/S99wg-manager-cron" ]; then
                CRON_UNKNOWN='yes'; say "crond PID $_pid использует /opt/etc/crontabs, но известный init-скрипт не найден: $_cmdline"
            fi
            ;;
        *' -L /dev/null '*)
            case " $_cmdline " in
                *' -c '*) CRON_UNKNOWN='yes'; say "Неизвестный crond PID $_pid: $_cmdline";;
                *)
                    if [ ! -x "$INIT/S05crond" ]; then CRON_UNKNOWN='yes'; say "crond PID $_pid запущен без каталога, но S05crond отсутствует: $_cmdline"; fi
                    ;;
            esac
            ;;
        *) CRON_UNKNOWN='yes'; say "Неизвестный crond PID $_pid: $_cmdline";;
    esac
done
for _pid in $(pidof cron 2>/dev/null); do
    _cmdline="$(tr '\000' ' ' < "/proc/$_pid/cmdline" 2>/dev/null || true)"
    if [ ! -x "$INIT/S10cron" ]; then
        CRON_UNKNOWN='yes'
        say "Обнаружен Vixie cron PID $_pid без известного Entware init-скрипта: $_cmdline"
    fi
done
if [ "$CRON_UNKNOWN" = yes ]; then
    say 'Обнаружен cron-демон с неизвестными параметрами. Чтобы не остановить чужую службу, автоматическую миграцию пропускаю.'
    say 'WG-MANAGER и IP watcher будут установлены, но расписание нужно настроить отдельно после проверки этого демона.'
    CRON_MIGRATED='no'
elif ask_yes 'Выполнить миграцию cron сейчас?' y; then
    CRON_MIGRATED='yes'
    _merge="$CRON_DIR/root.v5.tmp"
    if [ "$KEEP_VIXIE" = yes ]; then
        # Keep Vixie cron jobs in their original spool. Do not copy them into
        # BusyBox crond, otherwise the same jobs could run twice.
        [ ! -f "$CRON_DIR/root" ] || cat "$CRON_DIR/root"
    else
        # With no extra Vixie jobs, merge both known root files into the single
        # BusyBox crond directory and deduplicate exact lines.
        {
            [ ! -f "$CRON_DIR/root" ] || cat "$CRON_DIR/root"
            [ ! -f "$SPOOL_DIR/root" ] || cat "$SPOOL_DIR/root"
        }
    fi | awk '
        /^[[:space:]]*#/ { if (!seen[$0]++) print; next }
        /^[[:space:]]*$/ { next }
        /\/opt\/ip_check\.sh/ { next }
        /\/opt\/bin\/wg-ip-watch/ { next }
        !seen[$0]++ { print }
    ' > "$_merge" || { say 'ОШИБКА объединения crontab. Старые файлы не изменены.'; exit 1; }
    printf '* * * * * /opt/bin/wg-ip-watch\n' >> "$_merge"
    chmod 600 "$_merge"
    chown root:root "$_merge" 2>/dev/null || true
    mv "$_merge" "$CRON_DIR/root" || { say 'Не удалось установить новый root crontab.'; exit 1; }

    # Remove only legacy/new IP watcher lines from the Vixie spool. Other jobs stay untouched.
    if [ -f "$SPOOL_DIR/root" ]; then
        awk '!/\/opt\/ip_check\.sh/ && !/\/opt\/bin\/wg-ip-watch/' "$SPOOL_DIR/root" > "$SPOOL_DIR/root.v5.tmp"
        chmod 600 "$SPOOL_DIR/root.v5.tmp"
        chown root:root "$SPOOL_DIR/root.v5.tmp" 2>/dev/null || true
        mv "$SPOOL_DIR/root.v5.tmp" "$SPOOL_DIR/root"
    fi

    # S05crond launches a second BusyBox daemon using the default spool. Disable it.
    if [ -f "$INIT/S05crond" ]; then
        mv "$INIT/S05crond" "$BACKUP/init/S05crond.disabled" || { say 'Не удалось отключить S05crond.'; exit 1; }
        say 'Отключён старый автозапуск S05crond (копия сохранена).'
    fi

    # Only disable Vixie cron if no cron.d / periodic jobs were found.
    if [ "$KEEP_VIXIE" = no ] && [ -f "$INIT/S10cron" ]; then
        mv "$INIT/S10cron" "$BACKUP/init/S10cron.disabled" || { say 'Не удалось отключить S10cron.'; exit 1; }
        say 'Отключён S10cron: дополнительных заданий для Vixie cron не обнаружено.'
    fi

    # Restart BusyBox crond. Keep Vixie cron alive only when it has other jobs.
    killall crond 2>/dev/null || true
    if [ "$KEEP_VIXIE" = no ]; then killall cron 2>/dev/null || true; fi
    sleep 1
    _wait=0
    while [ "$_wait" -lt 90 ]; do
        if ps 2>/dev/null | grep -q '[i]p_check.sh'; then
            sleep 1
            _wait=$((_wait + 1))
        else
            break
        fi
    done
    if [ "$_wait" -ge 90 ]; then say 'ВНИМАНИЕ: старая копия ip_check.sh всё ещё работает. Новый watcher пропустит запуск, пока старый процесс не завершится.'; fi

    # Disable the old experimental daemons. rc.unslung sources S* scripts,
    # therefore the replacement must use the official rc.func wrapper and must
    # never exec/exit from the sourced startup sequence.
    for _old_init in S05crond S99crond; do
        if [ -f "$INIT/$_old_init" ]; then
            mv "$INIT/$_old_init" "$BACKUP/init/${_old_init}.disabled" || { say "Не удалось отключить $_old_init."; exit 1; }
            say "Отключён старый $_old_init (резервная копия сохранена)."
        fi
    done

    cat > "$INIT/S99wg-manager-cron" <<'CRONINIT'
#!/bin/sh
ENABLED=yes
PROCS=crond
ARGS="-c /opt/etc/crontabs -L /dev/null"
DESC="WG-MANAGER BusyBox crond"
PATH=/opt/sbin:/opt/bin:/opt/usr/sbin:/opt/usr/bin:/usr/sbin:/usr/bin:/sbin:/bin
. /opt/etc/init.d/rc.func
CRONINIT
    chmod 700 "$INIT/S99wg-manager-cron"
    "$INIT/S99wg-manager-cron" start || { say 'Не удалось запустить BusyBox crond через Entware rc.func.'; exit 1; }

    if [ "$KEEP_VIXIE" = yes ]; then
        if [ -x "$INIT/S10cron" ]; then
            "$INIT/S10cron" start || say 'ВНИМАНИЕ: не удалось подтвердить запуск штатного Vixie cron.'
        else
            say 'ВНИМАНИЕ: задания Vixie cron сохранены, но S10cron не найден. Проверь пакет cron вручную.'
        fi
    fi

    sleep 1
    _count=0
    for _pid in $(pidof crond 2>/dev/null); do
        _cmd="$(tr '\000' ' ' < "/proc/$_pid/cmdline" 2>/dev/null || true)"
        case "$_cmd" in *'-c /opt/etc/crontabs'*) _count=$((_count + 1));; esac
    done
    _total="$(pidof crond 2>/dev/null | awk '{print NF}')"
    _vixie="$(pidof cron 2>/dev/null || true)"
    if [ "$_count" -eq 1 ] && [ "${_total:-0}" -eq 1 ]; then
        if [ "$KEEP_VIXIE" = yes ]; then
            if [ -n "$_vixie" ]; then
                say 'Cron: один BusyBox crond обслуживает wg-manager; штатный Vixie cron сохранён для дополнительных заданий.'
            else
                say 'ВНИМАНИЕ: BusyBox crond работает, но Vixie cron для дополнительных заданий не найден.'
            fi
        elif [ -z "$_vixie" ]; then
            say 'Cron: запущен один BusyBox crond с каталогом /opt/etc/crontabs; второй daemon не обнаружен.'
        else
            say "ВНИМАНИЕ: Vixie cron всё ещё работает (PID $_vixie). Проверь его отдельно."
        fi
    else
        say "ВНИМАНИЕ: crond с нужным каталогом: $_count, всего crond: ${_total:-0}, cron: ${_vixie:-нет}. Проверь процессы вручную."
    fi
else
    say 'Миграция cron пропущена. Старые cron-настройки не менялись.'
    say 'Автоматический запуск нового IP watcher не включён; ручной запуск: /opt/bin/wg-ip-watch'
fi

# Keep a local copy of this installer so the setup wizard can be re-opened from the manager menu.
if [ -f "$0" ]; then
    case "$0" in
        "$BIN/wg-manager-install-v5") ;;
        *) cp "$0" "$BIN/wg-manager-install-v5" 2>/dev/null || say 'ВНИМАНИЕ: не удалось сохранить копию установщика в /opt/bin.' ;;
    esac
    [ ! -f "$BIN/wg-manager-install-v5" ] || chmod 700 "$BIN/wg-manager-install-v5"
fi

# Keep the existing endpoint and client profiles; set restrictive permissions on manager-owned files.
chmod 700 "$BASE" "$BASE/secrets" "$BASE/state" "$BASE/clients" 2>/dev/null || true
chmod 600 "$BASE/manager.conf" "$BASE/ip-watch.conf" "$BASE/endpoint" "$BASE/ssh.pass" "$BASE/ssh-port" 2>/dev/null || true
[ ! -f "$BASE/running-config.cache" ] || chmod 600 "$BASE/running-config.cache"
[ -f "$ENDPOINT_FILE" ] || : > "$ENDPOINT_FILE"
chmod 600 "$ENDPOINT_FILE"
[ ! -f "$BASE/peers.tmp" ] || chmod 600 "$BASE/peers.tmp"
find "$BASE/clients" -type f -name '*.conf' -exec chmod 600 {} \; 2>/dev/null || true

say
hr
say 'УСТАНОВКА WG-MANAGER v5.1.6 ЗАВЕРШЕНА'
say "Резервная копия: $BACKUP"
say 'Команды: wg-manager | wg-manager-check | wg-ip-watch | wg-manager-install-v5'
say "Endpoint для новых клиентов: $(cat "$ENDPOINT_FILE" 2>/dev/null || echo 'не задан')"
if [ "$WG_IFACE_READY" = yes ]; then say "WireGuard: готов ($WG_CLI_IFACE → $WG_LINUX_IFACE)."; else say 'WireGuard: не подтверждён; операции с peers заблокированы до исправления интерфейса.'; fi
say 'Существующие профили клиентов автоматически не переписывались.'
say 'Проверь работу: wg-manager-check, затем wg-manager → пункт 7 (DDNS/IP) и пункт 4 (статус WireGuard). После этого создай тестового клиента.'
if [ "$CRON_MIGRATED" = yes ]; then
    say 'Основная задача wg-ip-watch установлена в /opt/etc/crontabs/root.'
    say 'Команда crontab -l может показывать отдельный spool-файл, он не всегда отражает каталог BusyBox crond.'
    if [ "$KEEP_VIXIE" = yes ]; then
        say 'S05crond и старый S99crond отключены; S10cron оставлен только при наличии дополнительных Vixie cron jobs.'
    else
        say 'Старые дублирующие init-скрипты отключены; S99wg-manager-cron запускает BusyBox crond через штатный rc.func.'
    fi
else
    say 'Миграция cron пропущена: старые задания и init-скрипты оставлены без изменений.'
fi
say 'Важно: установщик проверяет конфигурацию и наличие Linux-интерфейса, но не может проверить подключение внешнего клиента из Интернета.'
say 'Если созданный автоматически интерфейс не прошёл проверку, его не удаляй: ключи уже могли быть созданы. Смотри state/wg-create.log и state/wg-post-create-config.log.'
say 'При миграции cron старые файлы сохранены в резервной папке; восстановление возможно вручную.'
exit 0
