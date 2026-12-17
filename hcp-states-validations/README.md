# refresh_only_all_workspaces.sh
 
Starts a **speculative, refresh-only plan** on every workspace in an HCP Terraform organization (the API equivalent of `terraform plan -refresh-only`) and prints a summary showing which workspaces have drift between state and real infrastructure.
 
Intended use: post-incident or post-outage state validation.
 
## What it does
 
1. Lists all workspaces in the org (optionally filtered by name).
2. Submits a run per workspace with `refresh-only: true` and `plan-only: true`.
3. Waits for each batch to finish and prints one result line per workspace.
 
It is **read-only**: nothing is applied, state is not modified, and workspaces are not locked.
 
## Requirements
 
- `bash`, `curl`, `jq`
- An HCP Terraform / Terraform Enterprise API token (user, team or org) with **plan** permission on the target workspaces
 
## Usage
 
```bash
export TFC_TOKEN=<token>
chmod +x refresh_only_all_workspaces.sh
./refresh_only_all_workspaces.sh <org-name> [name-pattern]
```
 
Examples:
 
```bash
# All workspaces in the org
./refresh_only_all_workspaces.sh acme-corp
 
# Workspaces starting with "prod-"
./refresh_only_all_workspaces.sh acme-corp 'prod-*'

# Workspaces ending with "-network"
./refresh_only_all_workspaces.sh acme-corp '*-network'

# Workspaces containing "aws" (no wildcard = "contains")
./refresh_only_all_workspaces.sh acme-corp aws
 
# Self-hosted Terraform Enterprise, 5 runs at a time
HOST=tfe.example.com BATCH=5 ./refresh_only_all_workspaces.sh acme-corp
```
 
## Name pattern

The optional second argument is a shell glob matched against the full workspace name (case-sensitive). The script fetches all workspaces and filters locally.

| Pattern        | Matches                                         |
|----------------|-------------------------------------------------|
| `'prod-*'`     | names starting with `prod-`                     |
| `'*-network'`  | names ending with `-network`                    |
| `'*aws*'`      | names containing `aws`                          |
| `'app-?-prod'` | `?` is exactly one character (`app-1-prod`)     |
| `'prod-[ab]*'` | character classes (`prod-api`, `prod-bdb`)      |
| `aws`          | no wildcard characters: treated as `*aws*`      |

**Always quote the pattern**, otherwise your shell may expand `*` against files in the current directory. The script prints `Matched N of M workspaces` before submitting anything, so you can check the pattern first.

## Options (environment variables)
 
| Variable    | Default            | Description                                           |
|-------------|--------------------|-------------------------------------------------------|
| `TFC_TOKEN` | (required)         | API token                                             |
| `HOST`      | `app.terraform.io` | Hostname, for Terraform Enterprise                    |
| `BATCH`     | `10`               | Runs submitted at once, to respect run concurrency    |
 
## Output
 
```
WORKSPACE                                STATUS                 DRIFT        RUN_URL
prod-network                             planned_and_finished   none         https://app.terraform.io/app/acme-corp/runs/run-abc123
prod-database                            planned                DRIFT        https://app.terraform.io/app/acme-corp/runs/run-def456
prod-app                                 errored                ERRORED      https://app.terraform.io/app/acme-corp/runs/run-ghi789
```
 
| DRIFT value | Meaning                                                                                     |
|-------------|---------------------------------------------------------------------------------------------|
| `none`      | State matches real infrastructure.                                                          |
| `DRIFT`     | Refresh found differences. Open the run link to review them.                                |
| `ERRORED`   | The plan failed (credentials, missing configuration version, provider error, etc.). Investigate. |
 
`SUBMIT FAILED: <workspace>` is printed to stderr if a run couldn't be created, for example when a run is already in progress or the workspace is locked. Check those by hand.
 
## Caveats
 
- Uses each workspace's **latest configuration version**. For VCS workspaces that is the last ingested commit, not the branch head. Workspaces with no configuration version will show `ERRORED`.
- Workspaces relying on dynamic credentials or variable sets may fail if those are broken, which is useful information in itself.
- Speculative runs count against the org's run concurrency, so tune `BATCH` for large orgs.
- This script reports drift only. To reconcile, apply a refresh-only run from the UI/CLI, or use `terraform import` for resources that exist in the cloud but not in state.
- Test on a small subset (use the name filter) before running org-wide.
 14