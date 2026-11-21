# PgBouncer 容器镜像

从 PgBouncer 官方 release 源码包构建，由 GitHub Actions 每日检查上游 release 并发布到 GHCR。
目标是跟随上游修复节奏，不依赖社区镜像的重新构建时间。

## 镜像内容

- Alpine 3.24 多阶段构建，运行阶段只保留二进制和运行库。
- 源码来自官方 `pgbouncer-<version>.tar.gz`，构建时校验 GitHub Release 资产公布的 SHA256。
- 启用 OpenSSL（TLS）和 c-ares，关闭 PAM、LDAP、systemd。
- 默认非 root，运行用户为 `postgres`（UID/GID 70）。
- 兼容 `pgbouncer/pgbouncer` 社区镜像的目录结构和环境变量习惯。

## 与社区镜像的兼容点

| 项目 | 值 |
| --- | --- |
| 二进制 | `/opt/pgbouncer/pgbouncer` |
| 运行用户 | `postgres`，UID/GID 70 |
| 配置目录 | `/etc/pgbouncer` |
| 入口脚本 | `/opt/pgbouncer/entrypoint.sh` |
| 默认端口 | 6432 |
| 示例配置 | `/opt/pgbouncer/etc/pgbouncer.ini`、`pgbouncer-minimal.ini`、`userlist.txt` |

入口脚本支持社区镜像的两类环境变量：

- `DATABASES_RAW`：用 `|` 分隔的 `[databases]` 条目。
- `DATABASES`：用 `|` 或 `,` 分隔的条目。
- `DATABASES_HOST`、`DATABASES_PORT`、`DATABASES_USER`、`DATABASES_PASSWORD`、`DATABASES_DBNAME` 等字段。
- `PGBOUNCER_<KEY>`：转换为 `[pgbouncer]` 中的 `<key> = <value>`，例如 `PGBOUNCER_LISTEN_PORT=6432` 对应 `listen_port = 6432`。

与社区入口脚本的差异（都是兼容性增强）：

- 已经挂载配置文件且没有设置 `DATABASES_*` 时，不会覆盖配置，直接启动。
- 可以用 `PGBOUNCER_CONFIG_FILE` 指定生成位置，例如只读根文件系统下写入 `/tmp/pgbouncer.ini`。
- 生成的配置文件权限为 `0600`，日志中的密码字段会脱敏。
- 配置缺失且没有提供环境变量时，打印明确错误并退出，不会带默认空配置启动。

## 镜像标签

以 1.26.1 为例：

| 标签 | 含义 |
| --- | --- |
| `1.26.1` | 精确版本 |
| `1.26` | 次版本 |
| `1` | 主版本 |
| `1.26.1-YYYYMMDD` | 版本 + 构建日期，对应社区镜像 `1.25.2-20260920` 的风格 |
| `latest` | 当前上游最新稳定版 |
| `edge` | main 分支最近一次构建，仅用于验证，不建议部署 |

版本标签在对应版本已经存在于 GHCR 时默认不重复构建。需要重建时使用手动触发的 `force`。

## CI 行为

`.github/workflows/build.yml` 的触发方式：

- `schedule`：每天 03:17 UTC 查询上游最新 release。GHCR 缺少该版本时才构建。
- `workflow_dispatch`：手动指定 `version`（`latest` 或 `X.Y.Z`）和 `force`。
- `push` tag `vX.Y.Z`：发布对应版本。
- `push` main：构建 `edge`；如果当前上游版本尚未发布，同时发布版本标签。
- `pull_request`：只构建和冒烟测试，不推送镜像。

构建细节：

- amd64 和 arm64 分别使用 GitHub 原生 runner `ubuntu-26.04` 和 `ubuntu-26.04-arm`，不使用 QEMU。
- 每个平台按 digest 推送，最后用 `docker buildx imagetools create` 合并成多架构 manifest。
- 使用 GitHub Actions cache 加速。
- 所有 Action 按 commit SHA 固定，Dependabot 每周更新 Action 和 Alpine 基础镜像。
- 冒烟测试覆盖二进制版本、默认 UID 70、只读根文件系统下的配置文件启动，以及 `DATABASES_*` 环境变量生成配置的启动方式。

## 使用

### 挂载配置文件（推荐）

下面的 `ghcr.io/<owner>/pgbouncer` 按实际镜像名调整：默认是 `ghcr.io/<owner>/<repo>`，
设置了仓库变量 `PGBOUNCER_IMAGE` 时以该变量为准。

```yaml
containers:
  - name: pgbouncer
    image: ghcr.io/<owner>/pgbouncer:1.26.1-YYYYMMDD
    command: ["/opt/pgbouncer/pgbouncer"]
    args: ["/etc/pgbouncer/pgbouncer.ini"]
    securityContext:
      runAsUser: 70
      runAsGroup: 70
      runAsNonRoot: true
      readOnlyRootFilesystem: true
      allowPrivilegeEscalation: false
      capabilities:
        drop: [ALL]
    volumeMounts:
      - name: config
        mountPath: /etc/pgbouncer
        readOnly: true
      - name: auth
        mountPath: /etc/pgbouncer-auth
        readOnly: true
      - name: tls
        mountPath: /etc/pgbouncer-tls
        readOnly: true
```

`command` 在 Kubernetes 中会覆盖镜像 ENTRYPOINT，因此不会触发环境变量模式，适合现有只读配置挂载方式。
在 Docker 中要绕过 ENTRYPOINT，需要使用 `--entrypoint /opt/pgbouncer/pgbouncer`。

### 环境变量模式

```bash
docker run --rm -p 6432:6432 \
  -e DATABASES_RAW='* = host=postgres port=5432' \
  ghcr.io/<owner>/pgbouncer:latest
```

社区兼容的默认值是 `auth_type = any`、`admin_users = postgres`、`ignore_startup_parameters = extra_float_digits`。
`auth_type = any` 只适合受信任网络内的临时使用，生产环境应挂载配置文件并配置 `scram-sha-256` 或 `auth_query`。

### 只读根文件系统 + 环境变量模式

```bash
docker run --rm --read-only --tmpfs /tmp \
  -e PGBOUNCER_CONFIG_FILE=/tmp/pgbouncer.ini \
  -e DATABASES_RAW='* = host=postgres port=5432' \
  ghcr.io/<owner>/pgbouncer:latest
```

## 本地构建

默认从 GitHub Release 下载源码包并校验 SHA256：

```bash
docker build -t pgbouncer:local .
```

网络受限时，可以用镜像地址覆盖下载 URL，但仍然会校验同一个 SHA256：

```bash
docker build \
  --build-arg PGBOUNCER_VERSION=1.26.1 \
  --build-arg PGBOUNCER_SHA256=00886a2994b4844cd37110970df777772cfc42a74c400522c82fba509a3f42d9 \
  --build-arg PGBOUNCER_DOWNLOAD_URL=https://mirror.example/pgbouncer-1.26.1.tar.gz \
  -t pgbouncer:local .
```

手动构建新版本时，需要同时更新 `PGBOUNCER_VERSION` 和对应的 SHA256。CI 会自动从 GitHub Release API 获取，不需要改 Dockerfile。

## 安全与维护

- 镜像不包含编译工具链，不包含 psql 客户端；需要 psql 的 sidecar 可沿用 `postgres:18-alpine`。
- 构建阶段使用官方 release 资产，并在下载后做 SHA256 校验。
- 运行阶段无 setuid 需求，不需要 Linux capabilities，可在只读根文件系统下运行。
- Alpine 基础镜像和 GitHub Actions 由 Dependabot 维护；需要把基础镜像更新应用到已发布的版本标签时，手动触发一次 `force` 构建。
- 多架构合并使用 `provenance: false`，避免矩阵构建产生的 `unknown/unknown` attestation 条目进入最终索引。
