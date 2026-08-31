# cc-rbac-iac-template

A starting-point template for managing a [Confluent Cloud](https://confluent.cloud) Schema
Registry, IAM (service accounts/RBAC role bindings), and Kafka topics via Terraform, using the
[`confluentinc/confluent`](https://registry.terraform.io/providers/confluentinc/confluent/latest)
provider. Clone/copy this repo per new customer or project, then bootstrap one standalone
Terraform root per stage (UAT, prod, dev, ... whatever stages that project needs).

There is no application code, build step, linter, or test suite - this is infrastructure/schema
management tooling only.

## Layout

* [`scripts/`](scripts/) - shell tooling that talks directly to the Schema Registry REST API
  (list/delete subjects) and to Confluent Cloud IAM/Kafka (import service accounts, RBAC role
  bindings, and topics into Terraform).
* [`terraform/`](terraform/README.md) - `_template/` is scaffolding, not a live stage; copy it to
  `terraform/<stage>` to bootstrap each new standalone Terraform root. See
  [`terraform/_template/README.md`](terraform/_template/README.md) for the step-by-step bootstrap
  and [`terraform/README.md`](terraform/README.md) for the file layout/workflow shared by every
  stage root once you have more than one.

## Quickstart: bootstrap a new stage

```bash
cp -r terraform/_template terraform/<stage>            # one-time, per new stage
cp scripts/template.env.example scripts/<stage>.env    # fill in real values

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

`accounts` requires an already-authenticated `confluent login` session, since it shells out to
the `confluent` CLI for service accounts/role bindings. Full details, flags, and what each
subcommand regenerates live in [`CLAUDE.md`](CLAUDE.md) and the two `terraform/` READMEs above.

## Subject management

Run from anywhere - both scripts locate their own `.env` and data files under `scripts/`:

```bash
./scripts/list_subjects.sh <stage>      # GETs /subjects, writes them to scripts/subjects.txt
./scripts/delete_subjects.sh <stage>    # soft- then hard-deletes every subject in scripts/subjects-delete.txt
```

Both require `scripts/<stage>.env` and `jq`/`curl`. Deletion is irreversible (hard delete is
permanent) - always confirm the contents of `scripts/subjects-delete.txt` before running.

## Secrets

Every `.env` and `.tfvars` file contains live, unredacted Schema Registry/Kafka API keys and
secrets in plaintext once filled in. `.gitignore` already excludes `*.env`, `*.tfvars`,
`*.tfstate*`, and `.terraform/` - keep it that way in any repo bootstrapped from this template,
and never paste their contents into commits, PRs, issues, or external services.

## Architecture notes

* Each stage is a **fully standalone Terraform root** with its own `versions.tf`/`provider.tf`/
  `variables.tf`/`terraform.tfstate`. No Terraform workspaces, no shared or overwritten generated
  files.
* All connection metadata (cloud API key/secret, Schema Registry endpoint/keys, Kafka
  endpoint/keys) lives on the provider block, not on individual resources.
* A role binding's home is decided by its `crn_pattern`'s scope, not by which `--name-filter`
  produced it: anything targeting a specific environment/cluster belongs in that stage's own
  directory; only purely organization-scoped bindings belong in an org-wide root.
* This assumes RBAC, not Kafka ACLs - `tf_importer.sh accounts` deliberately doesn't export ACLs.

See [`CLAUDE.md`](CLAUDE.md) for the full set of conventions, gotchas, and known limitations
(API keys aren't imported/managed here, `crn_pattern` is reconstructed rather than read verbatim,
`prevent_destroy` guards every generated resource, etc.).
