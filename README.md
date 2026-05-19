# Gerrit + LDAP（Podman Compose）

在 **Podman** 上编排 **Gerrit**、**OpenLDAP** 与 **phpLDAPadmin**，用 **`scripts/service.sh`** 封装 **`podman compose`**：准备宿主机目录与配置模板、启停栈、以及可选的 **LDAP 引导**（`ldapadd` + 重启 Gerrit + 等待 HTTP）。

---

## 前置要求

- **Podman**（常用 rootless；本仓库默认主机端口 ≥ 1024）
- **Compose 提供方**：`podman compose` 会调用 **docker-compose** 或 **podman-compose**。若未安装会出现：

  `Error: looking up compose provider failed`

### 安装 podman-compose（推荐）

```bash
pip install --user podman-compose
export PATH="$HOME/.local/bin:$PATH"
```

可将 `export PATH=...` 写入 `~/.bashrc` 后 `source ~/.bashrc`。

### 系统包（可选）

```bash
sudo apt install podman-compose
```

---

## 仓库结构（简要）

| 路径 | 说明 |
|------|------|
| `compose.yaml` | 服务定义：Gerrit、OpenLDAP、phpLDAPadmin |
| `scripts/service.sh` | `start` / `stop` / `bootstrap` 入口 |
| `templates/*.config` | 站点配置模板；首次 `start` 会复制到 `config/etc/`（目标已存在则跳过） |
| `ldap/bootstrap.ldif` | LDAP 初始条目（`admin`、`demo` 用户与 `gerrit-admins` 组） |
| `config/` | 数据与配置挂载目录（由 `start` 创建子目录，见下文） |

---

## 常用命令

在工作副本**根目录**执行：

```bash
./scripts/service.sh start                 # 创建目录 + 种子化 config/etc + podman compose up -d
./scripts/service.sh start --bootstrap     # 同上，up 成功后执行 bootstrap
./scripts/service.sh bootstrap             # 仅引导（栈须已 up）
./scripts/service.sh stop                # podman compose down（可加 -v 删卷）
./scripts/service.sh --help
```

说明：

- **`start`** 默认**不**跑 bootstrap；需要 LDAP 导入时加 **`--bootstrap`**，或先 **`start`** 再 **`bootstrap`**。
- 除 **`--bootstrap`** 外，`start` 的其余参数会**原样**传给 **`podman compose up -d`**（例如 **`./scripts/service.sh start --build`**）。
- **`bootstrap`** / **`start --bootstrap`** 会 **`podman restart`** Gerrit 容器；容器名默认为 **`gerrit_gerrit_1`**，可通过环境变量 **`GERRIT_CONTAINER`** 覆盖。

不通过脚本时，等价于在项目根目录执行 **`podman compose -f compose.yaml up -d`**（需自行 **`mkdir -p`**，见下节）。

---

## 配置与数据目录

`compose.yaml` 使用 **`./config/...`** 绑定挂载。

**`./scripts/service.sh start`** 会执行：

```text
mkdir -p config/{etc,git,db,index,cache} config/ldap/{var,etc}
```

并对 **`templates/*.config`** 逐个：若 **`config/etc/<同名>`** 不存在，则 **`cp -a`** 过去（**不覆盖**已有文件）。

- **`config/etc/gerrit.config`**：含 **`[auth] type = ldap`**、**`[ldap]`** 与 **`[capability]`**（`ldap/gerrit-admins` 全局能力等），内容以 **`templates/gerrit.config`** 为准。
- **`config/etc/secure.config`**：Gerrit 从此读取 **`[ldap] password`** 等敏感项（勿把绑定密码只写在 `gerrit.config`）。模板见 **`templates/secure.config`**。

若不用 `start`，至少需：

```bash
mkdir -p config/{etc,git,db,index,cache} config/ldap/{var,etc}
```

并自行放入 **`gerrit.config`** / **`secure.config`**。

---

## 组件与端口（rootless 默认）

非 root 用户无法在主机监听 **小于 1024 的端口**，故默认映射如下（容器内端口不变）：

| 服务 | 本机访问 | 容器内 |
|------|----------|--------|
| Gerrit HTTP | http://localhost:8080 | 8080 |
| Gerrit SSH | localhost:29418 | 29418 |
| LDAP | localhost:1389（TLS 1636） | 389 / 636 |
| phpLDAPadmin | https://localhost:6443 | 443 |

Gerrit 的 **`CANONICAL_WEB_URL`** 在 `compose.yaml` 中为 **`http://localhost:8080`**；若改主机端口或域名，请同步修改 **`compose.yaml`** 与 **`config/etc/gerrit.config`** 中的 **`canonicalWebUrl`**。

---

## Gerrit 卷与 `:U`（Podman）

Gerrit 镜像以非 root 用户运行。对 **`./config/...`** 的挂载带 **`:U`**，便于 rootless Podman 将目录属主交给容器用户。首次 **`up`** 后宿主机上 **`config/etc`** 等可能变为容器映射 UID，若无法直接编辑，可在容器内以 root 覆盖，例如：

```bash
podman exec -u 0 gerrit_gerrit_1 sh -c 'cat > /var/gerrit/etc/gerrit.config' < templates/gerrit.config
```

（将 **`gerrit_gerrit_1`** 换为你的容器名，或通过 **`GERRIT_CONTAINER`** 与 `service.sh` 保持一致。）

---

## 首次部署与 LDAP 账号

**`ldap/bootstrap.ldif`** 仅导入：

| 账号 | 密码 | 说明 |
|------|------|------|
| **admin** | 与用户名相同（`admin`） | 在 **`cn=gerrit-admins`**（posixGroup，`memberUid=admin`）中，对应 **`[capability]`** 里的 **`ldap/gerrit-admins`**（站点级管理员能力） |
| **demo** | 与用户名相同（`demo`） | 普通用户，不在管理员组 |

密码在 LDIF 中为 **SSHA**（仅适合开发）；导入后请尽快修改。

业务 Git 项目请在登录 Gerrit 后通过 **Web** 或 **SSH** 自行创建；**`bootstrap` 不会**通过 REST 自动建库。

**说明**：Gerrit 内置 **`All-Projects`**、**`All-Users`** 等元仓库无法删除。若 LDAP 数据卷中仍有历史条目，可清空 **`config/ldap/var`** 与 **`config/ldap/etc`** 后重新 **`up`** 再 **`bootstrap`**。

推荐顺序：

1. 确保 **`config/etc/secure.config`** 中 **`[ldap] password`** 与 **`compose.yaml`** 里 **`LDAP_ADMIN_PASSWORD`**（默认 **`admin`**）一致；若由 **`start`** 首次从模板复制 **`secure.config`**，请在 **`up`** 前编辑好该文件。  
2. **`./scripts/service.sh start --bootstrap`**（或先 **`start`** 再 **`./scripts/service.sh bootstrap`**）。  
3. 浏览器访问 Gerrit HTTP 地址：使用 **`admin` / `admin`** 或 **`demo` / `demo`** 登录。

一键示例：

```bash
./scripts/service.sh start --bootstrap
```

---

## `bootstrap` 在做什么

与 **`start --bootstrap`** 在 **`up -d` 之后**执行的那段逻辑相同：

1. 在 **ldap** 容器内 **`ldapadd`** 导入 **`ldap/bootstrap.ldif`**（**`-c`** 遇重复 DN 会继续；重复条目可忽略或清理后重导）。  
2. **`podman restart`** **`GERRIT_CONTAINER`**（默认 **`gerrit_gerrit_1`**）。  
3. 轮询 **`GERRIT_HTTP`**（默认 **`http://127.0.0.1:8080`**）直到 Gerrit HTTP 返回成功，最长约 **180** 秒。

可通过环境变量覆盖 LDAP 管理绑定（与 **`ldapadd -D/-w`** 一致）：

- **`LDAP_ADMIN_DN`**（默认 **`cn=admin,dc=nokia,dc=org`**）  
- **`LDAP_ADMIN_PASSWORD`**（默认 **`admin`**，需与 OpenLDAP 配置一致）

---

## 环境变量小结

| 变量 | 默认 | 用途 |
|------|------|------|
| **`GERRIT_CONTAINER`** | `gerrit_gerrit_1` | `bootstrap` 时 `podman restart` 的目标容器 |
| **`GERRIT_HTTP`** | `http://127.0.0.1:8080` | `bootstrap` 等待 Gerrit HTTP 就绪的 URL |
| **`LDAP_ADMIN_DN`** | `cn=admin,dc=nokia,dc=org` | `ldapadd` 绑定 DN |
| **`LDAP_ADMIN_PASSWORD`** | `admin` | `ldapadd` 绑定密码（与 **`compose.yaml`** 中 LDAP 管理员密码一致） |

---

## LDAP 登录提示「Authentication unavailable at this time」

常见原因是 Gerrit 使用 LDAP 绑定账号查询时**没有有效密码**，OpenLDAP 拒绝无密码绑定（日志中可能出现 **`unauthenticated bind ... disallowed`**）。

请把与 **`compose.yaml`** 中 **`LDAP_ADMIN_PASSWORD`** 一致的值写入 **`config/etc/secure.config`** 的 **`[ldap]`** 段，例如：

```ini
[ldap]
	password = admin
```

修改后重启 Gerrit，例如：

```bash
podman restart gerrit_gerrit_1
```

参考模板：**`templates/secure.config`**。

---

## 其它 LDAP 片段

若曾导入非 **posixGroup** 的 **`gerrit-admins`**，需删除后按 **posixGroup + memberUid** 重建，可参考 **`ldap/gerrit-admins-posix-only.ldif`** 与 **`ldap/bootstrap.ldif`** 中的组定义。
