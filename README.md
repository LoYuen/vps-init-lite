# vps-init-lite

自己新开 VPS 时用的初始化脚本，Debian / Ubuntu，root 运行。只做四件事：

- 时区 `Asia/Shanghai`，开启 NTP
- 没有 Swap（或太小）时建一个，`vm.swappiness=10`（已有配置不覆盖）
- journal 上限 200M、保留 7 天
- SSH 端口改到 `51222`，新端口测通后才关旧端口

不装面板、不调 TCP、不改登录方式、不升级软件包。防火墙只在已启用时放行新端口，不会替你启用。

## 使用

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/LoYuen/vps-init-lite/main/vps-init-lite.sh)
```

改 SSH 端口前，先在商家安全组 / ACL 里放行 TCP 51222。脚本只能放行本机防火墙，商家那层管不了。新端口没测通之前不要关当前窗口。

## 选项

```bash
--skip-ssh        只做前三项
--keep-old-port   SSH 新旧端口并存
--ssh-port N      指定 SSH 端口，默认 51222
--no-swap         不建 Swap
--journal-max N   journal 上限，默认 200M
--clean-backups   清理旧备份，保留最新一份
```

改动前的文件备份在 `/root/vps-init-lite-backup-<时间>/`。重复运行没问题，已配好的会跳过。

## License

MIT
