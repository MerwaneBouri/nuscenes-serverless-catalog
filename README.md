# nuScenes Serverless Metadata Catalog

Event-driven serverless pipeline on AWS to ingest, flatten, and query metadata from the **nuScenes `v1.0-mini`** autonomous driving dataset — without loading multi-GB sensor blobs into Lambda.

## Why this project

nuScenes stores its metadata as normalized JSON tables linked by UUID tokens (`scene.json`, `log.json`, `sample.json`, etc.). This project turns those relational JSON files into a queryable NoSQL catalog using a minimal, cost-effective AWS stack provisioned with Terraform.

## Architecture

```mermaid
flowchart LR
    subgraph Ingest["Ingestion (asynchrone)"]
        SRC["Source / Pipeline<br/>(CLI, script ou CI)"]
        S3[("Amazon S3<br/>scene.json / log.json")]
        LI["Lambda: ingest<br/>(IAM: GetObject + PutItem)"]
        SRC -->|"PutObject"| S3
        S3 -->|S3 Event| LI
    end

    subgraph Storage["Base de données"]
        DDB[("DynamoDB<br/>PK/SK + GSI1")]
    end

    subgraph Read["Lecture (synchrone)"]
        C["Client / curl"]
        API["API Gateway<br/>(HTTP API - $default)"]
        LQ["Lambda: query<br/>(IAM: Query GSI1)"]
        LG["Lambda: get_scene<br/>(IAM: GetItem)"]

        C -->|"GET /logs/{log_token}/scenes"| API
        C -->|"GET /scenes/{token}"| API
        API --> LQ
        API --> LG
    end

    LI -->|"BatchWriteItem"| DDB
    LQ -->|"Query (GSI1)"| DDB
    LG -->|"GetItem (PK/SK)"| DDB
```

> *Note : L'API HTTP est publique temporairement pour la validation V1 ; l'état Terraform est stocké localement.*
- **Storage:** Amazon S3 (metadata JSON only, no camera/LiDAR blobs)
- **Compute:** AWS Lambda (Python)
- **Database:** Amazon DynamoDB (on-demand capacity)
- **API (V1):** Amazon API Gateway HTTP API
- **IaC:** Terraform

## Access Patterns

Designed query-first before defining DynamoDB keys:

| ID | Access Pattern | Example | Phase |
| :--- | :--- | :--- | :--- |
| AP1 | Get a scene by token | `scene-0061` | V0 |
| AP2 | List all scenes (paginated) | All scenes | V0 |
| AP3 | Filter scenes by location | `boston-seaport` | V0 |
| AP4 | Get samples for a scene | `scene-0061` | V1 |
| AP5 | Find scenes containing a category | `human.pedestrian` | V1 |

## Repository Structure

```text
.
├── infra/            # Terraform configuration
├── lambdas/
│   └── ingest/       # S3 -> DynamoDB ingestion handler
└── samples/          # Lightweight JSON sample (no raw dataset blobs)
```

## Status

- **V0:** Repo setup, access patterns, DynamoDB key schema, and minimal `scene.json` ingestion (`S3 -> Lambda -> DynamoDB`).
- **V1 (in progress):** API Gateway read endpoints, `log.json` enrichment (`location`), and sample/category queries.