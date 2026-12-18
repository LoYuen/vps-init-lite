# vps-init-lite

只做四件事的 VPS 初始化脚本（Debian / Ubuntu，root 运行）：

1. 时区设为 `Asia/Shanghai`，开启 NTP 时间同步
2. 内存缓冲：无 Swap（或太小）时按内存大小建 Swap 文件；已有 `vm.swappiness` 配置（如 tcpfit）不覆盖
3. 日志保护：systemd journal 上限 200M、保留 7 天，清理超限旧日志；不动应用自己的日志
4. SSH 端口改到 `51222`：先新旧端口并存，在新窗口实测新端口能登录并输入 `YES` 后才关闭旧端口

不装面板、不调 TCP、不启用原本未启用的防火墙、不改 SSH 登录方式、不升级软件包。

## 一行命令

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/LoYuen/vps-init-lite/main/vps-init-lite.sh)
```

更稳妥的做法是把链接里的 `main` 换成某个 commit 的完整哈希，
这样以后仓库更新不会悄悄改变你实际运行的代码。

## 运行前必读

- 先在商家面板的安全组 / ACL 里放行 **TCP 51222**。脚本只能放行本机防火墙
  （UFW / firewalld / iptables），商家那一层在机器外面，脚本管不了。
- 全程不要关闭当前 SSH 窗口，直到新端口实测登录成功。
- 脚本里不要放任何密钥、Token、密码。公开仓库所有人都能看到，
  51222 这个端口号本身不是秘密，真正的防线是密钥登录。

## 选项

```bash
bash vps-init-lite.sh --skip-ssh       # 只做前三项
bash vps-init-lite.sh --keep-old-port  # SSH 新旧端口并存，不关旧端口
bash vps-init-lite.sh --ssh-port 51222 # 指定 SSH 端口（默认 51222）
bash vps-init-lite.sh --no-swap        # 不建 Swap
bash vps-init-lite.sh --journal-max 200M
bash vps-init-lite.sh --clean-backups  # 只清理旧备份目录，保留最新一份
```

重复运行无害：已配好的项会跳过。改动前的文件备份在
`/root/vps-init-lite-backup-<时间>/`，脚本结束时会询问是否删除本次备份
（默认保留）；旧备份可用 `--clean-backups` 清理，默认保留最新一份，
输入 `DELETE` 才真删。
