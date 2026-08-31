# terraform/

Standalone Confluent Cloud Terraform roots, one per stage - this template ships only
[`_template/`](_template/README.md), which you copy to bootstrap each real stage
(`uat`/`prod`/`dev`/whatever a given project needs). This file covers what's common to every
stage root once you have more than one; each root's own README (copied and adapted from
`_template/README.md`) covers what's specific to it (cluster IDs, `.env` file, sibling links).

## Layout

* `_template/` - **not a live stage.** Scaffold to copy when bootstrapping a new standalone
  root. See [`_template/README.md`](_template/README.md) for the bootstrap steps.
* Everything else here (`uat/`, `prod/`, `org/`, ...) is a real, bootstrapped stage - add each
  one to this list as you create it.

Each stage is a fully standalone root: its own `versions.tf`/`provider.tf`/`variables.tf` and
its own `terraform.tfstate` in that directory - no Terraform workspaces, no shared or
overwritten generated files. Refreshing one from live Confluent Cloud state never touches the
others. `cloud_api_key`/`cloud_api_secret` is the one thing shared across every stage - IAM is
org-wide, not per-cluster, so the same key goes into every stage's `.tfvars` alike.

## File layout (same shape in every root)

**Static, hand-maintained - `tf_importer.sh` never touches these:**

* `versions.tf`, `provider.tf`, `variables.tf` - the `confluent` provider block and every
  credential/connection variable it needs. All connection metadata (Schema Registry
  endpoint/keys, Kafka cluster id/endpoint/keys, cloud API key/secret) lives here at the
  provider level, not on individual resources - `confluent_schema` needs nothing but
  `subject_name`/`format`/`schema`, and `confluent_kafka_topic` needs nothing but
  `topic_name`/`partitions_count`/`config` (see the Confluent provider docs, "Option #2:
  Manage a single Kafka cluster in the same Terraform workspace"). A stage with no Schema
  Registry/Kafka cluster of its own (org-wide scope only) declares only
  `cloud_api_key`/`cloud_api_secret` - see the comments in `_template/provider.tf`/
  `variables.tf` for what to strip.
* `terraform.tfvars.example` - template for `<stage>.tfvars`.
* `import.sh` - wrapper that runs whichever of `import-schema.sh`/`import-accounts.sh`
  `tf_importer.sh` generated in this directory.

**Generated - `tf_importer.sh` overwrites these on every run, no manual edits survive:**

* `schemas.tf`, `schemas/<format>/*`, `raw/*.json`, `import-schema.sh` - from
  `tf_importer.sh schema` (skip for a stage with no SR cluster of its own).
* `service_accounts.tf`, `role_bindings.tf`, `raw/*.json`, `import-accounts.sh` - from
  `tf_importer.sh accounts`. Only service accounts/role bindings scoped to *this*
  cluster/environment belong here; anything org-wide (no environment/cluster component in its
  `crn_pattern`) belongs in a dedicated org-wide root instead, regardless of which
  `--name-filter` produced it.
* `topics.tf` - from `tf_importer.sh accounts`, only when Kafka flags/env vars are given.

## Generic workflow

```bash
cd terraform/<stage>
source ../../scripts/<stage>.env
../../scripts/tf_importer.sh schema   --out-dir .    # skip if this stage has no SR cluster
../../scripts/tf_importer.sh accounts --out-dir .    # add --name-filter for an org-wide scope
../../scripts/create_tfvars.sh <stage> ./
terraform init
./import.sh
terraform plan  -var-file=<stage>.tfvars
terraform apply -var-file=<stage>.tfvars
```

Each root's own README spells this out with its concrete `.env` filename and flags.

## Known limitations (every stage root)

* **API keys are not managed here.** Confluent Cloud never returns a key's secret after
  creation - mint one via `confluent api-key create` or the console, then fill it into that
  stage's `.tfvars` by hand; `tf_importer.sh` never imports existing keys.
* **`crn_pattern` on every `confluent_role_binding` is reconstructed** from the CLI's
  flattened `role-binding list` output, not read verbatim from the API - always check
  `terraform plan` for an unexpected `crn_pattern` diff/replace before ever running `apply`.
* Re-running `tf_importer.sh` does not preserve manual edits to the files it regenerates.
* Every `confluent_schema`/`confluent_role_binding`/`confluent_kafka_topic` resource has
  `lifecycle { prevent_destroy = true }` - removing or renaming one requires explicitly
  removing that guard first.
