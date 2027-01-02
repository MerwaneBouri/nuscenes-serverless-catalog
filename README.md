# nuScenes Serverless Metadata Catalog

Event-driven serverless pipeline on AWS to ingest, flatten, and query metadata from the **nuScenes `v1.0-mini`** autonomous driving dataset — including secure thumbnail previews (`CAM_FRONT`) via S3 presigned URLs, without loading multi-GB sensor blobs into Lambda.

## Why this project

nuScenes stores its metadata as normalized JSON tables linked by UUID tokens (`scene.json`, `log.json`, `sample.json`, `sample_data.json`, etc.). This project turns those relational JSON files into a queryable NoSQL catalog with a lightweight static viewer using a minimal, cost-effective AWS stack provisioned with Terraform.

## Architecture

```mermaid
flowchart LR
    subgraph Ingest["Ingestion & Backfill (asynchrone)"]
        SRC["Source / Makefile<br/>(AWS CLI)"]
        S3[("Amazon S3<br/>v1.0-mini/*.json<br/>media/v1.0-mini/samples/CAM_FRONT/*")]
        LI["Lambda: ingest<br/>(IAM: GetObject + UpdateItem/PutItem)"]
        SRC -->|"s3 sync"| S3
        S3 -->|S3 Event / Invoke| LI
    end

    subgraph Storage["Base de données"]
        DDB[("DynamoDB<br/>PK/SK + GSI1<br/>first_cam_front_key")]
    end

    subgraph Read["Lecture (synchrone)"]
        C["Client / viewer/index.html"]
        API["API Gateway<br/>(HTTP API - $default)"]
        LQ["Lambda: query<br/>(IAM: Query + s3:GetObject presign)"]

        C -->|"GET /scenes"| API
        API --> LQ
        C -.->|"GET presigned URL (5 min)"| S3
    end

    LI -->|"BatchWriteItem / UpdateItem"| DDB
    LQ -->|"Query"| DDB
```

> *Note : L'API HTTP est publique temporairement pour la validation ; les images restent privées dans S3 et sont exposées uniquement via des URLs présignées temporaires (`ExpiresIn=300`).*

- **Storage:** Amazon S3 (JSON metadata + `samples/CAM_FRONT/` images only; `sweeps/` excluded)
- **Compute:** AWS Lambda (Python 3.12)
- **Database:** Amazon DynamoDB (on-demand capacity)
- **API:** Amazon API Gateway HTTP API (`$default`)
- **Frontend:** Lightweight static viewer (`viewer/index.html`) reading `viewer/config.json` (gitignored)
- **IaC:** Terraform (remote S3 state in `eu-north-1`)

## Thumbnail Previews (`CAM_FRONT`)

1. **Backfill (`ingest` Lambda):** Invoked with `{"action": "backfill_cam_front"}`. Reads `v1.0-mini/scene.json` and `media/v1.0-mini/sample_data.json`, filters keyframes under `samples/CAM_FRONT/` (since `sample_data.json` lacks a direct `channel` field), and writes the permanent S3 key (`first_cam_front_key`) to each `SCENE#<token>` / `META` item in DynamoDB.
2. **Presigning (`query` Lambda):** Reads `first_cam_front_key` on each `GET /scenes` request and generates a short-lived presigned URL (`ExpiresIn=300`, 5 minutes) using the global `s3_client` and `MEDIA_BUCKET` environment variable.
3. **Viewer (`viewer/index.html`):** Fetches `./config.json` for `apiBaseUrl`, calls `GET /scenes`, and renders each `<img>` directly from S3.

> *Note:* `first_sample_token` corresponds to the opening frame ($t = 0\text{ s}$) of a scene, whereas `description` summarizes the full ~20s clip across all cameras. A thumbnail may therefore look calm compared to the scene description.
![nuScenes Catalog Viewer with CAM_FRONT thumbnails](docs/viewer-preview.png)
## Access Patterns

Designed query-first before defining DynamoDB keys:

| ID | Access Pattern | Example | Phase |
| :--- | :--- | :--- | :--- |
| AP1 | Get a scene by token | `scene-0061` | V0 |
| AP2 | List all scenes (paginated + `CAM_FRONT` preview) | All scenes | V0 |
| AP3 | Filter scenes by location | `boston-seaport` | V0 |
| AP4 | Get samples for a scene | `scene-0061` | V1 |
| AP5 | Find scenes containing a category | `human.pedestrian` | V1 |

## Repository Structure

```text
.
├── infra/              # Terraform configuration (remote state, API, Lambdas, IAM)
├── lambdas/
│   ├── ingest/         # S3 -> DynamoDB ingestion & CAM_FRONT backfill handler
│   └── query/          # API read handler & S3 presigned URL generation
├── viewer/             # Static catalog viewer (config.json is gitignored)
├── Makefile            # Automation: check-env, up, viewer-config, sync, backfill, smoke
└── samples/            # Lightweight JSON samples (no raw dataset blobs)
```

## Quickstart (`Makefile`)

The `Makefile` automates AWS credential checks, Terraform apply, viewer configuration, S3 sync, backfill, and smoke tests.

```bash
# Run everything: check AWS auth -> terraform apply -> generate viewer/config.json -> sync S3 -> backfill -> smoke test
make all
```

Or run individual targets:

```bash
make check-env      # Verify AWS credentials via sts get-caller-identity
make up             # Run terraform apply and generate viewer/config.json
make viewer-config  # Write api_base_url from Terraform output to viewer/config.json
make sync           # Sync ./v1.0-mini/ to S3 (excludes sweeps/*)
make backfill       # Invoke ingest Lambda with {"action":"backfill_cam_front"}
make smoke          # Call GET /scenes?limit=2 on the deployed API
```

> Make sure `viewer/config.json`, `*.zip`, and `.terraform/` are listed in `.gitignore` so generated API URLs and local artifacts are never committed.

## Infrastructure Hygiene & Terraform State

Terraform state is stored remotely in an Amazon S3 bucket (`eu-north-1`) with versioning, encryption, public-access blocking, and native lockfile state locking (`use_lockfile = true`) enabled, avoiding local state drift and concurrent `apply` collisions.

- Lambdas use `source_code_hash` in Terraform to ensure code updates are always re-packaged and deployed.
- `query` Lambda uses least-privilege IAM with `s3:GetObject` scoped to `media/v1.0-mini/*`.

### Bootstrap & Verification Commands

```bash
REGION="eu-north-1"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
STATE_BUCKET="nuscenes-tfstate-${ACCOUNT_ID}-${REGION}"

# Verify versioning, encryption, and public access block
aws s3api get-bucket-versioning --bucket "$STATE_BUCKET"
aws s3api get-bucket-encryption --bucket "$STATE_BUCKET"
aws s3api get-public-access-block --bucket "$STATE_BUCKET"

# Migrate / re-initialize remote backend and verify state
terraform -chdir=infra init -migrate-state -reconfigure
terraform -chdir=infra state list
aws s3 ls "s3://${STATE_BUCKET}/nuscenes-catalog/"
```

### API Throttling & Known Limits

- HTTP API `$default` stage configured with `throttling_rate_limit = 10` and `throttling_burst_limit = 20` (`429` observed during burst testing).
- Note: `503` responses were also observed during a high-parallelism burst test (`-P25`); Lambda concurrency/load tuning is out of scope for V0 hygiene and left uninvestigated for now.
- Presigned URLs expire after `300` seconds; reloading the viewer triggers `query` again to refresh links.

## Status

- **V0:** Repo setup, access patterns, DynamoDB key schema, `scene.json` ingestion (`S3 -> Lambda -> DynamoDB`), `CAM_FRONT` backfill, presigned thumbnail previews, static viewer, and `Makefile` workflow.
- **V1 (in progress):** `log.json` enrichment (`location`), sample/category queries, and optional mid-scene keyframe selection.