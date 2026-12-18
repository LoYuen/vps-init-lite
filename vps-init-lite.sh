#!/usr/bin/env bash
# vps-init-lite: 新开 Debian/Ubuntu VPS 时跑一遍
#   时区 Asia/Shanghai + NTP / Swap / journal 上限 / SSH 端口 51222
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/LoYuen/vps-init-lite/main/vps-init-lite.sh)
#
# 选项: --skip-ssh --keep-old-port --ssh-port N --no-swap
#       --journal-max 200M --clean-backups
#
# 改 SSH 端口前先在商家安全组/ACL 放行新端口;
# 新端口没测通之前不要关当前窗口。

set -u
set -o pipefail

TZ_NAME="Asia/Shanghai"
SSH_PORT=51222
JOURNAL_MAX="200M"
SKIP_SSH=0
KEEP_OLD_PORT=0
NO_SWAP=0
CLOUD_PORT_OPEN=0
CLEAN_BACKUPS=0

while [ $# -gt 0 ]; do
  case "$1" in
    --skip-ssh) SKIP_SSH=1 ;;
    --keep-old-port) KEEP_OLD_PORT=1 ;;
    --no-swap) NO_SWAP=1 ;;
    --cloud-port-open) CLOUD_PORT_OPEN=1 ;;
    --clean-backups) CLEAN_BACKUPS=1 ;;
    --ssh-port) SSH_PORT="${2:-}"; shift ;;
    --journal-max) JOURNAL_MAX="${2:-}"; shift ;;
    -h|--help)
      awk 'NR==1{next} /^set -u/{exit} {sub(/^# ?/,""); print}' "$0"
      exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
  shift
done

case "$SSH_PORT" in
  ''|*[!0-9]*) echo "SSH 端口必须是数字: $SSH_PORT" >&2; exit 2 ;;
esac
if [ "$SSH_PORT" -lt 1024 ] || [ "$SSH_PORT" -gt 65535 ]; then
  echo "SSH 端口请用 1024-65535: $SSH_PORT" >&2
  exit 2
fi
if ! printf '%s' "$JOURNAL_MAX" | grep -qE '^[0-9]+[KMG]?$'; then
  echo "journal 上限格式不对: $JOURNAL_MAX (例: 200M)" >&2
  exit 2
fi

log()  { printf '\n[%s]\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; }
# 读 /dev/tty, 这样 curl | bash 时提问也不会吃掉脚本本身
is_tty() { { true </dev/tty; } 2>/dev/null; }

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 root 运行 (sudo -i)" >&2
  exit 1
fi

# 只删本脚本的备份目录, 保留最新一份
clean_backups() {
  log "清理备份"
  local dirs=() d base sorted newest confirm
  shopt -s nullglob
  for d in /root/vps-init-lite-backup-*; do
    base=$(basename "$d")
    if [ -d "$d" ] && [ ! -L "$d" ] \
       && printf '%s' "$base" | grep -qE '^vps-init-lite-backup-[0-9]{8}-[0-9]{6}$'; then
      dirs+=("$d")
    fi
  done
  shopt -u nullglob

  if [ "${#dirs[@]}" -eq 0 ]; then
    info "没有备份目录"
    return 0
  fi
  sorted=$(printf '%s\n' "${dirs[@]}" | sort)
  newest=$(printf '%s\n' "$sorted" | tail -n1)
  while IFS= read -r d; do
    if [ "$d" = "$newest" ]; then
      info "保留  $d"
    else
      info "待删  $d"
    fi
  done <<< "$sorted"

  if [ "${#dirs[@]}" -eq 1 ]; then
    return 0
  fi
  if ! is_tty; then
    warn "非交互运行, 不删除"
    return 0
  fi
  printf '  输入 DELETE 删除待删目录: '
  read -r confirm </dev/tty || confirm=""
  [ "$confirm" = "DELETE" ] || { info "已取消"; return 0; }
  while IFS= read -r d; do
    [ "$d" = "$newest" ] && continue
    if [ -d "$d" ] && [ ! -L "$d" ] \
       && printf '%s' "$(basename "$d")" | grep -qE '^vps-init-lite-backup-[0-9]{8}-[0-9]{6}$'; then
      rm -rf "$d" && info "已删  $d"
    fi
  done <<< "$sorted"
}

if [ "$CLEAN_BACKUPS" -eq 1 ]; then
  clean_backups
  exit 0
fi

if [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-}" in
    debian|ubuntu) ;;
    *) warn "当前系统 ${PRETTY_NAME:-未知}, 本脚本按 Debian/Ubuntu 写" ;;
  esac
fi

BACKUP_DIR="/root/vps-init-lite-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

backup_file() {
  [ -e "$1" ] || return 0
  mkdir -p "$BACKUP_DIR$(dirname "$1")"
  cp -a "$1" "$BACKUP_DIR$1" 2>/dev/null || warn "备份失败: $1"
}

setup_timezone() {
  log "1/4 时区与 NTP"
  backup_file /etc/timezone
  if command -v timedatectl >/dev/null 2>&1 \
     && timedatectl set-timezone "$TZ_NAME" 2>/dev/null; then
    :
  elif [ -e "/usr/share/zoneinfo/$TZ_NAME" ]; then
    ln -sf "/usr/share/zoneinfo/$TZ_NAME" /etc/localtime
    printf '%s\n' "$TZ_NAME" > /etc/timezone
  else
    warn "找不到 $TZ_NAME 时区文件, 时区未改"
  fi

  if systemctl is-active --quiet chrony 2>/dev/null \
     || systemctl is-active --quiet chronyd 2>/dev/null; then
    info "$TZ_NAME, 时间同步由 chrony 负责"
  elif command -v timedatectl >/dev/null 2>&1 \
       && timedatectl set-ntp true 2>/dev/null; then
    systemctl enable --now systemd-timesyncd >/dev/null 2>&1 || true
    if [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = "yes" ]; then
      info "$TZ_NAME, NTP 已同步  $(date '+%Y-%m-%d %H:%M:%S %Z')"
    else
      info "$TZ_NAME, NTP 已开启, 等待同步"
    fi
  else
    warn "$TZ_NAME, NTP 开启失败 (容器里常见)"
  fi
}

setup_swap() {
  log "2/4 Swap"
  [ "$NO_SWAP" -eq 1 ] && { info "跳过"; return 0; }

  local mem_mb swap_mb target_mb free_mb fs_type
  mem_mb=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo)
  swap_mb=$(awk '/^SwapTotal:/ {printf "%d", $2/1024}' /proc/meminfo)

  if [ "$swap_mb" -ge 512 ]; then
    info "已有 Swap ${swap_mb}MB, 不重复建"
  else
    if [ "$mem_mb" -le 1024 ]; then target_mb=1024; else target_mb=2048; fi
    free_mb=$(df -Pm / | awk 'NR==2 {print $4}')
    if [ "$free_mb" -lt $((target_mb + 1024)) ]; then
      warn "磁盘只剩 ${free_mb}MB, 不建 Swap"
      return 0
    fi
    if [ -e /swapfile ]; then
      warn "/swapfile 已存在但未启用, 不覆盖, 请手动确认"
      return 0
    fi

    fs_type=$(df -T / | awk 'NR==2 {print $2}')
    if [ "$fs_type" = "btrfs" ]; then
      truncate -s 0 /swapfile && chattr +C /swapfile 2>/dev/null || true
    fi
    if ! fallocate -l "${target_mb}M" /swapfile 2>/dev/null; then
      dd if=/dev/zero of=/swapfile bs=1M count="$target_mb" status=none \
        || { warn "Swap 文件创建失败"; rm -f /swapfile; return 0; }
    fi
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null 2>&1 \
      || { warn "mkswap 失败"; rm -f /swapfile; return 0; }
    if ! swapon /swapfile 2>/dev/null; then
      warn "swapon 失败 (容器通常不允许), 跳过"
      rm -f /swapfile
      return 0
    fi
    backup_file /etc/fstab
    grep -qE '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab 2>/dev/null \
      || printf '/swapfile none swap sw 0 0\n' >> /etc/fstab
    info "已建 ${target_mb}MB Swap 并写入 fstab"
  fi

  # 已有 swappiness 配置就不动, 免得盖掉别的调优
  if grep -RqsE '^[[:space:]]*vm\.swappiness' /etc/sysctl.d/ /etc/sysctl.conf 2>/dev/null; then
    info "vm.swappiness 已有配置, 保持不变"
  else
    mkdir -p /etc/sysctl.d
    printf 'vm.swappiness=10\n' > /etc/sysctl.d/98-vps-init-lite-memory.conf
    sysctl -w vm.swappiness=10 >/dev/null 2>&1 || true
    info "vm.swappiness=10"
  fi
}

setup_journal() {
  log "3/4 日志上限"
  local dropin=/etc/systemd/journald.conf.d/99-vps-init-lite.conf others
  mkdir -p /etc/systemd/journald.conf.d
  backup_file "$dropin"
  cat > "$dropin" <<EOF
[Journal]
Compress=yes
SystemMaxUse=$JOURNAL_MAX
SystemKeepFree=500M
RuntimeMaxUse=50M
MaxRetentionSec=7day
MaxFileSec=1day
EOF
  others=$(grep -RlE '^[[:space:]]*SystemMaxUse' \
    /etc/systemd/journald.conf.d/ /etc/systemd/journald.conf 2>/dev/null \
    | grep -v "$dropin" || true)
  [ -n "$others" ] && warn "这些文件也设了 SystemMaxUse, 可能冲突: $others"

  systemctl restart systemd-journald 2>/dev/null \
    || warn "journald 重启失败, 上限下次启动生效"
  journalctl --vacuum-size="$JOURNAL_MAX" --vacuum-time=7d >/dev/null 2>&1 || true
  local usage
  usage=$(journalctl --disk-usage 2>/dev/null | grep -oE '[0-9.]+[KMG]' | head -n1)
  info "journal 上限 $JOURNAL_MAX / 7 天${usage:+, 当前 $usage}"
}

SSHD_BIN="/usr/sbin/sshd"
SSH_DROPIN=/etc/ssh/sshd_config.d/00-vps-init-lite-port.conf
SOCKET_OVERRIDE=/etc/systemd/system/ssh.socket.d/override.conf
SSH_SOCKET_ACTIVE=0

ssh_current_ports() {
  "$SSHD_BIN" -T -C user=root,host=localhost,addr=127.0.0.1 2>/dev/null \
    | awk '$1=="port" {print $2}' | sort -un
}

port_listening() {
  if command -v ss >/dev/null 2>&1; then
    ss -tlnH "sport = :$1" 2>/dev/null | grep -q .
  else
    ssh_current_ports | grep -qx "$1"
  fi
}

restart_ssh() {
  if [ "$SSH_SOCKET_ACTIVE" -eq 1 ]; then
    systemctl daemon-reload
    systemctl restart ssh.socket 2>/dev/null || return 1
    systemctl restart ssh.service 2>/dev/null || true
  else
    systemctl restart ssh 2>/dev/null \
      || systemctl restart sshd 2>/dev/null || return 1
  fi
}

write_ssh_ports() {
  local p
  mkdir -p /etc/ssh/sshd_config.d
  {
    echo "# vps-init-lite"
    for p in "$@"; do echo "Port $p"; done
  } > "$SSH_DROPIN"
  chmod 644 "$SSH_DROPIN"
  if [ "$SSH_SOCKET_ACTIVE" -eq 1 ]; then
    mkdir -p "$(dirname "$SOCKET_OVERRIDE")"
    {
      echo "[Socket]"
      echo "ListenStream="
      for p in "$@"; do echo "ListenStream=$p"; done
    } > "$SOCKET_OVERRIDE"
  fi
}

rollback_ssh() {
  warn "回滚 SSH 配置"
  rm -f "$SSH_DROPIN" "$SOCKET_OVERRIDE"
  if [ -e "$BACKUP_DIR$SOCKET_OVERRIDE" ]; then
    mkdir -p "$(dirname "$SOCKET_OVERRIDE")"
    cp -a "$BACKUP_DIR$SOCKET_OVERRIDE" "$SOCKET_OVERRIDE"
  fi
  [ -e "$BACKUP_DIR/etc/ssh/sshd_config" ] \
    && cp -a "$BACKUP_DIR/etc/ssh/sshd_config" /etc/ssh/sshd_config
  if [ -d "$BACKUP_DIR/etc/ssh/sshd_config.d" ]; then
    cp -a "$BACKUP_DIR/etc/ssh/sshd_config.d/." /etc/ssh/sshd_config.d/ 2>/dev/null || true
  fi
  "$SSHD_BIN" -t 2>/dev/null && restart_ssh \
    || warn "回滚后 sshd 仍异常, 用商家 Console 检查"
}

# 只放行本机防火墙; 商家安全组在机器外面, 脚本管不了。
# 防火墙没启用就不启用, 免得默认拒绝把其他端口全断了。
allow_local_firewall_port() {
  local handled=0
  if command -v ufw >/dev/null 2>&1 \
     && ufw status 2>/dev/null | grep -q "Status: active"; then
    handled=1
    ufw allow "$SSH_PORT/tcp" comment "vps-init-lite SSH" >/dev/null 2>&1 \
      && info "UFW 已放行 $SSH_PORT/tcp" \
      || warn "UFW 放行 $SSH_PORT 失败"
  fi
  if systemctl is-active --quiet firewalld 2>/dev/null; then
    handled=1
    firewall-cmd --permanent --add-port="$SSH_PORT/tcp" >/dev/null 2>&1 \
      && firewall-cmd --reload >/dev/null 2>&1 \
      && info "firewalld 已放行 $SSH_PORT/tcp" \
      || warn "firewalld 放行 $SSH_PORT 失败"
  fi
  if [ "$handled" -eq 0 ] && command -v iptables >/dev/null 2>&1 \
     && iptables -S INPUT 2>/dev/null | head -n1 \
        | grep -qE '^-P INPUT (DROP|REJECT)'; then
    handled=1
    if iptables -C INPUT -p tcp --dport "$SSH_PORT" -j ACCEPT 2>/dev/null; then
      info "iptables 已放行 $SSH_PORT/tcp"
    elif iptables -I INPUT 1 -p tcp --dport "$SSH_PORT" -j ACCEPT 2>/dev/null; then
      info "iptables 已放行 $SSH_PORT/tcp"
      if [ -d /etc/iptables ] && command -v iptables-save >/dev/null 2>&1; then
        iptables-save > /etc/iptables/rules.v4 2>/dev/null \
          || warn "iptables 规则保存失败, 重启后可能丢失"
      else
        warn "iptables 规则未持久化, 重启后可能丢失"
      fi
    else
      warn "iptables 放行 $SSH_PORT 失败"
    fi
  fi
  if [ "$handled" -eq 0 ] && command -v nft >/dev/null 2>&1 \
     && nft list ruleset 2>/dev/null | grep -qE 'policy drop'; then
    handled=1
    warn "nftables 有 drop 策略, 请手动放行 $SSH_PORT/tcp"
  fi
  [ "$handled" -eq 0 ] && info "本机防火墙未拦截 $SSH_PORT"
  return 0
}

setup_ssh_port() {
  log "4/4 SSH 端口 $SSH_PORT"
  [ "$SKIP_SSH" -eq 1 ] && { info "跳过"; return 0; }

  SSHD_BIN=$(command -v sshd || echo /usr/sbin/sshd)
  if [ ! -x "$SSHD_BIN" ]; then
    warn "找不到 sshd, 跳过"
    return 0
  fi
  if ! "$SSHD_BIN" -t 2>/dev/null; then
    warn "现有 sshd 配置有误, 先修好再改端口:"
    "$SSHD_BIN" -t 2>&1 | sed 's/^/  /' || true
    return 0
  fi

  local current_ports ans confirm f transition_ports
  current_ports=$(ssh_current_ports)
  if [ -z "$current_ports" ]; then
    warn "读不到 sshd 当前端口, 跳过"
    return 0
  fi
  if [ "$current_ports" = "$SSH_PORT" ]; then
    info "已只监听 $SSH_PORT"
    return 0
  fi
  if port_listening "$SSH_PORT" \
     && ! printf '%s\n' "$current_ports" | grep -qx "$SSH_PORT"; then
    warn "$SSH_PORT 已被其他程序占用, 跳过"
    return 0
  fi

  if [ "$CLOUD_PORT_OPEN" -ne 1 ] && is_tty; then
    printf '  商家安全组/ACL 已放行 TCP %s? [y/N] ' "$SSH_PORT"
    read -r ans </dev/tty || ans=""
    case "$ans" in
      y|Y|yes|YES) ;;
      *) info "跳过 SSH 修改, 放行后重跑即可"; return 0 ;;
    esac
  elif [ "$CLOUD_PORT_OPEN" -ne 1 ]; then
    warn "非交互运行, 不关闭旧端口"
    KEEP_OLD_PORT=1
  fi

  allow_local_firewall_port

  backup_file /etc/ssh/sshd_config
  for f in /etc/ssh/sshd_config.d/*.conf; do
    [ -e "$f" ] && backup_file "$f"
  done
  backup_file "$SOCKET_OVERRIDE"

  grep -qE '^[[:space:]]*Include[[:space:]]+.*sshd_config\.d' /etc/ssh/sshd_config \
    || sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config

  systemctl is-active --quiet ssh.socket 2>/dev/null && SSH_SOCKET_ACTIVE=1

  # 先新旧并存, 测通新端口才关旧的
  transition_ports=$(printf '%s\n%s\n' "$current_ports" "$SSH_PORT" | sort -un)
  # shellcheck disable=SC2086
  write_ssh_ports $transition_ports
  if ! "$SSHD_BIN" -t 2>/dev/null || ! restart_ssh; then
    warn "sshd 重启失败"
    rollback_ssh
    return 0
  fi
  sleep 1
  if ! port_listening "$SSH_PORT"; then
    warn "$SSH_PORT 未监听"
    rollback_ssh
    return 0
  fi
  info "sshd 监听: $(ssh_current_ports | tr '\n' ' ')"

  if [ "$KEEP_OLD_PORT" -eq 1 ]; then
    info "保留旧端口"
    return 0
  fi

  printf '  不要关这个窗口。另开终端测试: ssh -p %s root@<IP>\n' "$SSH_PORT"
  printf '  登录成功后输入 YES 关闭旧端口: '
  read -r confirm </dev/tty || confirm=""
  if [ "$confirm" != "YES" ]; then
    info "保留新旧双端口"
    return 0
  fi

  for f in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; do
    [ -e "$f" ] || continue
    [ "$f" = "$SSH_DROPIN" ] && continue
    if grep -qE '^[[:space:]]*Port[[:space:]]+' "$f"; then
      sed -i -E 's/^([[:space:]]*Port[[:space:]]+.*)$/# disabled by vps-init-lite: \1/' "$f"
    fi
  done
  write_ssh_ports "$SSH_PORT"
  if ! "$SSHD_BIN" -t 2>/dev/null || ! restart_ssh; then
    warn "关闭旧端口失败"
    rollback_ssh
    return 0
  fi
  sleep 1
  if port_listening "$SSH_PORT"; then
    info "sshd 只监听 $SSH_PORT"
  else
    warn "$SSH_PORT 未监听"
    rollback_ssh
  fi
}

setup_timezone
setup_swap
setup_journal
setup_ssh_port

log "完成"
info "时间 $(date '+%Y-%m-%d %H:%M:%S %Z')  备份 $BACKUP_DIR"
if is_tty; then
  printf '  删除本次备份? [y/N] '
  read -r del_ans </dev/tty || del_ans=""
  case "$del_ans" in
    y|Y|yes|YES)
      if [ -d "$BACKUP_DIR" ] && [ ! -L "$BACKUP_DIR" ]; then
        rm -rf "$BACKUP_DIR" && info "备份已删"
      fi ;;
    *) info "备份已保留, 清理旧备份: --clean-backups" ;;
  esac
fi
