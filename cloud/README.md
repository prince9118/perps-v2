# Free Cloud Run deploy for the perps demo

This demo is **not static**. The trading UI needs the Express API, WebSocket server, matching engine, workers, Postgres, and Redis. It cannot move to the portfolio's free Vercel project as a static site.

The old VM ran those as separate containers. Cloud Run runs one container and sends traffic to `PORT`, so `Dockerfile.cloud` packs the whole stack behind Caddy.

Interview use only. Keep it on the Cloud Run always-free tier:

- Region: `us-central1` (also free-tier: `us-east1`, `us-west1`)
- Minimum instances: `0` (scale to zero)
- Maximum instances: `1` (the engine must stay a singleton)
- Request-based billing, not always-on CPU
- Memory: start at `1Gi`. Drop to `512Mi` only if the container stays healthy

While a browser holds the WebSocket open, Cloud Run treats the instance as active and CPU stays allocated. After the last viewer leaves, the instance can scale to zero. The in-container database then resets. That is acceptable for an interview demo: use guest login again.

Do **not** set minimum instances to 1, and do **not** turn on instance-based billing / CPU always allocated. Those settings bill outside the free tier.

## What costs money

These stay free only inside the monthly Cloud Run free tier and with scale-to-zero:

- Cloud Run CPU, memory, and requests
- Artifact Registry storage above 0.5 GB
- Cloud SQL, Memorystore Redis, a minimum instance, or always-allocated CPU

Leave `DATABASE_URL` and `REDIS_HOST` unset so Postgres and Redis stay inside the free Cloud Run container. Managed Postgres or Redis would add cost.

A GCP project with **billing enabled** is required even when usage stays inside the free tier.

## Build

```bash
docker build -f Dockerfile.cloud -t perps-demo .
```

Required runtime env:

- `JWT_SECRET` — at least 32 random characters

## Deploy steps for Prince

Provide either an interactive `gcloud` login or a service-account key with permission to enable APIs, push to Artifact Registry, and deploy Cloud Run.

```bash
gcloud auth login
gcloud config set project PROJECT_ID
gcloud services enable run.googleapis.com artifactregistry.googleapis.com cloudbuild.googleapis.com

gcloud artifacts repositories create perps --repository-format=docker --location=us-central1
gcloud auth configure-docker us-central1-docker.pkg.dev

docker build -f Dockerfile.cloud -t us-central1-docker.pkg.dev/PROJECT_ID/perps/demo:latest .
docker push us-central1-docker.pkg.dev/PROJECT_ID/perps/demo:latest

gcloud run deploy perps-demo \
  --image us-central1-docker.pkg.dev/PROJECT_ID/perps/demo:latest \
  --region us-central1 \
  --cpu 1 --memory 1Gi \
  --min-instances 0 --max-instances 1 \
  --cpu-throttling \
  --timeout 3600 \
  --concurrency 80 \
  --allow-unauthenticated \
  --set-env-vars JWT_SECRET=REPLACE_WITH_32_PLUS_RANDOM_CHARS
```

Then map `perps.princechaudhary.xyz` on the Cloud Run service.

## Cloudflare DNS

`perps.princechaudhary.xyz` still points at the dead VM `20.52.155.188`.

| Type | Name | Value |
| --- | --- | --- |
| CNAME | `perps` | the hostname Cloud Run shows for the domain mapping |

Delete the old `A` record for `perps`. Use DNS-only until the Cloud Run certificate is issued.
