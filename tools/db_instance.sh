#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTANCE_ROOT="${ROOT_DIR}/tmp_db_instances"
SCHEMA_FILE="${ROOT_DIR}/tests/fixtures/appdb_schema.sql"
COMPOSE_CMD=()

# Test fixture, not a production server. Perf and correctness gates must measure
# the client, not the host disk's fsync latency, so the datadir and server tmpdir
# live on size-capped tmpfs and per-commit flushing is relaxed. No test relies on
# data surviving a server/container restart: a fresh container re-initializes
# itself and loads the fixture schema via docker-entrypoint-initdb.d.
#
# The container has a memory limit so a test database cannot exhaust the shared
# host. tmpfs pages count toward it, so it must stay above the tmpfs caps
# (2 GiB + 512 MiB) plus the server's own memory. No extra swap is allowed.
#
# Image pinned by digest (MariaDB 11.4.10), shared with drift-workflows.
DEFAULT_IMAGE="mariadb@sha256:2f45480c9cac0545cd723ad0006d6ac28e173eeb6120b83ab31efc1a043dd325"
PROJECT_LABEL="org.drift-foundation.project"
PROJECT_NAME="drift-mariadb-client"
DIGEST_LABEL="org.drift-foundation.config-digest"

usage() {
	echo "usage:"
	echo "  $0 create <instance> [host_port] [image]"
	echo "  $0 up <instance>"
	echo "  $0 down <instance>"
	echo "  $0 ps <instance>        (also reports declared vs expected config digest)"
	echo "  $0 logs <instance>"
	echo "  $0 rm <instance>"
	echo "  $0 sql <instance> <sql>"
	echo "  $0 schema-load <instance> [sql_file]"
	exit 1
}

require_instance() {
	local instance="$1"
	if [[ -z "${instance}" ]]; then
		echo "error: instance is required" >&2
		usage
	fi
	validate_instance "${instance}"
}

validate_instance() {
	local instance="$1"
	if [[ ! "${instance}" =~ ^mdb[0-9]+-[a-z]$ ]]; then
		echo "error: invalid instance '${instance}' (expected mdb<version>-<slot>, e.g. mdb114-a)" >&2
		exit 1
	fi
}

ensure_under_root() {
	local root="$1"
	local path="$2"
	local root_real path_real
	root_real="$(canonicalize_path "${root}")"
	path_real="$(canonicalize_path "${path}")"
	case "${path_real}" in
		"${root_real}"/*) ;;
		*)
			echo "error: path escapes root: ${path_real} (root: ${root_real})" >&2
			exit 1
			;;
	esac
}

canonicalize_path() {
	local path="$1"
	if command -v realpath >/dev/null 2>&1; then
		if realpath -m / >/dev/null 2>&1; then
			realpath -m "${path}"
			return
		fi
		realpath "${path}"
		return
	fi
	if command -v python3 >/dev/null 2>&1; then
		python3 -c 'import os, sys; print(os.path.abspath(sys.argv[1]))' "${path}"
		return
	fi
	echo "error: cannot canonicalize path '${path}' (need realpath or python3)" >&2
	exit 1
}

read_env_key() {
	local env_file="$1"
	local key="$2"
	local line value
	line="$(grep -E "^${key}=" "${env_file}" | tail -n 1 || true)"
	if [[ -z "${line}" ]]; then
		echo "error: missing ${key} in ${env_file}" >&2
		exit 1
	fi
	value="${line#*=}"
	if [[ "${value}" == *$'\n'* || "${value}" == *$'\r'* ]]; then
		echo "error: invalid ${key} value" >&2
		exit 1
	fi
	printf "%s" "${value}"
}

validate_host_port() {
	local host_port="$1"
	if [[ ! "${host_port}" =~ ^[0-9]+$ ]]; then
		echo "error: invalid host port '${host_port}' (expected numeric)" >&2
		exit 1
	fi
	if ((host_port < 1 || host_port > 65535)); then
		echo "error: host port out of range '${host_port}' (expected 1-65535)" >&2
		exit 1
	fi
}

validate_image() {
	local image="$1"
	if [[ ! "${image}" =~ ^[A-Za-z0-9._/-]+((:[A-Za-z0-9._-]+)|(@sha256:[0-9a-f]{64}))$ ]]; then
		echo "error: invalid image '${image}'" >&2
		exit 1
	fi
}

slot_index() {
	local slot="$1"
	local code
	code=$(printf "%d" "'${slot}")
	echo $((code - 96))
}

derived_port() {
	local instance="$1"
	if [[ "${instance}" =~ ^mdb([0-9]+)-([a-z])$ ]]; then
		local ver="${BASH_REMATCH[1]}"
		local slot="${BASH_REMATCH[2]}"
		local idx
		idx=$(slot_index "${slot}")
		if ((idx < 1)); then
			echo "error: invalid slot in instance '${instance}'" >&2
			exit 1
		fi
		# Predictable port layout:
		# - version bucket by mdb<ver>-*
		# - slot offsets in +5 steps (a=+0, b=+5, c=+10, ...)
		# Example: mdb114-a -> 34114, mdb114-b -> 34119, mdb114-c -> 34124.
		echo $((34000 + ver + (idx - 1) * 5))
		return
	fi
	echo "error: cannot derive host port for '${instance}', expected pattern mdb<version>-<slot> (example: mdb114-a)" >&2
	exit 1
}

render_env() {
	local instance="$1"
	local host_port="$2"
	local image="$3"
	cat <<EOF
INSTANCE_NAME=${instance}
HOST_PORT=${host_port}
ROOT_PASSWORD=rootpw
APP_DB=appdb
APP_USER=app
APP_PASSWORD=apppw
IMAGE=${image}
EOF
}

render_my_cnf() {
	cat <<'EOF'
[mysqld]
character-set-server=utf8mb4
collation-server=utf8mb4_unicode_ci
skip_name_resolve=ON
bind-address=0.0.0.0

# The image's init step loads the fixture schema with the in-container client;
# match the host client (db-load-schema) so procs get the same charset context.
[client]
default-character-set=utf8mb4
EOF
}

render_compose() {
	local config_dir="$1"
	cat <<EOF
name: ${PROJECT_NAME}-\${INSTANCE_NAME}
services:
  db:
    image: \${IMAGE}
    container_name: \${INSTANCE_NAME}
    labels:
      ${PROJECT_LABEL}: ${PROJECT_NAME}
      ${DIGEST_LABEL}: \${CONFIG_DIGEST}
    ports:
      - "\${HOST_PORT}:3306"
    environment:
      MARIADB_ROOT_PASSWORD: \${ROOT_PASSWORD}
      MARIADB_DATABASE: \${APP_DB}
      MARIADB_USER: \${APP_USER}
      MARIADB_PASSWORD: \${APP_PASSWORD}
    tmpfs:
      - /var/lib/mysql:size=2g
      - /tmp:size=512m
    mem_limit: 4g
    memswap_limit: 4g
    volumes:
      - ${config_dir}/conf.d:/etc/mysql/conf.d:ro
      - ${SCHEMA_FILE}:/docker-entrypoint-initdb.d/10-appdb_schema.sql:ro
    command: ["--bind-address=0.0.0.0", "--innodb-flush-log-at-trx-commit=2", "--sync-binlog=0", "--innodb-doublewrite=0"]
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 2s
      timeout: 5s
      retries: 60
    restart: unless-stopped
EOF
}

# Digest over everything that defines the server's behavior: the rendered env
# (instance, port, image, credentials), my.cnf, and compose.yaml (tmpfs, server
# flags, mounts, labels). Computed from the current renderers, so an instance
# generated by an older version of this script, or hand-edited, does not match.
expected_digest() {
	local instance="$1"
	local host_port="$2"
	local image="$3"
	local config_dir="${INSTANCE_ROOT}/${instance}/config"
	{
		render_env "${instance}" "${host_port}" "${image}"
		render_my_cnf
		render_compose "${config_dir}"
	} | sha256sum | cut -d' ' -f1
}

# Same digest, over the generated files on disk.
generated_digest() {
	local instance="$1"
	local runtime_dir="${INSTANCE_ROOT}/${instance}/runtime"
	local config_dir="${INSTANCE_ROOT}/${instance}/config"
	{
		grep -v '^CONFIG_DIGEST=' "${runtime_dir}/run.env"
		cat "${config_dir}/conf.d/my.cnf"
		cat "${config_dir}/compose.yaml"
	} | sha256sum | cut -d' ' -f1
}

recreate_remedy() {
	local instance="$1"
	echo "  remedy: just db-rm ${instance} && just db-create ${instance} && just db-up ${instance}" >&2
}

# Refuse an instance whose generated files differ from what this script renders.
verify_generated_config() {
	local instance="$1"
	local env_file="${INSTANCE_ROOT}/${instance}/runtime/run.env"
	local host_port image declared expected actual
	host_port="$(read_env_key "${env_file}" "HOST_PORT")"
	image="$(read_env_key "${env_file}" "IMAGE")"
	declared="$(grep -E '^CONFIG_DIGEST=' "${env_file}" | tail -n 1 | cut -d= -f2 || true)"
	expected="$(expected_digest "${instance}" "${host_port}" "${image}")"
	actual="$(generated_digest "${instance}")"
	if [[ "${actual}" != "${expected}" || "${declared}" != "${expected}" ]]; then
		echo "error: instance '${instance}' config is stale or hand-edited (generated by an older db_instance.sh?)" >&2
		echo "  declared digest: ${declared:-<none>}" >&2
		echo "  expected digest: ${expected}" >&2
		recreate_remedy "${instance}"
		exit 1
	fi
	printf "%s" "${expected}"
}

container_exists() {
	docker inspect "$1" >/dev/null 2>&1
}

container_label() {
	local name="$1"
	local key="$2"
	docker inspect -f "{{ index .Config.Labels \"${key}\" }}" "${name}" 2>/dev/null || true
}

# A container is ours if it carries our project label, or (containers created
# before labels existed) if compose created it from this instance's compose.yaml.
require_owned_container() {
	local instance="$1"
	local compose_file="${INSTANCE_ROOT}/${instance}/config/compose.yaml"
	local project config_files
	project="$(container_label "${instance}" "${PROJECT_LABEL}")"
	if [[ "${project}" == "${PROJECT_NAME}" ]]; then
		return 0
	fi
	config_files="$(container_label "${instance}" "com.docker.compose.project.config_files")"
	if [[ "${config_files}" == "${compose_file}" ]]; then
		return 0
	fi
	echo "error: container '${instance}' is not owned by ${PROJECT_NAME} (label ${PROJECT_LABEL}='${project}'); refusing to touch it" >&2
	exit 1
}

compose_argv_for() {
	local instance="$1"
	local runtime_dir="${INSTANCE_ROOT}/${instance}/runtime"
	local config_dir="${INSTANCE_ROOT}/${instance}/config"
	local env_file="${runtime_dir}/run.env"
	local compose_file="${config_dir}/compose.yaml"
	if [[ ! -f "${env_file}" ]]; then
		echo "error: missing ${env_file}, run create first" >&2
		exit 1
	fi
	if [[ ! -f "${compose_file}" ]]; then
		echo "error: missing ${compose_file}, run create first" >&2
		exit 1
	fi
	if docker compose version >/dev/null 2>&1; then
		COMPOSE_CMD=(docker compose --env-file "${env_file}" -f "${compose_file}")
		return
	fi
	if command -v docker-compose >/dev/null 2>&1; then
		COMPOSE_CMD=(docker-compose --env-file "${env_file}" -f "${compose_file}")
		return
	fi
	echo "error: docker compose is not available" >&2
	exit 1
}

is_container_running() {
	local name="$1"
	local running
	running="$(docker inspect -f '{{.State.Running}}' "${name}" 2>/dev/null || true)"
	[[ "${running}" == "true" ]]
}

cmd_create() {
	local instance="$1"
	local host_port="${2:-}"
	local image="${3:-${DEFAULT_IMAGE}}"
	require_instance "${instance}"
	if [[ -z "${host_port}" ]]; then
		host_port="$(derived_port "${instance}")"
	fi
	validate_host_port "${host_port}"
	validate_image "${image}"
	local instance_dir="${INSTANCE_ROOT}/${instance}"
	local runtime_dir="${instance_dir}/runtime"
	local config_dir="${instance_dir}/config"
	ensure_under_root "${INSTANCE_ROOT}" "${instance_dir}"
	ensure_under_root "${INSTANCE_ROOT}" "${runtime_dir}"
	ensure_under_root "${INSTANCE_ROOT}" "${config_dir}"
	if [[ -e "${instance_dir}" ]]; then
		echo "already exists: ${instance_dir}"
		echo "instance '${instance}' already exists; leaving existing files unchanged"
		echo "use '$0 rm ${instance}' to remove and recreate"
		return 0
	fi
	mkdir -p "${runtime_dir}" "${config_dir}/conf.d"
	touch "${runtime_dir}/.db_instance_marker" "${config_dir}/.db_instance_marker"
	render_env "${instance}" "${host_port}" "${image}" > "${runtime_dir}/run.env"
	render_my_cnf > "${config_dir}/conf.d/my.cnf"
	render_compose "${config_dir}" > "${config_dir}/compose.yaml"
	local digest
	digest="$(expected_digest "${instance}" "${host_port}" "${image}")"
	echo "CONFIG_DIGEST=${digest}" >> "${runtime_dir}/run.env"
	echo "created instance '${instance}'"
	echo "instance: ${instance_dir}"
	echo "runtime: ${runtime_dir}"
	echo "config:  ${config_dir}"
	echo "port:    ${host_port}"
	echo "image:   ${image}"
	echo "digest:  ${digest}"
}

cmd_up() {
	local instance="$1"
	require_instance "${instance}"
	compose_argv_for "${instance}"
	local expected
	expected="$(verify_generated_config "${instance}")"
	if container_exists "${instance}"; then
		require_owned_container "${instance}"
		local declared
		declared="$(container_label "${instance}" "${DIGEST_LABEL}")"
		if [[ "${declared}" != "${expected}" ]]; then
			echo "error: container '${instance}' runs a different configuration; refusing to reuse it" >&2
			echo "  container digest: ${declared:-<none>}" >&2
			echo "  expected digest:  ${expected}" >&2
			recreate_remedy "${instance}"
			exit 1
		fi
		if is_container_running "${instance}"; then
			echo "already running: ${instance}"
			return 0
		fi
	fi
	# Datadir is tmpfs: a (re)started container initializes from scratch and loads
	# the fixture schema; --wait blocks until the healthcheck says it is ready.
	"${COMPOSE_CMD[@]}" up -d --wait
}

cmd_down() {
	local instance="$1"
	require_instance "${instance}"
	compose_argv_for "${instance}"
	if ! container_exists "${instance}"; then
		echo "already down: ${instance}"
		return 0
	fi
	require_owned_container "${instance}"
	"${COMPOSE_CMD[@]}" down
}

cmd_ps() {
	local instance="$1"
	require_instance "${instance}"
	compose_argv_for "${instance}"
	"${COMPOSE_CMD[@]}" ps
	local env_file="${INSTANCE_ROOT}/${instance}/runtime/run.env"
	local host_port image expected declared generated container
	host_port="$(read_env_key "${env_file}" "HOST_PORT")"
	image="$(read_env_key "${env_file}" "IMAGE")"
	expected="$(expected_digest "${instance}" "${host_port}" "${image}")"
	declared="$(grep -E '^CONFIG_DIGEST=' "${env_file}" | tail -n 1 | cut -d= -f2 || true)"
	generated="$(generated_digest "${instance}")"
	container="$(container_label "${instance}" "${DIGEST_LABEL}")"
	echo "config digest expected:  ${expected}"
	echo "config digest declared:  ${declared:-<none>}$([[ "${declared}" == "${expected}" && "${generated}" == "${expected}" ]] && echo "" || echo "  (STALE: recreate instance)")"
	echo "config digest container: ${container:-<none>}$( ! container_exists "${instance}" || [[ "${container}" == "${expected}" ]] && echo "" || echo "  (STALE: recreate instance)")"
}

cmd_logs() {
	local instance="$1"
	require_instance "${instance}"
	compose_argv_for "${instance}"
	"${COMPOSE_CMD[@]}" logs -f --tail=200
}

cmd_rm() {
	local instance="$1"
	require_instance "${instance}"
	local instance_dir="${INSTANCE_ROOT}/${instance}"
	local runtime_dir="${instance_dir}/runtime"
	local config_dir="${instance_dir}/config"
	ensure_under_root "${INSTANCE_ROOT}" "${instance_dir}"
	ensure_under_root "${INSTANCE_ROOT}" "${runtime_dir}"
	ensure_under_root "${INSTANCE_ROOT}" "${config_dir}"
	compose_argv_for "${instance}"
	if [[ ! -f "${runtime_dir}/.db_instance_marker" || ! -f "${config_dir}/.db_instance_marker" ]]; then
		echo "error: missing instance marker(s), refusing delete for '${instance}'" >&2
		exit 1
	fi
	if container_exists "${instance}"; then
		require_owned_container "${instance}"
	fi
	"${COMPOSE_CMD[@]}" down -v --remove-orphans
	# Instances created before the tmpfs datadir have a bind-mounted runtime/data
	# (and log/tmp) owned by the container's mysql uid; clear those as that uid.
	if [[ -d "${runtime_dir}/data" ]]; then
		local image
		image="$(read_env_key "${runtime_dir}/run.env" "IMAGE")"
		validate_image "${image}"
		docker run --rm -v "${runtime_dir}:/r" --entrypoint /bin/sh "${image}" -c 'rm -rf /r/data /r/log /r/tmp'
	fi
	rm -rf -- "${instance_dir}"
	echo "removed instance '${instance}'"
}

cmd_sql() {
	local instance="$1"
	local sql="$2"
	require_instance "${instance}"
	if [[ -z "${sql}" ]]; then
		echo "error: sql is required" >&2
		usage
	fi
	local runtime_dir="${INSTANCE_ROOT}/${instance}/runtime"
	local env_file="${runtime_dir}/run.env"
	if [[ ! -f "${env_file}" ]]; then
		echo "error: missing ${env_file}, run create first" >&2
		exit 1
	fi
	local instance_name root_password
	instance_name="$(read_env_key "${env_file}" "INSTANCE_NAME")"
	root_password="$(read_env_key "${env_file}" "ROOT_PASSWORD")"
	validate_instance "${instance_name}"
	docker exec -i "${instance_name}" mariadb -uroot "-p${root_password}" -e "${sql}"
}

cmd_schema_load() {
	local instance="$1"
	local sql_file="${2:-${ROOT_DIR}/tests/fixtures/appdb_schema.sql}"
	require_instance "${instance}"
	if [[ ! -f "${sql_file}" ]]; then
		echo "error: missing sql file '${sql_file}'" >&2
		exit 1
	fi
	local runtime_dir="${INSTANCE_ROOT}/${instance}/runtime"
	local env_file="${runtime_dir}/run.env"
	if [[ ! -f "${env_file}" ]]; then
		echo "error: missing ${env_file}, run create first" >&2
		exit 1
	fi
	local host_port root_password
	host_port="$(read_env_key "${env_file}" "HOST_PORT")"
	root_password="$(read_env_key "${env_file}" "ROOT_PASSWORD")"
	validate_host_port "${host_port}"
	mariadb -h 127.0.0.1 -P "${host_port}" -u root "-p${root_password}" < "${sql_file}"
	echo "loaded schema into '${instance}' from ${sql_file}"
}

main() {
	local action="${1:-}"
	case "${action}" in
		create)
			shift
			cmd_create "${1:-}" "${2:-}" "${3:-}"
			;;
		up)
			shift
			cmd_up "${1:-}"
			;;
		down)
			shift
			cmd_down "${1:-}"
			;;
		ps)
			shift
			cmd_ps "${1:-}"
			;;
		logs)
			shift
			cmd_logs "${1:-}"
			;;
		rm)
			shift
			cmd_rm "${1:-}"
			;;
		sql)
			shift
			cmd_sql "${1:-}" "${2:-}"
			;;
		schema-load)
			shift
			cmd_schema_load "${1:-}" "${2:-}"
			;;
		*)
			usage
			;;
	esac
}

main "$@"
