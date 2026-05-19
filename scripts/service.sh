#!/usr/bin/env bash
# 统一管理 Podman Compose 栈：启动 / 停止 / 站点引导（LDAP + Gerrit）
#
# 用法:
#   ./scripts/service.sh start              # 仅 up -d
#   ./scripts/service.sh start --bootstrap  # up -d 成功后执行 bootstrap
#   ./scripts/service.sh bootstrap
#   ./scripts/service.sh --help
set -euo pipefail

# =============================================================================
# 路径与 Compose
# =============================================================================
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="${HOME}/.local/bin:${PATH}"
cd "$ROOT"

readonly COMPOSE=(podman compose -f "$ROOT/compose.yaml")
GERRIT_CONTAINER="${GERRIT_CONTAINER:-gerrit_gerrit_1}"

die() {
  echo "错误: $*" >&2
  exit 1
}

run_compose() {
  "${COMPOSE[@]}" "$@"
}

# =============================================================================
# 帮助
# =============================================================================
usage() {
  echo "用法: $0 <子命令> [参数…]" >&2
  echo "  start       创建目录并从 templates/*.config 种子化 config/etc/；podman compose up -d" >&2
  echo "              需要 LDAP 引导时追加 --bootstrap（或之后单独: bootstrap）" >&2
  echo "  stop        停止并移除容器（podman compose down；可加 -v 删卷）" >&2
  echo "  bootstrap   站点引导（需栈已 start 且已部署 gerrit.config / secure.config）：" >&2
  echo "              ① ldapadd 导入 ldap/bootstrap.ldif（仅 admin/demo 用户 + gerrit-admins）" >&2
  echo "              ② 重启 Gerrit 并等待 HTTP 就绪（[capability] 见 templates → config/etc）" >&2
}

# =============================================================================
# start：宿主机 config 目录与模板
# =============================================================================
seed_templates_into_config() {
  mkdir -p "$ROOT/config/"{etc,git,db,index,cache} "$ROOT/config/ldap/"{var,etc}
  local f bn
  shopt -s nullglob
  for f in "$ROOT/templates"/*.config; do
    bn=$(basename "$f")
    if [[ ! -e "$ROOT/config/etc/$bn" ]]; then
      cp -a "$f" "$ROOT/config/etc/$bn"
      echo "已从模板安装: templates/$bn -> config/etc/$bn"
    fi
  done
  shopt -u nullglob
}

# 解析 start 专有参数；其余原样交给 `podman compose up -d`。
# 输出：START_WANT_BOOTSTRAP（0|1）、START_COMPOSE_ARGS（数组）
parse_start_args() {
  START_WANT_BOOTSTRAP=0
  START_COMPOSE_ARGS=()
  local a
  for a in "$@"; do
    if [[ "$a" == "--bootstrap" ]]; then
      START_WANT_BOOTSTRAP=1
    else
      START_COMPOSE_ARGS+=("$a")
    fi
  done
}

cmd_start() {
  seed_templates_into_config
  parse_start_args "$@"
  run_compose up -d "${START_COMPOSE_ARGS[@]}"
  if [[ "$START_WANT_BOOTSTRAP" -eq 1 ]]; then
    echo "start --bootstrap：执行站点引导…" >&2
    run_bootstrap
  fi
}

cmd_stop() {
  exec "${COMPOSE[@]}" down "$@"
}

# =============================================================================
# bootstrap：Gerrit HTTP 就绪
# =============================================================================
wait_gerrit_http() {
  local max="${1:-180}"
  local url="${GERRIT_HTTP:-http://127.0.0.1:8080}"
  local i=0
  echo "等待 Gerrit HTTP 就绪: $url （最多 ${max}s）…"
  while [[ "$i" -lt "$max" ]]; do
    if curl -fsS -o /dev/null --connect-timeout 2 --max-time 5 "$url/" 2>/dev/null; then
      echo "Gerrit HTTP 已就绪。"
      return 0
    fi
    sleep 1
    i=$((i + 1))
  done
  echo "错误: ${max}s 内 Gerrit HTTP 仍不可访问: $url" >&2
  return 1
}

# =============================================================================
# bootstrap：LDAP 初始条目
# =============================================================================
ldap_bootstrap() {
  local LDAP_ADMIN_DN="${LDAP_ADMIN_DN:-cn=admin,dc=nokia,dc=org}"
  local LDAP_ADMIN_PASSWORD="${LDAP_ADMIN_PASSWORD:-admin}"

  if ! run_compose exec -T ldap true 2>/dev/null; then
    die "无法 exec 到 ldap 容器。请先: $0 start"
  fi

  echo "导入 $ROOT/ldap/bootstrap.ldif ..."
  run_compose exec -T ldap \
    ldapadd -x -c \
    -H ldap://127.0.0.1:389 \
    -D "$LDAP_ADMIN_DN" \
    -w "$LDAP_ADMIN_PASSWORD" \
    < "$ROOT/ldap/bootstrap.ldif"

  echo "完成。LDAP 账号: admin/admin（站点管理员）, demo/demo（普通用户）。"
  echo "若条目已存在，ldapadd 会报错 duplicate；可忽略或先清理对应 DN 后重试。"
}

# =============================================================================
# bootstrap：流水线（LDAP → 重启 Gerrit；[capability] 见 config/etc/gerrit.config）
# =============================================================================
run_bootstrap() {
  ldap_bootstrap
  echo "重启 Gerrit 并等待 HTTP 就绪 …"
  podman restart "$GERRIT_CONTAINER"
  wait_gerrit_http 180
  echo "bootstrap 全部完成。"
}

# =============================================================================
# 入口
# =============================================================================
main() {
  if [[ $# -lt 1 ]]; then
    usage
    exit 1
  fi
  if [[ "$1" == "-h" || "$1" == "--help" ]]; then
    usage
    exit 0
  fi

  local cmd=$1
  shift

  case "$cmd" in
    start) cmd_start "$@" ;;
    stop) cmd_stop "$@" ;;
    bootstrap) run_bootstrap "$@" ;;
    *)
      echo "错误: 未知子命令 «$cmd»" >&2
      usage
      exit 1
      ;;
  esac
}

main "$@"
