# chroot-nginx

## Custom home installations

The package supports a root-owned dedicated home layout. Keep runtime
(`--prefix`) separate from persistent data, configuration and credentials.
The installer validates paths, existing service ownership and executable mount
options before stopping any service. For home paths with SELinux enabled it
requires `semanage`, `restorecon` and `matchpathcon`; it does not disable
SELinux or change permissions on personal home directories. Parent directories
must already have suitable ownership, permissions and labels (JarMaster
prepares its dedicated installation root).

The systemd unit waits for its actual filesystems with `RequiresMountsFor`.
A root-only `.install-layout-<service-name>` record is kept with persistent
configuration. Reinstall and uninstall validate the same recorded paths.
Ordinary uninstall preserves data, configuration, credentials and the record;
only explicit `--purge-data` removes them. Symlinks, overlapping managed paths
and mounted content below the runtime prefix are rejected before deletion.

Run `bash tests/install-layout-test.sh` for non-root safety checks. Real
service and SELinux Enforcing tests must use an isolated VM; the mocked safety
checks do not establish runtime compatibility.

离线 nginx 发行包，使用 Debian 12 AMD64 chroot 运行环境，供没有外网或宿主发行版不固定的 Linux 服务器使用。

## 构建与发布

`versions.env` 锁定 nginx.org 官方 stable 仓库的精确包版本。推送分支或 Pull Request 时 GitHub Actions 构建并验证；推送 `v*` tag 后，只有 Ubuntu 24 Hosted Runner 与自建 CentOS 7 / Linux 3.10 Runner 都通过验证，才会创建 GitHub Release。

自建 Runner 必须包含标签：`self-hosted`、`linux`、`x64`、`centos7-kernel310-nginx`，并且允许无交互 `sudo`。它会真实安装、启动 systemd 服务、请求站点、热加载新配置、验证错误配置被拒绝、终止 TLS 并重启服务。

非 Release 的工作流和失败工作流都会在结束时删除本次构建 Artifact，避免持续占用仓库空间。

## 安装发行包

```bash
tar -xzf chroot-nginx-<version>-linux-amd64.tar.gz
cd chroot-nginx-<version>-linux-amd64
sudo ./install.sh
sudo systemctl status chroot-nginx
curl http://127.0.0.1/
```

默认路径：

| 宿主机路径 | chroot 内路径 | 用途 |
| --- | --- | --- |
| `/opt/chroot-nginx` | — | rootfs 与启动脚本 |
| `/etc/chroot-nginx/conf.d` | `/etc/nginx/conf.d` | 站点配置 |
| `/etc/chroot-nginx/certs` | `/etc/nginx/certs` | TLS 证书与私钥 |
| `/var/lib/chroot-nginx/www` | `/var/www/html` | 站点文件 |
| `/var/log/chroot-nginx` | `/var/log/nginx` | 访问与错误日志 |

这四个目录在运行时 bind mount 进 rootfs，升级和普通卸载都不会删除它们。rootfs 里的 `/etc/nginx/nginx.conf` 属于发行包，每次安装都会重写，不要在里面改东西；所有自定义配置写到宿主机的 `conf.d` 目录，它已经被主配置的 `include /etc/nginx/conf.d/*.conf;` 收进 `http` 块。

首次安装会种入 `conf.d/default.conf`（含一段注释掉的 TLS 示例）和一份默认首页，之后的安装不再覆盖它们。

服务停止或重启时使用 nginx 的优雅退出机制；仍在处理的长连接最多等待 3 秒，之后由 nginx 关闭，避免 SSE、WebSocket 等连接长期阻塞服务操作。

## 修改配置与热加载

```bash
sudo vi /etc/chroot-nginx/conf.d/my-site.conf
sudo systemctl reload chroot-nginx
```

`reload` 会先在一次性 mount namespace 里重建挂载并执行 `nginx -t`，配置有错就直接失败、不会把正在跑的 master 弄挂。想单独做语法检查：

```bash
sudo /opt/chroot-nginx/bin/chroot-nginx-run --test --rootfs /opt/chroot-nginx/rootfs \
  --conf-dir /etc/chroot-nginx/conf.d --certs-dir /etc/chroot-nginx/certs \
  --www-dir /var/lib/chroot-nginx/www --log-dir /var/log/chroot-nginx
```

站点配置里引用证书时用 chroot 内的路径，例如把证书放到 `/etc/chroot-nginx/certs/fullchain.pem`，配置里写 `ssl_certificate /etc/nginx/certs/fullchain.pem;`。同理站点根目录写 `/var/www/html`。

## 权限模型

与 chroot-pg / chroot-mysql 不同，nginx 的 master 进程在 chroot 内以 root 运行，worker 由 `nginx.conf` 里的 `user chroot-nginx;` 降到非特权系统用户。原因是绑定 80/443 需要 `CAP_NET_BIND_SERVICE`，而 CentOS 7 的 3.10 内核没有 ambient capabilities，无法「先降权再绑特权端口」。如果不需要特权端口，可以把站点配置改成高端口，由宿主机做端口转发。

可覆盖默认值：

```bash
sudo ./install.sh --prefix /opt/chroot-nginx --conf-dir /etc/chroot-nginx/conf.d \
  --certs-dir /etc/chroot-nginx/certs --www-dir /var/lib/chroot-nginx/www \
  --log-dir /var/log/chroot-nginx --http-port 8080
```

`--http-port` 只影响首次种入的 `default.conf`；之后监听端口完全由 `conf.d` 里的 `listen` 决定。

`sudo ./uninstall.sh` 删除服务和 rootfs，保留配置、证书、站点文件和日志；`sudo ./uninstall.sh --purge-data` 会把这四样一起删掉，包含私钥，谨慎使用。
