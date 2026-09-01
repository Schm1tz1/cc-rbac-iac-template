#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Export live Confluent Cloud / Schema Registry state into Terraform-ready files.
Merges what used to be schema_tf_importer.sh and accounts_tf_importer.sh into one
script with two subcommands that share their helper code.

Each subcommand writes into ONE standalone Terraform root per stage - terraform/uat,
terraform/prod, or terraform/org - each with its own provider.tf/variables.tf and its
own state (no Terraform workspaces involved). See that directory's README.md. They
only ever regenerate their own resource files (schemas.tf, or
service_accounts.tf/role_bindings.tf/topics.tf) and import-*.sh - they never touch
provider.tf/variables.tf, which are hand-maintained.

Usage:
  ./tf_importer.sh schema   [flags]   # confluent_schema resources (Schema Registry)
  ./tf_importer.sh accounts [flags]   # service accounts, role bindings, (optionally) topics

Run './tf_importer.sh schema --help' or './tf_importer.sh accounts --help' for the
flags each subcommand takes.

Both subcommands read their Confluent Cloud credentials from environment variables
first, with any matching flag taking precedence. That means the normal flow is just:

  source ./<stage>.env
  ./tf_importer.sh schema   --out-dir ../terraform/<stage>
  ./tf_importer.sh accounts --out-dir ../terraform/<stage>
  ./create_tfvars.sh <stage>    # writes ../terraform/<stage>/<stage>.tfvars

Recognized environment variables:
  SR_CLUSTER_ID          -> --sr-id                (schema + accounts)
  SR_API_URL             -> --sr-endpoint           (schema only)
  SR_API_KEY             -> --api-key               (schema only)
  SR_API_SECRET          -> --api-secret            (schema only)
  NAME_FILTER            -> --name-filter           (accounts only)
  ENV_ID                 -> --env-id                (accounts only)
  LKC_ID                 -> --lkc-id                (accounts only)
  KAFKA_REST_ENDPOINT    -> --kafka-rest-endpoint   (accounts only)
  KAFKA_API_KEY          -> --kafka-api-key         (accounts only)
  KAFKA_API_SECRET       -> --kafka-api-secret      (accounts only)
EOF
}

require() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Missing required command: $1" >&2
    exit 1
  }
}

json_escape() {
  jq -Rn --arg v "$1" '$v'
}

urlencode() {
  jq -nr --arg v "$1" '$v|@uri'
}

# sanitize_name NAME [DEFAULT_WORD]
sanitize_name() {
  local s="$1" default="${2:-resource}"
  s="${s,,}"
  s="${s//[^a-z0-9]/_}"
  s="${s#__}"
  s="${s%%_}"
  s="${s##_}"
  if [[ -z "$s" ]]; then
    s="$default"
  fi
  if [[ "$s" =~ ^[0-9] ]]; then
    s="${default}_${s}"
  fi
  printf '%s' "$s"
}

declare -A SEEN=()
# dedup_name OUT_VAR NAME [DEFAULT_WORD]
#
# Writes the deduped name into OUT_VAR via nameref rather than printing it for command
# substitution: `out="$(dedup_name ...)"` would run the whole function - including its
# SEEN[$base]=... mutations - in a subshell, so every call would see SEEN as still empty
# and no collision would ever be detected.
dedup_name() {
  local -n __dedup_out="$1"; shift
  local base
  base="$(sanitize_name "$1" "${2:-resource}")"
  if [[ -n "${SEEN[$base]:-}" ]]; then
    SEEN[$base]=$((SEEN[$base] + 1))
    __dedup_out="${base}_${SEEN[$base]}"
  else
    SEEN[$base]=1
    __dedup_out="$base"
  fi
}

# ---------------------------------------------------------------------------
# schema subcommand
# ---------------------------------------------------------------------------

usage_schema() {
  cat <<'EOF'
Export existing Confluent Schema Registry subjects into Terraform-ready files.

Requirements:
  * bash 4+, curl, jq

Usage:
  ./tf_importer.sh schema \
    --sr-id lsrc-abc123 \
    --sr-endpoint https://psrc-xxxxx.region.provider.confluent.cloud \
    --api-key <schema-registry-api-key> \
    --api-secret <schema-registry-api-secret> \
    --out-dir ../terraform/uat

Every flag above defaults to the matching environment variable
(SR_CLUSTER_ID, SR_API_URL, SR_API_KEY, SR_API_SECRET) — source your stage's .env file
(see scripts/template.env.example) and these flags become optional.

Optional flags:
  --include-internal        Include Kafka Streams internal changelog/repartition subjects
  --subject-regex REGEX     Only export subjects matching REGEX

What it generates, under --out-dir (normally terraform/uat or terraform/prod - see that
directory's README.md):
  * schemas.tf                - confluent_schema resources (latest-version mode). Resources
                                 only carry subject_name/format/schema/schema_reference - no
                                 connection metadata; that lives in the shared provider.tf.
  * import-schema.sh          - terraform import commands
  * schemas/<format>/...      - pretty schema files where possible
  * raw/<subject>.json        - raw SR API responses for reference

Notes:
  * This exporter targets the common case: subject_name + format + schema + schema_reference.
  * Metadata/rulesets are not expanded into Terraform blocks by this script.
    Raw payloads are saved under raw/ so you can extend the generated HCL if needed.
  * Kafka Streams internal subjects are skipped by default because they are application internals.
  * This subcommand never writes provider.tf/variables.tf - those are hand-maintained in
    each stage's own directory (terraform/uat, terraform/prod) and shared with the
    accounts subcommand.
EOF
}

schema_ext() {
  case "$1" in
    AVRO) printf 'avsc' ;;
    JSON) printf 'json' ;;
    PROTOBUF) printf 'proto' ;;
    *) printf 'txt' ;;
  esac
}

schema_dir() {
  case "$1" in
    AVRO) printf 'avro' ;;
    JSON) printf 'json' ;;
    PROTOBUF) printf 'proto' ;;
    *) printf 'other' ;;
  esac
}

is_internal_subject() {
  local subject="$1"
  [[ "$subject" =~ (-changelog|-repartition)(-key|-value)?$ ]]
}

write_schema_file() {
  local format="$1"
  local latest_json="$2"
  local out_path="$3"

  case "$format" in
    JSON|AVRO)
      if jq '.schema | fromjson' <<<"$latest_json" > "$out_path"; then
        return 0
      fi
      jq -r '.schema' <<<"$latest_json" > "$out_path"
      ;;
    PROTOBUF)
      jq -r '.schema' <<<"$latest_json" > "$out_path"
      ;;
    *)
      jq -r '.schema' <<<"$latest_json" > "$out_path"
      ;;
  esac
}

run_schema() {
  local SR_ID="${SR_CLUSTER_ID:-}"
  local SR_ENDPOINT="${SR_API_URL:-}"
  local API_KEY="${SR_API_KEY:-}"
  local API_SECRET="${SR_API_SECRET:-}"
  local OUT_DIR="./deployment"
  local INCLUDE_INTERNAL="false"
  local SUBJECT_REGEX=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --sr-id) SR_ID="$2"; shift 2 ;;
      --sr-endpoint) SR_ENDPOINT="$2"; shift 2 ;;
      --api-key) API_KEY="$2"; shift 2 ;;
      --api-secret) API_SECRET="$2"; shift 2 ;;
      --out-dir) OUT_DIR="$2"; shift 2 ;;
      --include-internal) INCLUDE_INTERNAL="true"; shift 1 ;;
      --subject-regex) SUBJECT_REGEX="$2"; shift 2 ;;
      -h|--help) usage_schema; exit 0 ;;
      *)
        echo "Unknown argument: $1" >&2
        usage_schema
        exit 1
        ;;
    esac
  done

  [[ -n "$SR_ID" ]] || { echo "--sr-id (or \$SR_CLUSTER_ID) is required" >&2; exit 1; }
  [[ -n "$SR_ENDPOINT" ]] || { echo "--sr-endpoint (or \$SR_API_URL) is required" >&2; exit 1; }
  [[ -n "$API_KEY" ]] || { echo "--api-key (or \$SR_API_KEY) is required" >&2; exit 1; }
  [[ -n "$API_SECRET" ]] || { echo "--api-secret (or \$SR_API_SECRET) is required" >&2; exit 1; }

  require curl
  require jq

  SR_ENDPOINT="${SR_ENDPOINT%/}"
  mkdir -p "$OUT_DIR"/schemas/{avro,json,proto,other} "$OUT_DIR/raw"

  local TF_FILE="$OUT_DIR/schemas.tf"
  local IMPORT_FILE="$OUT_DIR/import-schema.sh"

  : > "$TF_FILE"

  cat > "$IMPORT_FILE" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
VAR_FILE="$(ls -1 ./*.tfvars 2>/dev/null | head -n1)"
[[ -n "$VAR_FILE" ]] || { echo "No *.tfvars file found here - run create_tfvars.sh first" >&2; exit 1; }
EOF

  fetch_sr() {
    local path="$1"
    curl --silent --show-error --fail \
      -u "$API_KEY:$API_SECRET" \
      -H 'Content-Type: application/vnd.schemaregistry.v1+json' \
      "$SR_ENDPOINT$path"
  }

  local SUBJECTS
  mapfile -t SUBJECTS < <(fetch_sr "/subjects" | jq -r '.[]')

  SEEN=()
  local exported_count=0
  local skipped_internal_count=0
  local skipped_regex_count=0

  for subject in "${SUBJECTS[@]}"; do
    if [[ "$INCLUDE_INTERNAL" != "true" ]] && is_internal_subject "$subject"; then
      skipped_internal_count=$((skipped_internal_count + 1))
      continue
    fi

    if [[ -n "$SUBJECT_REGEX" ]] && [[ ! "$subject" =~ $SUBJECT_REGEX ]]; then
      skipped_regex_count=$((skipped_regex_count + 1))
      continue
    fi

    local encoded_subject latest_json resource_name format version schema_id dir_name ext
    local schema_rel_path schema_abs_path raw_path

    encoded_subject="$(urlencode "$subject")"
    latest_json="$(fetch_sr "/subjects/${encoded_subject}/versions/latest")"

    dedup_name resource_name "$subject" schema

    format="$(jq -r '.schemaType // "AVRO"' <<<"$latest_json")"
    version="$(jq -r '.version' <<<"$latest_json")"
    schema_id="$(jq -r '.id' <<<"$latest_json")"
    dir_name="$(schema_dir "$format")"
    ext="$(schema_ext "$format")"
    schema_rel_path="schemas/${dir_name}/${resource_name}.${ext}"
    schema_abs_path="$OUT_DIR/$schema_rel_path"
    raw_path="$OUT_DIR/raw/${resource_name}.json"

    jq '.' <<<"$latest_json" > "$raw_path"
    write_schema_file "$format" "$latest_json" "$schema_abs_path"

    {
      printf '# subject=%s version=%s schema_id=%s\n' "$subject" "$version" "$schema_id"
      printf 'resource "confluent_schema" "%s" {\n' "$resource_name"
      printf '  subject_name = %s\n' "$(json_escape "$subject")"
      printf '  format       = %s\n' "$(json_escape "$format")"
      printf '  schema       = file("${path.module}/%s")\n' "$schema_rel_path"

      while IFS= read -r ref; do
        [[ -n "$ref" ]] || continue
        name="$(jq -r '.name' <<<"$ref")"
        ref_subject="$(jq -r '.subject' <<<"$ref")"
        ref_version="$(jq -r '.version' <<<"$ref")"
        printf '\n  schema_reference {\n'
        printf '    name         = %s\n' "$(json_escape "$name")"
        printf '    subject_name = %s\n' "$(json_escape "$ref_subject")"
        printf '    version      = %s\n' "$ref_version"
        printf '  }\n'
      done < <(jq -c '.references[]?' <<<"$latest_json")

      printf '\n  lifecycle {\n'
      printf '    prevent_destroy = true\n'
      printf '  }\n'
      printf '}\n\n'
    } >> "$TF_FILE"

    printf 'terraform import -var-file="$VAR_FILE" confluent_schema.%s %q\n' \
      "$resource_name" \
      "$SR_ID/$subject/latest" >> "$IMPORT_FILE"

    exported_count=$((exported_count + 1))
  done

  chmod +x "$IMPORT_FILE"

  echo "Generated:" >&2
  echo "  $TF_FILE" >&2
  echo "  $IMPORT_FILE" >&2
  echo "  $OUT_DIR/schemas/" >&2
  echo "  $OUT_DIR/raw/" >&2
  echo "  (raw/ is reference only - not read by any generated .tf. Once you've confirmed" >&2
  echo "   terraform plan/apply is clean, you can delete it manually - not removed automatically)" >&2

  echo >&2
  echo "Summary:" >&2
  echo "  exported subjects: $exported_count" >&2
  echo "  skipped internal subjects: $skipped_internal_count" >&2
  echo "  skipped by regex: $skipped_regex_count" >&2

  echo >&2
  echo "Next steps (see $OUT_DIR/README.md if this is terraform/uat or terraform/prod):" >&2
  echo "  1. (back in scripts/) ./create_tfvars.sh <uat|prod|org> $OUT_DIR" >&2
  echo "  2. cd $OUT_DIR && terraform init" >&2
  echo "  3. ./import.sh" >&2
  echo "  4. terraform plan -var-file=<env>.tfvars" >&2
}

# ---------------------------------------------------------------------------
# accounts subcommand
# ---------------------------------------------------------------------------

usage_accounts() {
  cat <<'EOF'
Export existing Confluent Cloud service accounts, RBAC role bindings, and (optionally)
Kafka topics into Terraform-ready files.

Requirements:
  * bash 4+, curl, jq
  * confluent CLI, already logged in (`confluent login`) or otherwise authenticated -
    service accounts and role bindings are read via the CLI.

Usage:
  ./tf_importer.sh accounts \
    --name-filter <stage>- \
    --env-id <env-id> \
    --lkc-id <lkc-id> --sr-id <lsrc-id> \
    --kafka-rest-endpoint https://<lkc-id>.xxxx.confluent.cloud:443 \
    --kafka-api-key <kafka-cluster-api-key> --kafka-api-secret <kafka-cluster-api-secret> \
    --out-dir ../terraform/<stage>

  # Org-wide scope (e.g. the "cloud-monitoring" service account): no --env-id/--lkc-id/--sr-id,
  # no Kafka flags -> only service accounts + org-level role bindings are generated. These
  # belong in terraform/org, never terraform/uat or terraform/prod, UNLESS a role binding's
  # crn_pattern turns out to target a specific environment/cluster after all - then it
  # belongs in that stage's own directory instead.
  ./tf_importer.sh accounts --name-filter cloud- --out-dir ../terraform/org

Every flag below defaults to the matching environment variable (NAME_FILTER, ENV_ID,
LKC_ID, SR_CLUSTER_ID, KAFKA_REST_ENDPOINT, KAFKA_API_KEY, KAFKA_API_SECRET) — source
your stage's .env file and most of these flags become optional.

Required (flag or env var):
  --name-filter STRING    Only service accounts whose name contains STRING are exported.
  --out-dir DIR           Output directory - normally ../terraform/uat, ../terraform/prod,
                          or ../terraform/org (default ./deployment).

Optional flags (needed to scope role bindings / export topics):
  --env-id ENV_ID              Environment to scope role-binding lookups to (skip for org-wide SAs).
  --lkc-id LKC_ID               Kafka cluster ID. Enables Topic/Group/Transactional-Id CRN
                                 construction. Combine with the three --kafka-* flags to also
                                 export confluent_kafka_topic resources for that cluster.
  --sr-id SR_ID                  Schema Registry cluster ID. Needed to build a correct CRN for
                                 any Subject-scoped role binding.
  --kafka-rest-endpoint URL       Kafka cluster's REST endpoint (see <cluster>-details.json,
                                 field "rest_endpoint"). Required (with the two flags below) to
                                 export topics.
  --kafka-api-key KEY             Kafka-cluster-scoped API key (NOT the org/cloud key).
  --kafka-api-secret SECRET       Matching API secret.
  --include-internal              Include internal topics (leading "_" or *-changelog/-repartition).
  --topic-regex REGEX              Only export topics matching REGEX.

What it generates, under --out-dir (normally terraform/uat, terraform/prod, or
terraform/org - see that directory's README.md):
  * service_accounts.tf        - confluent_service_account resources
  * role_bindings.tf           - confluent_role_binding resources
  * topics.tf                  - confluent_kafka_topic resources (only if Kafka flags given).
                                  Resources only carry topic_name/partitions_count/config - no
                                  rest_endpoint/credentials/kafka_cluster block; that connection
                                  metadata lives in the shared provider.tf (kafka_id/
                                  kafka_rest_endpoint/kafka_api_key/kafka_api_secret).
  * import-accounts.sh         - terraform import commands for everything above
  * raw/                       - raw CLI/API JSON responses, for reference

Caveats (see each stage directory's README.md's "Known limitations" for the full text): API keys
are NOT imported (secrets are unrecoverable from Confluent Cloud once created - mint them via
`confluent api-key create` or the console, then set them by hand in that stage's .tfvars), and
role-binding CRNs are *reconstructed* from the CLI's flattened list output, not read verbatim
from the API - always sanity check with `terraform plan` before `apply`. This subcommand does
not write README.md - that file is hand-maintained, same as provider.tf/variables.tf.

Notes:
  * This assumes RBAC exclusively - there is no confluent_kafka_acl support here, matching
    schema mode's philosophy of covering what's deployed. If your org also uses ACLs, this
    subcommand won't export them.
  * Every generated confluent_role_binding/confluent_kafka_topic gets
    `lifecycle { prevent_destroy = true }` for the same reason confluent_schema resources do:
    accidental deletion of prod RBAC or a prod topic is exactly as destructive as an accidental
    schema deletion.
  * This subcommand never writes provider.tf/variables.tf - those are hand-maintained in
    each stage's own directory and shared with the schema subcommand.
EOF
}

is_internal_topic() {
  local topic="$1"
  [[ "$topic" == _* ]] || [[ "$topic" =~ (-changelog|-repartition)$ ]]
}

build_crn() {
  local org_id="$1" env="$2" lkc="$3" srid="$4" resource_type="$5" name="$6" pattern_type="$7"
  local crn="crn://confluent.cloud/organization=${org_id}"
  [[ -n "$env" ]] && crn="${crn}/environment=${env}"

  local suffix="$name"
  [[ "$pattern_type" == "PREFIXED" ]] && suffix="${name}*"

  case "$resource_type" in
    "") : ;;
    Topic) crn="${crn}/cloud-cluster=${lkc}/kafka=${lkc}/topic=${suffix}" ;;
    Group) crn="${crn}/cloud-cluster=${lkc}/kafka=${lkc}/group=${suffix}" ;;
    Transactional-Id) crn="${crn}/cloud-cluster=${lkc}/kafka=${lkc}/transactional-id=${suffix}" ;;
    Subject) crn="${crn}/schema-registry=${srid}/subject=${suffix}" ;;
    *)
      echo "WARN: unrecognized resource_type '${resource_type}' for '${name}' - crn_pattern below is env/org-level only, fix manually" >&2
      ;;
  esac
  printf '%s' "$crn"
}

run_accounts() {
  local NAME_FILTER="${NAME_FILTER:-}"
  local ENV_ID="${ENV_ID:-}"
  local LKC_ID="${LKC_ID:-}"
  local SR_ID="${SR_CLUSTER_ID:-}"
  local KAFKA_REST_ENDPOINT="${KAFKA_REST_ENDPOINT:-}"
  local KAFKA_API_KEY="${KAFKA_API_KEY:-}"
  local KAFKA_API_SECRET="${KAFKA_API_SECRET:-}"
  local OUT_DIR="./deployment"
  local INCLUDE_INTERNAL="false"
  local TOPIC_REGEX=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --name-filter) NAME_FILTER="$2"; shift 2 ;;
      --env-id) ENV_ID="$2"; shift 2 ;;
      --lkc-id) LKC_ID="$2"; shift 2 ;;
      --sr-id) SR_ID="$2"; shift 2 ;;
      --kafka-rest-endpoint) KAFKA_REST_ENDPOINT="$2"; shift 2 ;;
      --kafka-api-key) KAFKA_API_KEY="$2"; shift 2 ;;
      --kafka-api-secret) KAFKA_API_SECRET="$2"; shift 2 ;;
      --out-dir) OUT_DIR="$2"; shift 2 ;;
      --include-internal) INCLUDE_INTERNAL="true"; shift 1 ;;
      --topic-regex) TOPIC_REGEX="$2"; shift 2 ;;
      -h|--help) usage_accounts; exit 0 ;;
      *)
        echo "Unknown argument: $1" >&2
        usage_accounts
        exit 1
        ;;
    esac
  done

  [[ -n "$NAME_FILTER" ]] || { echo "--name-filter (or \$NAME_FILTER) is required" >&2; exit 1; }

  require curl
  require jq
  require confluent

  local TOPICS_ENABLED="false"
  if [[ -n "$LKC_ID" && -n "$KAFKA_REST_ENDPOINT" && -n "$KAFKA_API_KEY" && -n "$KAFKA_API_SECRET" ]]; then
    TOPICS_ENABLED="true"
  elif [[ -n "$LKC_ID" || -n "$KAFKA_REST_ENDPOINT" || -n "$KAFKA_API_KEY" || -n "$KAFKA_API_SECRET" ]]; then
    echo "Note: partial --lkc-id/--kafka-rest-endpoint/--kafka-api-key/--kafka-api-secret given -" >&2
    echo "      all four are required together to export topics. Skipping topics." >&2
  fi

  KAFKA_REST_ENDPOINT="${KAFKA_REST_ENDPOINT%/}"

  mkdir -p "$OUT_DIR/raw"

  local SA_TF="$OUT_DIR/service_accounts.tf"
  local RB_TF="$OUT_DIR/role_bindings.tf"
  local TOPICS_TF="$OUT_DIR/topics.tf"
  local IMPORT_FILE="$OUT_DIR/import-accounts.sh"

  echo "Resolving organization id..." >&2
  local ORG_ID
  ORG_ID="$(confluent organization list -o json | jq -r '[.[] | select(.is_current == true)][0].id // .[0].id // empty')"
  [[ -n "$ORG_ID" ]] || { echo "Could not resolve an organization id from 'confluent organization list'" >&2; exit 1; }

  if [[ -n "$ENV_ID" ]]; then
    echo "Setting active environment to $ENV_ID..." >&2
    confluent environment use "$ENV_ID" >&2
  fi

  cat > "$IMPORT_FILE" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
VAR_FILE="$(ls -1 ./*.tfvars 2>/dev/null | head -n1)"
[[ -n "$VAR_FILE" ]] || { echo "No *.tfvars file found here - run create_tfvars.sh first" >&2; exit 1; }
EOF

  : > "$SA_TF"
  : > "$RB_TF"

  echo "Fetching service accounts matching '${NAME_FILTER}'..." >&2
  confluent iam service-account list -o json > "$OUT_DIR/raw/service_accounts_all.json"
  local SA_ROWS
  mapfile -t SA_ROWS < <(jq -c --arg f "$NAME_FILTER" '[.[] | select(.name | contains($f))] | .[]' "$OUT_DIR/raw/service_accounts_all.json")

  if [[ "${#SA_ROWS[@]}" -eq 0 ]]; then
    echo "No service accounts matched --name-filter '${NAME_FILTER}'." >&2
  fi

  SEEN=()
  declare -A SA_RESOURCE_NAME=()
  local sa_count=0
  local rb_count=0
  local topic_count=0
  local skipped_internal_count=0
  local skipped_regex_count=0

  for row in "${SA_ROWS[@]}"; do
    local sa_id sa_name sa_description resource_name
    sa_id="$(jq -r '.id' <<<"$row")"
    sa_name="$(jq -r '.name' <<<"$row")"
    sa_description="$(jq -r '.description // ""' <<<"$row")"
    dedup_name resource_name "$sa_name"
    SA_RESOURCE_NAME[$sa_id]="$resource_name"

    {
      printf '# service_account=%s id=%s\n' "$sa_name" "$sa_id"
      printf 'resource "confluent_service_account" "%s" {\n' "$resource_name"
      printf '  display_name = %s\n' "$(json_escape "$sa_name")"
      printf '  description  = %s\n' "$(json_escape "$sa_description")"
      printf '}\n\n'
    } >> "$SA_TF"

    printf 'terraform import -var-file="$VAR_FILE" confluent_service_account.%s %s\n' "$resource_name" "$sa_id" >> "$IMPORT_FILE"
    sa_count=$((sa_count + 1))
  done

  for row in "${SA_ROWS[@]}"; do
    local sa_id sa_name sa_resource_name raw_rb_path
    sa_id="$(jq -r '.id' <<<"$row")"
    sa_name="$(jq -r '.name' <<<"$row")"
    sa_resource_name="${SA_RESOURCE_NAME[$sa_id]}"

    echo "Fetching role bindings for ${sa_name} (${sa_id})..." >&2
    raw_rb_path="$OUT_DIR/raw/role_bindings_${sa_resource_name}.json"
    confluent iam rbac role-binding list --principal "User:${sa_id}" --inclusive -o json > "$raw_rb_path"

    local RB_ROWS
    mapfile -t RB_ROWS < <(jq -c '.[]' "$raw_rb_path")

    for rb_row in "${RB_ROWS[@]}"; do
      local rb_id role environment logical_cluster resource_type resource_name_val pattern_type
      local crn name_part rb_resource_name
      rb_id="$(jq -r '.id' <<<"$rb_row")"
      role="$(jq -r '.role' <<<"$rb_row")"
      environment="$(jq -r '.environment // ""' <<<"$rb_row")"
      logical_cluster="$(jq -r '.logical_cluster // ""' <<<"$rb_row")"
      resource_type="$(jq -r '.resource_type // ""' <<<"$rb_row")"
      resource_name_val="$(jq -r '.name // ""' <<<"$rb_row")"
      pattern_type="$(jq -r '.pattern_type // ""' <<<"$rb_row")"

      crn="$(build_crn "$ORG_ID" "$environment" "$logical_cluster" "$SR_ID" "$resource_type" "$resource_name_val" "$pattern_type")"

      name_part="org"
      [[ -n "$resource_type" ]] && name_part="${resource_type}_${resource_name_val}"
      dedup_name rb_resource_name "${sa_name}_${role}_${name_part}"

      {
        printf '# principal=%s role=%s resource_type=%s name=%s pattern_type=%s rb_id=%s\n' \
          "$sa_name" "$role" "${resource_type:-<org>}" "${resource_name_val:-<none>}" "${pattern_type:-<none>}" "$rb_id"
        printf 'resource "confluent_role_binding" "%s" {\n' "$rb_resource_name"
        printf '  principal   = "User:${confluent_service_account.%s.id}"\n' "$sa_resource_name"
        printf '  role_name   = %s\n' "$(json_escape "$role")"
        printf '  crn_pattern = %s\n' "$(json_escape "$crn")"
        printf '\n  lifecycle {\n'
        printf '    prevent_destroy = true\n'
        printf '  }\n'
        printf '}\n\n'
      } >> "$RB_TF"

      printf 'terraform import -var-file="$VAR_FILE" confluent_role_binding.%s %s\n' "$rb_resource_name" "$rb_id" >> "$IMPORT_FILE"
      rb_count=$((rb_count + 1))
    done
  done

  if [[ "$TOPICS_ENABLED" == "true" ]]; then
    : > "$TOPICS_TF"

    fetch_kafka() {
      curl --silent --show-error --fail \
        -u "$KAFKA_API_KEY:$KAFKA_API_SECRET" \
        "$KAFKA_REST_ENDPOINT$1"
    }

    echo "Fetching topics for cluster ${LKC_ID}..." >&2
    fetch_kafka "/kafka/v3/clusters/${LKC_ID}/topics" > "$OUT_DIR/raw/topics_all.json"

    local TOPIC_ROWS
    mapfile -t TOPIC_ROWS < <(jq -c '.data[]' "$OUT_DIR/raw/topics_all.json")

    for topic_row in "${TOPIC_ROWS[@]}"; do
      local topic_name is_internal partitions_count topic_resource_name raw_topic_path configs_json
      topic_name="$(jq -r '.topic_name' <<<"$topic_row")"
      is_internal="$(jq -r '.is_internal' <<<"$topic_row")"
      partitions_count="$(jq -r '.partitions_count' <<<"$topic_row")"

      if [[ "$INCLUDE_INTERNAL" != "true" ]] && { [[ "$is_internal" == "true" ]] || is_internal_topic "$topic_name"; }; then
        skipped_internal_count=$((skipped_internal_count + 1))
        continue
      fi

      if [[ -n "$TOPIC_REGEX" ]] && [[ ! "$topic_name" =~ $TOPIC_REGEX ]]; then
        skipped_regex_count=$((skipped_regex_count + 1))
        continue
      fi

      dedup_name topic_resource_name "$topic_name"
      raw_topic_path="$OUT_DIR/raw/topic_${topic_resource_name}.json"
      jq '.' <<<"$topic_row" > "$raw_topic_path"

      configs_json="$(fetch_kafka "/kafka/v3/clusters/${LKC_ID}/topics/${topic_name}/configs")"
      jq '.' <<<"$configs_json" > "$OUT_DIR/raw/topic_${topic_resource_name}_configs.json"

      local DYNAMIC_CONFIGS
      mapfile -t DYNAMIC_CONFIGS < <(jq -c '.data[] | select(.source == "DYNAMIC_TOPIC_CONFIG")' <<<"$configs_json")

      {
        printf '# topic=%s partitions=%s\n' "$topic_name" "$partitions_count"
        printf '# kafka_id/rest_endpoint/credentials come from the provider block (see provider.tf) -\n'
        printf '# not repeated here (provider "Option #2: single Kafka cluster per workspace").\n'
        printf 'resource "confluent_kafka_topic" "%s" {\n' "$topic_resource_name"
        printf '  topic_name       = %s\n' "$(json_escape "$topic_name")"
        printf '  partitions_count = %s\n' "$partitions_count"

        if [[ "${#DYNAMIC_CONFIGS[@]}" -gt 0 ]]; then
          printf '\n  config = {\n'
          for cfg in "${DYNAMIC_CONFIGS[@]}"; do
            cfg_name="$(jq -r '.name' <<<"$cfg")"
            cfg_value="$(jq -r '.value' <<<"$cfg")"
            printf '    %s = %s\n' "$(json_escape "$cfg_name")" "$(json_escape "$cfg_value")"
          done
          printf '  }\n'
        fi

        printf '\n  lifecycle {\n'
        printf '    prevent_destroy = true\n'
        printf '  }\n'
        printf '}\n\n'
      } >> "$TOPICS_TF"

      printf 'terraform import -var-file="$VAR_FILE" confluent_kafka_topic.%s %s/%s\n' "$topic_resource_name" "$LKC_ID" "$topic_name" >> "$IMPORT_FILE"
      topic_count=$((topic_count + 1))
    done
  fi

  chmod +x "$IMPORT_FILE"

  echo "Generated:" >&2
  echo "  $SA_TF" >&2
  echo "  $RB_TF" >&2
  [[ "$TOPICS_ENABLED" == "true" ]] && echo "  $TOPICS_TF" >&2
  echo "  $IMPORT_FILE" >&2
  echo "  $OUT_DIR/raw/" >&2
  echo "  (README.md is hand-maintained per-directory - not regenerated here)" >&2
  echo "  (raw/ is reference only - not read by any generated .tf. Once you've confirmed" >&2
  echo "   terraform plan/apply is clean, you can delete it manually - not removed automatically)" >&2

  echo >&2
  echo "Summary:" >&2
  echo "  service accounts exported: $sa_count" >&2
  echo "  role bindings exported: $rb_count" >&2
  if [[ "$TOPICS_ENABLED" == "true" ]]; then
    echo "  topics exported: $topic_count" >&2
    echo "  skipped internal topics: $skipped_internal_count" >&2
    echo "  skipped by regex: $skipped_regex_count" >&2
  else
    echo "  topics: skipped (no --lkc-id/--kafka-rest-endpoint/--kafka-api-key/--kafka-api-secret)" >&2
  fi

  echo >&2
  echo "Next steps (see $OUT_DIR/README.md):" >&2
  echo "  1. (back in scripts/) ./create_tfvars.sh <uat|prod|org> $OUT_DIR" >&2
  echo "  2. cd $OUT_DIR && terraform init" >&2
  echo "  3. ./import.sh" >&2
  echo "  4. terraform plan -var-file=<env>.tfvars   # verify crn_pattern diffs before ever applying" >&2
}

# ---------------------------------------------------------------------------
# entrypoint
# ---------------------------------------------------------------------------

MODE="${1:-}"
case "$MODE" in
  schema)
    shift
    run_schema "$@"
    ;;
  accounts)
    shift
    run_accounts "$@"
    ;;
  -h|--help|"")
    usage
    exit 0
    ;;
  *)
    echo "Unknown subcommand: $MODE" >&2
    usage
    exit 1
    ;;
esac
