# terraform/_template

Not a live stage - a scaffold for bootstrapping each new standalone Terraform root in this
project. `tf_importer.sh`/`create_tfvars.sh` never touch this directory; copy it to start a new
one.

See [`../README.md`](../README.md) for the file layout, generic workflow, and known
limitations shared by every stage root once you have more than one - this README only covers
the one-time bootstrap.

## Bootstrap a new stage

Replace `<stage>` below with the new directory/env name (e.g. `fat`, `prod`, `dev`, `staging`)
throughout.

1. **Copy this directory** to the new stage root:

   ```bash
   cp -r terraform/_template terraform/<stage>
   ```

2. **If `<stage>` has no Schema Registry/Kafka cluster of its own** (org-wide scope only - just
   a couple of resources whose `crn_pattern` has no `environment=`/`cloud-cluster=`/
   `schema-registry=` component), trim `terraform/<stage>/provider.tf` and `variables.tf` down
   to just `cloud_api_key`/`cloud_api_secret` - see the comments already in this directory's
   `provider.tf`/`variables.tf` for exactly what to delete. Otherwise leave both files as-is;
   `versions.tf` and `import.sh` never need edits either way.

3. **Create `scripts/<stage>.env`** from the template:

   ```bash
   cp scripts/template.env.example scripts/<stage>.env
   ```

   Fill in the real cluster IDs/endpoints/keys (see comments in that file for what each
   variable feeds). This file will contain live credentials once filled in - treat it as a
   secret per the root `CLAUDE.md`.

4. **Write `terraform/<stage>/README.md`** - once you have a first real stage, copy its README
   for the next one and swap in the new cluster IDs and `.env` filename. For the very first
   stage, use this file's structure as a starting point.

5. **Run the generic workflow** from [`../README.md`](../README.md):

   ```bash
   cd terraform/<stage>
   source ../../scripts/<stage>.env
   ../../scripts/tf_importer.sh schema   --out-dir .   # skip if org-scoped, no SR cluster
   ../../scripts/tf_importer.sh accounts --out-dir .
   ../../scripts/create_tfvars.sh <stage> ./
   terraform init
   ./import.sh
   terraform plan  -var-file=<stage>.tfvars
   terraform apply -var-file=<stage>.tfvars
   ```

   `create_tfvars.sh` accepts any stage name - it only special-cases the literal name `org`
   (cloud_api_key/secret only, no schema_registry_*/kafka_* fields); every other name gets the
   full variable set.

6. **Add `<stage>` to [`../README.md`](../README.md)'s Layout list** once the root is live, so
   it's documented alongside every other stage.

## Known pitfalls specific to bootstrapping

- A brand-new stage starts with **empty Terraform state** - `./import.sh` must run before
  `terraform plan` shows a clean diff, otherwise every resource looks like a fresh create.
- `tf_importer.sh accounts`' `crn_pattern` reconstruction and the `prevent_destroy` lifecycle
  guard on every `confluent_schema` resource apply here too - see
  [`../README.md`](../README.md#known-limitations-every-stage-root).
- `cloud_api_key`/`cloud_api_secret` is org-wide IAM, not per-cluster - reuse the same key
  already used by other stages rather than minting a new one, unless the new stage is meant to
  be isolated under a different key on purpose.
