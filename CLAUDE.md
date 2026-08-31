# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this
repository.

## What this repo is

A starting-point template for managing a Confluent Cloud Schema Registry, IAM (service
accounts/RBAC role bindings), and Kafka topics via Terraform, using the `confluentinc/confluent`
provider. Clone/copy this repo per new customer or project, then bootstrap one standalone
Terraform root per stage (fat/UAT, prod, dev, ... whatever stages that project needs).

Two top-level directories:

1. `scripts/` — shell tooling that talks directly to the Schema Registry REST API
   (list/delete subjects) and to Confluent Cloud IAM/Kafka (import service accounts, RBAC role
   bindings, and topics into Terraform). The importer lives behind one entrypoint,
   `tf_importer.sh` (subcommands `schema`/`accounts`), driven by environment variables from a
   per-stage `.env` file.
2. `terraform/_template/` — **not a live stage.** Copy this directory to `terraform/<stage>` to
   bootstrap each new standalone Terraform root. See `terraform/_template/README.md` for the
   step-by-step bootstrap and `terraform/README.md` for the file layout/workflow shared by every
   stage root once you have more than one.

There is no application code, build step, linter, or test suite — this is infrastructure/schema
management tooling only.

## Environment files and cluster naming

Cluster credentials live in `scripts/<stage>.env` files, each exporting `SR_CLUSTER_ID`,
`SR_API_URL`, `SR_API_KEY`, `SR_API_SECRET` (consumed by `list_subjects.sh`, `delete_subjects.sh`,
and `tf_importer.sh schema`), `NAME_FILTER`, `ENV_ID`, `LKC_ID`, `KAFKA_REST_ENDPOINT`,
`KAFKA_API_KEY`, `KAFKA_API_SECRET` (consumed by `tf_importer.sh accounts`), and `CLOUD_API_KEY`/
`CLOUD_API_SECRET` (consumed by `create_tfvars.sh`, for each stage directory's
`cloud_api_key`/`cloud_api_secret` - the importer itself doesn't need them, since it reads service
accounts/role bindings via an already-authenticated `confluent` CLI session). `list_subjects.sh`
and `delete_subjects.sh` take the stage name (matching the `.env` file, without extension) as
their argument and `source` it from their own directory (`scripts/`), so they can be invoked from
anywhere; `tf_importer.sh` and `create_tfvars.sh` instead expect the caller to `source` the right
`.env` first (see Common commands). Copy `scripts/template.env.example` to `scripts/<stage>.env`
to start a new one.

If a project needs a stage with no Schema Registry/Kafka cluster of its own - just a couple of
org-wide resources whose `crn_pattern` has no `environment=`/`cloud-cluster=`/
`schema-registry=` component (e.g. an org-wide monitoring service account) - that belongs in its
own standalone root too, **not** a fourth "real" environment: trim that root's `provider.tf`/
`variables.tf` down to just `cloud_api_key`/`cloud_api_secret` (see the comments in
`terraform/_template/provider.tf`/`variables.tf` for exactly what to strip), and its `.env` should
explicitly `unset` any `SR_*`/`LKC_ID`/`KAFKA_*` left over from an earlier stage's `.env` sourced
in the same shell, per the pattern in `scripts/template.env.example`.

**Every `.env` file and every `.tfvars` file contain live, unredacted Schema Registry and
Kafka-cluster API keys/secrets in plaintext once filled in.** Treat them as secrets: never print
their contents back in full, never paste them into commit messages, PRs, issues, or external
services, and don't add new credentials to the repo in plaintext without calling it out to
whoever owns the project first. `.gitignore` already excludes `*.env`, `*.tfvars`, `*.tfstate*`,
and `.terraform/` - keep it that way in any repo bootstrapped from this template.

## Common commands

Subject management (`scripts/`, can be run from anywhere — the scripts locate their own `.env`
and data files):

```bash
./scripts/list_subjects.sh <stage>      # GETs /subjects, writes them to scripts/subjects.txt
./scripts/delete_subjects.sh <stage>    # soft- then hard-deletes every subject in scripts/subjects-delete.txt
```

Both require `scripts/<stage>.env` to exist and `jq`/`curl` installed. Deletion is irreversible
(hard delete is permanent) — confirm the contents of `scripts/subjects-delete.txt` before running.

Bootstrap a brand-new stage root and populate it from live Confluent Cloud / Schema Registry
state, via `scripts/tf_importer.sh`'s `schema` and `accounts` subcommands. Both subcommands read
their Confluent Cloud credentials from environment variables first (`SR_CLUSTER_ID`/`SR_API_URL`/
`SR_API_KEY`/`SR_API_SECRET` for `schema`; `NAME_FILTER`/`ENV_ID`/`LKC_ID`/`SR_CLUSTER_ID`/
`KAFKA_REST_ENDPOINT`/`KAFKA_API_KEY`/`KAFKA_API_SECRET` for `accounts`), with any matching flag
overriding — a `scripts/<stage>.env` sourced first exports all of these, so the normal flow is:

```bash
cp -r terraform/_template terraform/<stage>       # one-time, per new stage - see its README.md
cp scripts/template.env.example scripts/<stage>.env   # fill in real values
cd terraform/<stage>
source ../../scripts/<stage>.env
../../scripts/tf_importer.sh schema   --out-dir .   # skip if this stage has no SR cluster
../../scripts/tf_importer.sh accounts --out-dir .
../../scripts/create_tfvars.sh <stage> ./
terraform init
./import.sh
terraform plan  -var-file=<stage>.tfvars
terraform apply -var-file=<stage>.tfvars
```

`schema` regenerates `schemas.tf`, `import-schema.sh`, `schemas/<avro|json|proto|other>/*`, and
`raw/*.json` for every subject in that Schema Registry instance (Kafka Streams
`-changelog`/`-repartition` subjects are skipped by default; pass `--include-internal` to keep
them, or `--subject-regex` to filter). `accounts` (requires `confluent login` already active - it
shells out to the `confluent` CLI for service accounts/role bindings) regenerates
`service_accounts.tf`, `role_bindings.tf`, `topics.tf` (only when the Kafka flags/env vars are
given), `import-accounts.sh`, and `raw/*.json` (never `README.md`, which is hand-maintained per
directory). Run `./tf_importer.sh schema --help` / `./tf_importer.sh accounts --help` for the full
flag reference.

`create_tfvars.sh` writes a full `<stage>.tfvars` into that stage's own directory from whatever
`.env` you sourced (any var not set - e.g. `CLOUD_API_KEY` until you've created one - is written
as `null`, matching `variables.tf`'s nullable defaults). It accepts any stage name; only the
literal name `org` is special-cased to skip the `schema_registry_*`/`kafka_*` fields.

## Architecture notes

- **Each stage is a fully standalone Terraform root** - its own `versions.tf`/`provider.tf`/
  `variables.tf` and its own `terraform.tfstate` in that directory. No Terraform workspaces, no
  shared or overwritten generated files. Refreshing one stage from live Confluent Cloud state
  never touches another.
- **All connection metadata lives at the provider level, not on individual resources.** Each
  stage directory's `provider.tf` sets `cloud_api_key`/`cloud_api_secret` and, for a stage with
  its own clusters, `schema_registry_id`/`schema_registry_rest_endpoint`/
  `schema_registry_api_key`/`schema_registry_api_secret` and `kafka_id`/`kafka_rest_endpoint`/
  `kafka_api_key`/`kafka_api_secret` once; `confluent_schema` resources carry only
  `subject_name`/`format`/`schema`/`schema_reference`, and `confluent_kafka_topic` resources
  carry only `topic_name`/`partitions_count`/`config` (per the Confluent provider's "single Kafka
  cluster per workspace" option).
- **A role binding's home is decided by its `crn_pattern`'s scope, not by which `--name-filter`
  produced it**: anything targeting a specific environment/cluster belongs in that stage's own
  directory; only bindings with a purely organization-scoped `crn_pattern` (no
  `environment=`/`cloud-cluster=`/`schema-registry=` component) belong in an org-wide root.
- **`dedup_name` in `tf_importer.sh` must be called directly (`dedup_name out_var name`), never
  via command substitution (`x="$(dedup_name name)"`).** Command substitution forks a subshell,
  so the function's `SEEN[...]=...` mutations would vanish the instant it returns and no
  collision would ever be detected. It takes the output variable name as its first argument and
  writes to it via a nameref instead.
- Terraform resource names are derived from SR subject names via `tf_importer.sh`'s
  `sanitize_name` (lowercase, non-alnum → `_`, collisions get a numeric suffix). To find the
  resource for a given subject, `grep` `schemas.tf` for the `# subject=<name>` comment above each
  resource block — every generated resource is preceded by one.
- Every generated `confluent_schema` resource has `lifecycle { prevent_destroy = true }`.
  Removing or renaming a subject in Terraform requires explicitly removing that guard first. The
  same guard is applied to every generated `confluent_role_binding`/`confluent_kafka_topic`.
- The actual schema content lives in `schemas/<format>/<resource_name>.<ext>` and is loaded via
  `file(...)`, not inlined in `schemas.tf`. `raw/<resource_name>.json` holds the full raw SR API
  response (including `references`, `schemaType`, id/version) for whichever subject was exported
  — useful when a generated resource is missing something (e.g. schema references) that isn't
  expanded into HCL.
- `scripts/subjects.txt` and `scripts/subjects-delete.txt` are plain data files, not config:
  `subjects.txt` is the output of the last `list_subjects.sh` run (a snapshot, may be stale — re-run
  to refresh); `subjects-delete.txt` is a manually curated input read by `delete_subjects.sh`.
- **API keys are not managed here.** Confluent Cloud never returns a key's secret after creation,
  so minting one (via `confluent api-key create` or the console) and filling it into the right
  `.tfvars` by hand remains the way to do it; `tf_importer.sh` never imports existing keys.
- **`crn_pattern` on every `confluent_role_binding` is reconstructed** from the CLI's flattened
  `role-binding list` output, not read verbatim from the API — always check `terraform plan` for
  an unexpected `crn_pattern` diff/replace before ever running `apply`.
- This assumes RBAC, not Kafka ACLs — `tf_importer.sh accounts` deliberately doesn't export ACLs.
  If a project uses ACLs, that's a gap to fill in separately.
