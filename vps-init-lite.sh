#!/usr/bin/env bash
# vps-init-lite.sh — 只做四件事的 VPS 初始化脚本（Debian / Ubuntu，root 运行）
#
#   1. 时区设为 Asia/Shanghai，并开启 NTP 时间同步
#   2. 内存缓冲：无 Swap（或太小）时按内存大小建 Swap 文件，
#      已有 vm.swappiness 配置则不覆盖（例如 tcpfit 的设置优先）
#   3. 日志保护：限制 systemd journal 占用上限并清理超限旧日志，
#      不动应用自己的日志文件
#   4. SSH 端口改到 51222（可用 --ssh-port 改）：先新旧端口并存，
#      你在新窗口实测新端口能登录并输入 YES 后，才关闭旧端口
#
# 不做的事：不装面板、不调 TCP、不启用原本未启用的防火墙、
#            不改 SSH 登录方式（密码/密钥保持原样）、不升级软件包。
#
# 用法：
#   bash vps-init-lite.sh                  # 交互运行（推荐）
#   bash vps-init-lite.sh --skip-ssh       # 只做前三项
#   bash vps-init-lite.sh --keep-old-port  # SSH 新旧端口并存，不关旧端口
#   bash vps-init-lite.sh --ssh-port 51222 # 指定 SSH 端口（默认 51222）
#   bash vps-init-lite.sh --no-swap        # 不建 Swap
#   bash vps-init-lite.sh --journal-max 200M
#   bash vps-init-lite.sh --clean-backups  # 只清理旧备份目录（保留最新一份）
#
# 放到 GitHub 后一行命令（公开仓库，脚本里不要放任何密钥）：
#   bash <(curl -fsSL https://raw.githubusercontent.com/LoYuen/vps-init-lite/main/vps-init-lite.sh)
# 运行前：先在商家面板的安全组 / ACL 里放行 TCP 51222，
#         否则新端口从外面连不上。脚本管不了商家那一层。
# 运行中：不要关闭当前 SSH 窗口，直到新端口实测登录成功。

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
    *) echo "不认识的参数：$1（--help 看用法）" >&2; exit 2 ;;
  esac
  shift
done

case "$SSH_PORT" in
  ''|*[!0-9]*) echo "SSH 端口必须是数字：$SSH_PORT" >&2; exit 2 ;;
esac
if [ "$SSH_PORT" -lt 1024 ] || [ "$SSH_PORT" -gt 65535 ]; then
  echo "SSH 端口建议用 1024-65535 的高位端口，当前：$SSH_PORT" >&2
  exit 2
fi

log()  { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '    [警告] %s\n' "$*" >&2; }

is_tty() { { true </dev/tty; } 2>/dev/null; }

clean_backups() {
  # 只清理本脚本自己的备份目录，默认保留最新一份；输入 DELETE 才真删
  log "清理 vps-init-lite 备份目录"
  local dirs=() d base
  shopt -s nullglob
  for d in /root/vps-init-lite-backup-*; do
    base=$(basename "$d")
    # 严格匹配时间戳命名，软链接和不合规的一律不碰
    if [ -d "$d" ] && [ ! -L "$d" ] && printf '%s' "$base" | grep -qE '^vps-init-lite-backup-[0-9]{8}-[0-9]{6}$'; then
      dirs+=("$d")
    fi
  done
  shopt -u nullglob
  if [ "${#dirs[@]}" -eq 0 ]; then
    info "没有找到备份目录，无需清理"
    return 0
  fi
  # 目录名带时间戳，字典序即时间序；最后一个是最新的，保留
  local sorted newest
  sorted=$(printf '%s\n' "${dirs[@]}" | sort)
  newest=$(printf '%s\n' "$sorted" | tail -n1)
  info "找到 ${#dirs[@]} 个备份目录："
  while IFS= read -r d; do
    if [ "$d" = "$newest" ]; then
      info "  保留（最新）$d  $(du -sh "$d" 2>/dev/null | awk '{print $1}')"
    else
      info "  待删除      $d  $(du -sh "$d" 2>/dev/null | awk '{print $1}')"
    fi
  done <<< "$sorted"
  if [ "${#dirs[@]}" -eq 1 ]; then
    info "只有一个备份目录且为最新，保留不删"
    return 0
  fi
  if ! is_tty; then
    warn "非交互运行，只列出不删除。请在终端里运行并确认。"
    return 0
  fi
  printf '    输入 DELETE 删除上面标为待删除的目录，其他任意输入取消：'
  local confirm; read -r confirm </dev/tty || confirm=""
  if [ "$confirm" != "DELETE" ]; then
    info "已取消，没有删除任何目录"
    return 0
  fi
  while IFS= read -r d; do
    [ "$d" = "$newest" ] && continue
    # 删之前再验一遍路径，防止任何意外
    if [ -d "$d" ] && [ ! -L "$d" ] && printf '%s' "$(basename "$d")" | grep -qE '^vps-init-lite-backup-[0-9]{8}-[0-9]{6}$'; then
      rm -rf "$d" && info "已删除 $d"
    fi
  done <<< "$sorted"
  info "清理完成，保留最新备份：$newest"
}

if [ "$(id -u)" -ne 0 ]; then
  echo "必须以 root 运行：先执行 sudo -i，再运行本脚本。" >&2
  exit 1
fi

if [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-}" in
    debian|ubuntu) ;;
    *) warn "系统是 ${PRETTY_NAME:-未知}，本脚本按 Debian/Ubuntu 写，继续但请留意报错。" ;;
  esac
fi

if [ "$CLEAN_BACKUPS" -eq 1 ]; then
  clean_backups
  exit 0
fi

BACKUP_DIR="/root/vps-init-lite-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
info "改动前的文件备份在：$BACKUP_DIR"

backup_file() {
  # $1 原文件路径；存在才备份，保留目录结构
  local src="$1"
  [ -e "$src" ] || return 0
  mkdir -p "$BACKUP_DIR$(dirname "$src")"
  cp -a "$src" "$BACKUP_DIR$src" 2>/dev/null || warn "备份失败：$src"
}

# 交互输入读 /dev/tty 而不是 stdin：curl | bash 时 stdin 是管道，读它会把脚本本身吃掉

# ---------------------------------------------------------------- 时区与同步
setup_timezone() {
  log "1/4 时区 $TZ_NAME + NTP 时间同步"
  backup_file /etc/timezone

  if command -v timedatectl >/dev/null 2>&1 && timedatectl set-timezone "$TZ_NAME" 2>/dev/null; then
    info "时区已设为 $TZ_NAME"
  elif [ -e "/usr/share/zoneinfo/$TZ_NAME" ]; then
    ln -sf "/usr/share/zoneinfo/$TZ_NAME" /etc/localtime
    printf '%s\n' "$TZ_NAME" > /etc/timezone
    info "timedatectl 不可用，已用 /etc/localtime 软链接设时区"
  else
    warn "找不到时区文件 /usr/share/zoneinfo/$TZ_NAME，时区未改（可能缺 tzdata 包）"
  fi

  # 开 NTP：已有 chrony 在跑就用 chrony，否则用 systemd-timesyncd
  if systemctl is-active --quiet chrony 2>/dev/null || systemctl is-active --quiet chronyd 2>/dev/null; then
    info "检测到 chrony 正在运行，时间同步交给它"
  elif command -v timedatectl >/dev/null 2>&1 && timedatectl set-ntp true 2>/dev/null; then
    systemctl enable --now systemd-timesyncd >/dev/null 2>&1 || true
    info "已开启 NTP（systemd-timesyncd）"
  else
    warn "无法开启 NTP（容器环境常见），请确认宿主机时间本身是准的"
  fi

  info "当前时间：$(date '+%Y-%m-%d %H:%M:%S %Z')"
  if command -v timedatectl >/dev/null 2>&1; then
    timedatectl show -p Timezone -p NTP -p NTPSynchronized 2>/dev/null | sed 's/^/    /' || true
    if [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" != "yes" ]; then
      info "尚未同步不用慌，刚开启同步需要几分钟；"
      info "若长时间不同步，多半是商家网络挡了 UDP 123 出站。"
    fi
  fi
}

# ---------------------------------------------------------------- 内存缓冲
setup_swap() {
  log "2/4 内存缓冲（Swap）"
  if [ "$NO_SWAP" -eq 1 ]; then
    info "已按 --no-swap 跳过"
    return 0
  fi

  local mem_mb swap_mb target_mb free_mb fs_type
  mem_mb=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo)
  swap_mb=$(awk '/^SwapTotal:/ {printf "%d", $2/1024}' /proc/meminfo)
  info "物理内存 ${mem_mb}MB，现有 Swap ${swap_mb}MB"

  if [ "$swap_mb" -ge 512 ]; then
    info "已有足够 Swap，不重复建"
  else
    # 目标：小内存给 1G 缓冲，中等给 2G 封顶；只是防 OOM 的缓冲，不是拿来当内存用
    if [ "$mem_mb" -le 1024 ]; then target_mb=1024
    elif [ "$mem_mb" -le 2048 ]; then target_mb=2048
    else target_mb=2048; fi

    free_mb=$(df -Pm / | awk 'NR==2 {print $4}')
    if [ "$free_mb" -lt $((target_mb + 1024)) ]; then
      warn "根分区只剩 ${free_mb}MB，建 ${target_mb}MB Swap 后余量太小，跳过。先清磁盘再重跑。"
      return 0
    fi

    if [ -e /swapfile ]; then
      warn "/swapfile 已存在但未启用，为避免覆盖未知文件，跳过。请人工确认后处理。"
      return 0
    fi

    info "创建 ${target_mb}MB Swap 文件 /swapfile ..."
    fs_type=$(df -T / | awk 'NR==2 {print $2}')
    if [ "$fs_type" = "btrfs" ]; then
      truncate -s 0 /swapfile && chattr +C /swapfile 2>/dev/null || true
    fi
    if ! fallocate -l "${target_mb}M" /swapfile 2>/dev/null; then
      dd if=/dev/zero of=/swapfile bs=1M count="$target_mb" status=none || {
        warn "Swap 文件创建失败，跳过"; rm -f /swapfile; return 0; }
    fi
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null 2>&1 || { warn "mkswap 失败，跳过"; rm -f /swapfile; return 0; }
    if ! swapon /swapfile 2>/dev/null; then
      warn "swapon 失败（LXC/OpenVZ 等容器通常不允许自建 Swap），已删除文件，跳过"
      rm -f /swapfile
      return 0
    fi
    backup_file /etc/fstab
    if ! grep -qE '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab 2>/dev/null; then
      printf '/swapfile none swap sw 0 0\n' >> /etc/fstab
    fi
    info "Swap 已启用并写入 /etc/fstab（重启后自动挂载）"
  fi

  # swappiness：只在没人设置过时才设 10（尽量用内存，实在不够才用 Swap）。
  # 已有配置（例如 tcpfit 写的）一律不覆盖。
  if grep -RqsE '^[[:space:]]*vm\.swappiness' /etc/sysctl.d/ /etc/sysctl.conf 2>/dev/null; then
    info "已有 vm.swappiness 配置，保持不动：$(grep -RhsE '^[[:space:]]*vm\.swappiness' /etc/sysctl.d/ /etc/sysctl.conf 2>/dev/null | head -n1)"
  else
    printf 'vm.swappiness=10\n' > /etc/sysctl.d/98-vps-init-lite-memory.conf
    sysctl -w vm.swappiness=10 >/dev/null 2>&1 || true
    info "已设 vm.swappiness=10（内存优先，Swap 只作缓冲）"
  fi
  free -h | sed 's/^/    /'
}

# ---------------------------------------------------------------- 日志保护
setup_journal() {
  log "3/4 日志与磁盘保护（journal 上限 $JOURNAL_MAX，保留 7 天）"
  local dropin=/etc/systemd/journald.conf.d/99-vps-init-lite.conf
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
  # 提醒有没有别的 drop-in 写了同样的项、可能盖过我们（按文件名字典序，后者优先）
  local others
  others=$(grep -RlE '^[[:space:]]*SystemMaxUse' /etc/systemd/journald.conf.d/ /etc/systemd/journald.conf 2>/dev/null | grep -v "$dropin" || true)
  [ -n "$others" ] && warn "这些文件也设了 SystemMaxUse，可能与本设置冲突，请人工核对：$others"

  if systemctl restart systemd-journald 2>/dev/null; then
    info "journald 已按新上限重启"
  else
    warn "journald 重启失败（容器环境常见），上限将在下次启动时生效"
  fi
  journalctl --vacuum-size="$JOURNAL_MAX" --vacuum-time=7d >/dev/null 2>&1 || true
  journalctl --disk-usage 2>/dev/null | sed 's/^/    /' || true

  # 只报告 /var/log 占用，不删应用日志（面板/节点日志该由它们自己轮转）
  info "/var/log 当前占用：$(du -sh /var/log 2>/dev/null | awk '{print $1}')"
  info "最大的几个日志文件："
  find /var/log -type f -size +10M -exec du -h {} + 2>/dev/null | sort -rh | head -n 5 | sed 's/^/      /' || true
  if [ -d /etc/logrotate.d ]; then
    info "logrotate 配置存在，/var/log 下的系统日志会按其规则轮转"
  else
    warn "没有 logrotate，/var/log 下的文本日志不会自动轮转，建议安装 logrotate 包"
  fi
}

# ---------------------------------------------------------------- SSH 端口
SSHD_BIN="/usr/sbin/sshd"
SSH_DROPIN=/etc/ssh/sshd_config.d/00-vps-init-lite-port.conf
SOCKET_OVERRIDE=/etc/systemd/system/ssh.socket.d/override.conf
SSH_SOCKET_ACTIVE=0

ssh_current_ports() {
  "$SSHD_BIN" -T -C user=root,host=localhost,addr=127.0.0.1 2>/dev/null \
    | awk '$1=="port" {print $2}' | sort -un
}

port_listening() {
  # $1 端口；ss 不可用时退回看 sshd 生效配置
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
    systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || return 1
  fi
}

write_ssh_ports() {
  # $@ 要监听的端口列表；同时写 sshd drop-in 和（若 socket 激活）socket override
  local p
  mkdir -p /etc/ssh/sshd_config.d
  {
    echo "# 由 vps-init-lite.sh 生成，勿手改；备份在 $BACKUP_DIR"
    for p in "$@"; do echo "Port $p"; done
  } > "$SSH_DROPIN"
  chmod 644 "$SSH_DROPIN"
  if [ "$SSH_SOCKET_ACTIVE" -eq 1 ]; then
    mkdir -p "$(dirname "$SOCKET_OVERRIDE")"
    {
      echo "# 由 vps-init-lite.sh 生成"
      echo "[Socket]"
      echo "ListenStream="
      for p in "$@"; do echo "ListenStream=$p"; done
    } > "$SOCKET_OVERRIDE"
  fi
}

rollback_ssh() {
  warn "SSH 配置回滚中，恢复备份并重启 sshd ..."
  rm -f "$SSH_DROPIN" "$SOCKET_OVERRIDE"
  if [ -e "$BACKUP_DIR$SOCKET_OVERRIDE" ]; then
    mkdir -p "$(dirname "$SOCKET_OVERRIDE")"
    cp -a "$BACKUP_DIR$SOCKET_OVERRIDE" "$SOCKET_OVERRIDE"
  fi
  [ -e "$BACKUP_DIR/etc/ssh/sshd_config" ] && cp -a "$BACKUP_DIR/etc/ssh/sshd_config" /etc/ssh/sshd_config
  if [ -d "$BACKUP_DIR/etc/ssh/sshd_config.d" ]; then
    cp -a "$BACKUP_DIR/etc/ssh/sshd_config.d/." /etc/ssh/sshd_config.d/ 2>/dev/null || true
  fi
  "$SSHD_BIN" -t 2>/dev/null && restart_ssh || warn "回滚后 sshd 仍异常，请用商家 Console/VNC 检查"
}

allow_local_firewall_port() {
  # 只放行本机防火墙这一层；商家安全组/ACL 在机器外面，脚本管不了。
  # 原则：防火墙已启用就放行新端口；没启用绝不替你启用（默认拒绝会断面板/节点端口）。
  local handled=0
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    handled=1
    ufw allow "$SSH_PORT/tcp" comment "vps-init-lite SSH" >/dev/null 2>&1 \
      && info "UFW 已放行 $SSH_PORT/tcp" || warn "UFW 放行 $SSH_PORT 失败，请人工检查"
  fi
  if systemctl is-active --quiet firewalld 2>/dev/null; then
    handled=1
    firewall-cmd --permanent --add-port="$SSH_PORT/tcp" >/dev/null 2>&1 \
      && firewall-cmd --reload >/dev/null 2>&1 \
      && info "firewalld 已放行 $SSH_PORT/tcp" || warn "firewalld 放行 $SSH_PORT 失败，请人工检查"
  fi
  if [ "$handled" -eq 0 ] && command -v iptables >/dev/null 2>&1; then
    # INPUT 默认 DROP/REJECT 时才需要加规则；默认 ACCEPT 说明本机没拦，不用动
    if iptables -S INPUT 2>/dev/null | head -n1 | grep -qE '^-P INPUT (DROP|REJECT)'; then
      handled=1
      if iptables -C INPUT -p tcp --dport "$SSH_PORT" -j ACCEPT 2>/dev/null; then
        info "iptables 已有 $SSH_PORT/tcp 放行规则"
      elif iptables -I INPUT 1 -p tcp --dport "$SSH_PORT" -j ACCEPT 2>/dev/null; then
        info "iptables 已放行 $SSH_PORT/tcp"
        # 有 iptables-persistent 的规则文件就同步保存，重启后还在
        if [ -d /etc/iptables ] && command -v iptables-save >/dev/null 2>&1; then
          iptables-save > /etc/iptables/rules.v4 2>/dev/null \
            && info "iptables 规则已保存到 /etc/iptables/rules.v4" \
            || warn "iptables 规则保存失败，重启后放行可能丢失"
        else
          warn "未检测到 iptables 持久化，重启后这条放行规则可能丢失（若重启后 INPUT 也恢复默认 ACCEPT 则无影响）"
        fi
      else
        warn "iptables 放行 $SSH_PORT 失败，请人工检查"
      fi
    fi
  fi
  if [ "$handled" -eq 0 ] && command -v nft >/dev/null 2>&1 \
     && nft list ruleset 2>/dev/null | grep -qE 'policy drop'; then
    handled=1
    warn "检测到 nftables 有 drop 策略，链结构各机器不同，脚本不自动改，请人工放行 $SSH_PORT/tcp 后再继续"
  fi
  if [ "$handled" -eq 0 ]; then
    info "本机没有启用的防火墙拦截，$SSH_PORT 在系统层面已通；只剩商家安全组/ACL 那一层需要你放行"
  fi
}

setup_ssh_port() {
  log "4/4 SSH 端口改到 $SSH_PORT"
  if [ "$SKIP_SSH" -eq 1 ]; then
    info "已按 --skip-ssh 跳过"
    return 0
  fi

  SSHD_BIN=$(command -v sshd || echo /usr/sbin/sshd)
  if [ ! -x "$SSHD_BIN" ]; then
    warn "找不到 sshd，跳过 SSH 端口修改"
    return 0
  fi
  if ! "$SSHD_BIN" -t 2>/dev/null; then
    warn "现有 sshd 配置本身就通不过 sshd -t，先修好再改端口，跳过"
    "$SSHD_BIN" -t 2>&1 | sed 's/^/    /' || true
    return 0
  fi

  local current_ports
  current_ports=$(ssh_current_ports)
  info "当前 sshd 监听端口：$(echo "$current_ports" | tr '\n' ' ')"
  if [ "$current_ports" = "$SSH_PORT" ]; then
    info "已经只监听 $SSH_PORT，无需修改"
    return 0
  fi

  # 新端口被别的程序占用就停
  if port_listening "$SSH_PORT" && ! echo "$current_ports" | grep -qx "$SSH_PORT"; then
    warn "端口 $SSH_PORT 已被其他程序占用，跳过。查占用：ss -tlnp 'sport = :$SSH_PORT'"
    return 0
  fi

  # 商家安全组/ACL 这一层脚本管不了，必须先确认
  if [ "$CLOUD_PORT_OPEN" -ne 1 ] && is_tty; then
    printf '    先确认：商家面板的安全组 / ACL 已放行 TCP %s 了吗？没放行的话新端口从外面连不上。\n' "$SSH_PORT"
    printf '    已放行输入 y 继续，其他任意键跳过 SSH 修改：'
    local ans; read -r ans </dev/tty || ans=""
    case "$ans" in
      y|Y|yes|YES) ;;
      *) info "已跳过 SSH 修改。去商家面板放行 $SSH_PORT 后重跑本脚本即可，前三项重复跑无害。"; return 0 ;;
    esac
  elif [ "$CLOUD_PORT_OPEN" -ne 1 ]; then
    warn "非交互运行：假定商家安全组已放行 $SSH_PORT；且不会自动关闭旧端口。"
    KEEP_OLD_PORT=1
  fi

  allow_local_firewall_port

  # 备份 sshd 配置
  backup_file /etc/ssh/sshd_config
  local f
  for f in /etc/ssh/sshd_config.d/*.conf; do [ -e "$f" ] && backup_file "$f"; done
  backup_file "$SOCKET_OVERRIDE"

  # 主配置没有 Include 时 drop-in 不生效，补到文件顶部
  if ! grep -qE '^[[:space:]]*Include[[:space:]]+.*sshd_config\.d' /etc/ssh/sshd_config; then
    sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
    info "主配置缺 Include 行，已补到顶部"
  fi

  # Ubuntu 等发行版可能用 ssh.socket 激活，端口由 socket 决定
  if systemctl is-active --quiet ssh.socket 2>/dev/null; then
    SSH_SOCKET_ACTIVE=1
    info "检测到 ssh.socket 激活模式，同步改 socket 监听"
  fi

  # 第一步：新旧端口并存，旧连接不断
  local transition_ports
  transition_ports=$(printf '%s\n%s\n' "$current_ports" "$SSH_PORT" | sort -un)
  # shellcheck disable=SC2086
  write_ssh_ports $transition_ports
  if ! "$SSHD_BIN" -t 2>/dev/null; then
    warn "新配置通不过 sshd -t"; rollback_ssh; return 0
  fi
  if ! restart_ssh; then
    warn "sshd 重启失败"; rollback_ssh; return 0
  fi
  sleep 1
  if ! port_listening "$SSH_PORT"; then
    warn "重启后 $SSH_PORT 没有监听"; rollback_ssh; return 0
  fi
  info "sshd 现在同时监听：$(ssh_current_ports | tr '\n' ' ')"

  if [ "$KEEP_OLD_PORT" -eq 1 ]; then
    info "按要求保留旧端口。新端口实测能登录后，重跑本脚本并输入 YES 即可关旧端口。"
    return 0
  fi

  # 第二步：必须由你在新窗口实测成功后，才关旧端口
  printf '\n    *** 不要关这个窗口 ***\n'
  printf '    现在另开一个终端，用新端口登录测试：ssh -p %s root@<这台机器的IP或域名>\n' "$SSH_PORT"
  printf '    登录成功后回到这里输入 YES 关闭旧端口；输入其他任意内容则保留双端口：'
  local confirm; read -r confirm </dev/tty || confirm=""
  if [ "$confirm" != "YES" ]; then
    info "已保留新旧双端口。确认新端口可用后重跑本脚本即可关旧端口。"
    return 0
  fi

  # 注释掉其他文件里的 Port 行，只留我们的 drop-in
  for f in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; do
    [ -e "$f" ] || continue
    [ "$f" = "$SSH_DROPIN" ] && continue
    if grep -qE '^[[:space:]]*Port[[:space:]]+' "$f"; then
      sed -i -E 's/^([[:space:]]*Port[[:space:]]+.*)$/# vps-init-lite 已禁用: \1/' "$f"
      info "已注释 $f 里的旧 Port 行（备份在 $BACKUP_DIR）"
    fi
  done
  write_ssh_ports "$SSH_PORT"
  if ! "$SSHD_BIN" -t 2>/dev/null || ! restart_ssh; then
    warn "关闭旧端口时出错"; rollback_ssh; return 0
  fi
  sleep 1
  if port_listening "$SSH_PORT"; then
    info "完成：sshd 现在只监听 $SSH_PORT"
    info "提醒：商家安全组里旧端口的放行规则可以删了；本机 UFW/firewalld 的旧规则脚本没动，需要的话人工删。"
  else
    warn "重启后 $SSH_PORT 没有监听"; rollback_ssh
  fi
}

# ---------------------------------------------------------------- 主流程
setup_timezone
setup_swap
setup_journal
setup_ssh_port

log "完成，当前状态汇总"
info "时间：$(date '+%Y-%m-%d %H:%M:%S %Z')"
free -h | sed 's/^/    /'
df -h / | sed 's/^/    /'
journalctl --disk-usage 2>/dev/null | sed 's/^/    /' || true
if [ -x "${SSHD_BIN:-/usr/sbin/sshd}" ]; then
  info "sshd 监听端口：$(ssh_current_ports 2>/dev/null | tr '\n' ' ')"
fi
info "备份目录：$BACKUP_DIR"
if is_tty; then
  printf '    删除本次备份目录吗？确认一切正常再删，默认保留 [y/N]：'
  read -r del_ans </dev/tty || del_ans=""
  case "$del_ans" in
    y|Y|yes|YES)
      if [ -d "$BACKUP_DIR" ] && [ ! -L "$BACKUP_DIR" ]; then
        rm -rf "$BACKUP_DIR" && info "本次备份目录已删除"
      fi ;;
    *) info "已保留备份。以后清理旧备份可运行本脚本加 --clean-backups（保留最新一份）" ;;
  esac
fi
