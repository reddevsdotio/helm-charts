# Zamu Helm Chart

Deploys [Zamu](https://github.com/reddevsdotio/zamu), self-hosted project management for teams where AI coding
agents work next to people, on Kubernetes.

Zamu runs from one image (`ghcr.io/reddevsdotio/zamu`) in three roles, and the chart runs each one:

| Role      | Runs as                                                                                    |
| --------- | ------------------------------------------------------------------------------------------ |
| `web`     | Deployment and Service on port 3000: the web app, the REST API (`/api/v1`) and sign-in      |
| `worker`  | Deployment with no port: background jobs (pg-boss)                                         |
| `migrate` | Helm hook Job that applies database migrations before web and worker roll out              |

Postgres 18 is the only stateful service. Bring your own, or turn on the built-in one to try Zamu out.

## Prerequisites

- Kubernetes 1.27+
- Helm 3.8+ (Helm 4 works too)
- Postgres 18, unless you use the built-in one
- A default StorageClass, for the built-in Postgres

## Try it out

One command, with the built-in Postgres and generated secrets:

```bash
helm repo add reddevs https://charts.reddevs.io
helm repo update
helm install zamu reddevs/zamu --namespace zamu --create-namespace \
  --set publicUrl=http://localhost:3000 \
  --set postgres.enabled=true
kubectl --namespace zamu port-forward service/zamu 3000:3000
```

Open http://localhost:3000 and create the first account and workspace. `helm test zamu --namespace zamu`
checks that the web pods answer `/api/healthz`.

The built-in Postgres is one pod with no backups. Use an external database for anything you want to keep.

## Production

Create a Secret with the connection string and the two app secrets, for example by hand or with External
Secrets:

```bash
kubectl --namespace zamu create secret generic zamu-app \
  --from-literal=DATABASE_URL='postgres://zamu:password@db.example.com:5432/zamu?sslmode=require' \
  --from-literal=BETTER_AUTH_SECRET="$(openssl rand -base64 32)" \
  --from-literal=APP_ENCRYPTION_KEY="$(openssl rand -base64 32)"
```

Then install with a values file:

```yaml
# values.yaml
publicUrl: https://zamu.example.com
existingSecret:
  name: zamu-app
web:
  replicas: 2
ingress:
  enabled: true
  className: nginx
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt
  hosts:
    - host: zamu.example.com
  tls:
    - secretName: zamu-tls
      hosts:
        - zamu.example.com
```

```bash
helm install zamu reddevs/zamu --namespace zamu -f values.yaml
```

With the Gateway API, replace `ingress` with:

```yaml
gatewayApi:
  enabled: true
  httpRoute:
    hostnames:
      - zamu.example.com
    parentRefs:
      - name: my-gateway
        namespace: gateway-system
        sectionName: https
```

## Secrets

The web and worker containers read four secrets. Each comes from one of two places:

| Variable             | From `existingSecret.name`                            | From the chart's own Secret               |
| -------------------- | ----------------------------------------------------- | ----------------------------------------- |
| `DATABASE_URL`       | required (not read when `postgres.enabled`)           | `database.url`, or the built-in Postgres  |
| `BETTER_AUTH_SECRET` | required                                              | `secrets.betterAuthSecret`, or generated  |
| `APP_ENCRYPTION_KEY` | optional: without it git connections are disabled     | `secrets.encryptionKey`, or generated     |
| `OIDC_CLIENT_SECRET` | required when `oidc.enabled`                          | `secrets.oidcClientSecret`                |

`existingSecret.keys` renames the keys the chart reads from your Secret.

When the chart makes its own Secret, it generates `BETTER_AUTH_SECRET` and `APP_ENCRYPTION_KEY` on the first
install and reads them back on every upgrade. The Secret is kept when you uninstall, so a reinstall over the
same database still reads saved git tokens. **Back up `APP_ENCRYPTION_KEY` with the database**: without it,
git connection tokens and Backlog.md webhook secrets cannot be decrypted.

```bash
kubectl --namespace zamu get secret zamu -o jsonpath='{.data.APP_ENCRYPTION_KEY}' | base64 -d
```

Generation reads the live Secret with Helm's `lookup`, which only works with `helm install` and
`helm upgrade` against a cluster. Under `helm template` or Argo CD, set `secrets.*` or use `existingSecret`,
or the values change on every render.

## Migrations

Migrations run in a hook Job, `<release>-migrate`, with the same image as web and worker:

- External database: before install and before every upgrade, so new pods start on the new schema.
- Built-in Postgres: the database does not exist before a first install, so the Job runs after install
  (and before upgrades). It waits for Postgres to accept connections first. Web pods may answer with errors
  for the few seconds until it finishes.

Argo CD runs `pre-install,pre-upgrade` hooks as PreSync and `post-install` as PostSync. Use an external
database under Argo CD.

Only one migration may run at a time; the hook Job keeps it that way. Read the Upgrading notes in Zamu's
[CHANGELOG](https://github.com/reddevsdotio/zamu/blob/main/CHANGELOG.md) before you move to a new release.

## Single sign-on

```yaml
oidc:
  enabled: true
  issuer: https://auth.example.com/application/o/zamu/
  clientId: zamu
  providerName: Authentik
  signup: auto
  adminGroups: zamu-admins
secrets:
  oidcClientSecret: ...   # or OIDC_CLIENT_SECRET in existingSecret
passwordLogin: disabled   # SSO only; API keys keep working
```

Register `{publicUrl}/api/auth/oauth2/callback/oidc` as the callback URL with the provider. See
[Zamu's self-hosting guide](https://github.com/reddevsdotio/zamu/blob/main/docs/self-hosting.md) for each
setting.

## Health and scaling

- Readiness and startup probes call `/api/healthz`, which runs `SELECT 1` on the database. Liveness only
  checks the port, so a database outage takes web pods out of the Service without restarting them.
- Sessions live in Postgres, so web scales out. Sign-in rate limits are counted per web pod.
- pg-boss locks jobs in Postgres, so more than one worker is safe.
- A PodDisruptionBudget is created for web (and worker) when more than one pod runs.

## Security

Every pod meets the restricted Pod Security Standard: non-root, no privilege escalation, all capabilities
dropped, `RuntimeDefault` seccomp and a read-only root filesystem, with `/tmp` as an emptyDir. The image
runs as UID 1000. NetworkPolicies (on by default) limit traffic into the pods: web accepts
`networkPolicy.ingress` on its HTTP port, the worker accepts nothing, and the built-in Postgres accepts only
this release's pods. Egress is open: Zamu calls the database, the OIDC issuer and git hosts.

## Parameters

### Zamu

| Name                         | Description                                                                 | Value                       |
| ---------------------------- | --------------------------------------------------------------------------- | --------------------------- |
| `publicUrl`                  | Required. URL people open Zamu on (`PUBLIC_URL`)                            | `""`                        |
| `betterAuthUrl`              | URL the auth endpoints are served from (`BETTER_AUTH_URL`)                  | `publicUrl`                 |
| `timeZone`                   | IANA time zone for cycle ends and archiving (`APP_TIME_ZONE`)               | `UTC`                       |
| `passwordLogin`              | `enabled`, or `disabled` for SSO only (`PASSWORD_LOGIN`)                    | `enabled`                   |
| `workspaceCreation`          | `everyone` or `owners` (`WORKSPACE_CREATION`)                               | `everyone`                  |
| `trustedIpHeaders`           | Headers that carry the client IP (`TRUSTED_IP_HEADERS`)                     | `""` (x-forwarded-for)      |
| `git.allowPrivateHosts`      | Allow git hosts on private networks (`GIT_ALLOW_PRIVATE_HOSTS`)             | `false`                     |
| `git.httpHosts`              | Hosts reached over plain HTTP, for tests (`GIT_HTTP_HOSTS`)                 | `""`                        |
| `oidc.enabled`               | Turn on single sign-on                                                      | `false`                     |
| `oidc.issuer`                | Issuer URL (`OIDC_ISSUER`)                                                  | `""`                        |
| `oidc.clientId`              | Client ID (`OIDC_CLIENT_ID`)                                                | `""`                        |
| `oidc.providerName`          | Button label (`OIDC_PROVIDER_NAME`)                                         | `""` (SSO)                  |
| `oidc.scopes`                | Scopes (`OIDC_SCOPES`)                                                      | `""` (openid email profile) |
| `oidc.signup`                | `invite` or `auto` (`OIDC_SIGNUP`)                                          | `invite`                    |
| `oidc.adminGroups`           | Groups whose members are workspace admins (`OIDC_ADMIN_GROUPS`)             | `""`                        |
| `oidc.groupsClaim`           | Claim with the user's groups (`OIDC_GROUPS_CLAIM`)                          | `""` (groups)               |
| `oidc.workspace`             | Workspace that auto sign-up joins (`OIDC_WORKSPACE`)                        | `""`                        |
| `oidc.trustEmail`            | Treat the provider's email as verified (`OIDC_TRUST_EMAIL`)                 | `false`                     |
| `extraEnv`                   | Extra variables for web, worker and migrate                                 | `[]`                        |
| `extraEnvFrom`               | Extra `envFrom` sources for web, worker and migrate                         | `[]`                        |
| `extraVolumes`               | Extra volumes for web, worker and migrate pods                              | `[]`                        |
| `extraVolumeMounts`          | Where to mount them                                                         | `[]`                        |

### Database and secrets

| Name                               | Description                                                       | Value                |
| ---------------------------------- | ----------------------------------------------------------------- | -------------------- |
| `database.url`                     | External database connection string                               | `""`                 |
| `existingSecret.name`              | Secret you manage; the chart then creates and generates nothing   | `""`                 |
| `existingSecret.keys.databaseUrl`  | Key holding `DATABASE_URL`                                        | `DATABASE_URL`       |
| `existingSecret.keys.betterAuthSecret` | Key holding `BETTER_AUTH_SECRET`                              | `BETTER_AUTH_SECRET` |
| `existingSecret.keys.encryptionKey`    | Key holding `APP_ENCRYPTION_KEY`                              | `APP_ENCRYPTION_KEY` |
| `existingSecret.keys.oidcClientSecret` | Key holding `OIDC_CLIENT_SECRET`                              | `OIDC_CLIENT_SECRET` |
| `secrets.betterAuthSecret`         | At least 32 characters; empty: generated                          | `""`                 |
| `secrets.encryptionKey`            | 32 random bytes, base64; empty: generated                         | `""`                 |
| `secrets.oidcClientSecret`         | OIDC client secret                                                | `""`                 |

### Image and pods

| Name                  | Description                                                     | Value                       |
| --------------------- | --------------------------------------------------------------- | --------------------------- |
| `image.repository`    | Image repository                                                | `ghcr.io/reddevsdotio/zamu` |
| `image.tag`           | Image tag                                                       | `""` (the chart's appVersion) |
| `image.pullPolicy`    | Pull policy                                                     | `IfNotPresent`              |
| `imagePullSecrets`    | Pull secrets                                                    | `[]`                        |
| `serviceAccount.*`    | `create`, `name`, `annotations`                                 | created, no token mounted   |
| `podSecurityContext`  | Pod security for web, worker, migrate and test pods             | restricted, UID 1000        |
| `securityContext`     | Container security for the same                                 | restricted, read-only root  |

### Web

| Name                              | Description                                             | Value                       |
| --------------------------------- | ------------------------------------------------------- | --------------------------- |
| `web.replicas`                    | Pods, when autoscaling is off                           | `1`                         |
| `web.resources`                   | Requests and limits                                     | 50m / 384Mi, limit 512Mi    |
| `web.service.type`                | Service type                                            | `ClusterIP`                 |
| `web.service.port`                | Service port                                            | `3000`                      |
| `web.startupProbe`, `web.readinessProbe` | HTTP checks on `/api/healthz`                    | see `values.yaml`           |
| `web.livenessProbe`               | TCP check on the port                                   | see `values.yaml`           |
| `web.autoscaling.*`               | HorizontalPodAutoscaler (`enabled`, min, max, targets)  | off, 2 to 4, memory 80%     |
| `web.podDisruptionBudget.*`       | PDB when more than one pod runs                         | on, `maxUnavailable: 1`     |
| `web.strategy`                    | Deployment strategy                                     | RollingUpdate, surge 1      |
| `web.affinity`                    | Affinity; empty: Linux nodes, pods spread over nodes    | `{}`                        |
| `web.podAnnotations`, `web.podLabels`, `web.nodeSelector`, `web.tolerations`, `web.topologySpreadConstraints`, `web.priorityClassName`, `web.terminationGracePeriodSeconds` | Pod settings | |

### Worker and migrate

| Name                            | Description                                    | Value                     |
| ------------------------------- | ---------------------------------------------- | ------------------------- |
| `worker.replicas`               | Pods                                           | `1`                       |
| `worker.resources`              | Requests and limits                            | 20m / 384Mi, limit 512Mi  |
| `worker.podDisruptionBudget.*`  | PDB when more than one pod runs                | on, `maxUnavailable: 1`   |
| `worker.strategy`               | Deployment strategy                            | RollingUpdate             |
| `worker.affinity`, `worker.nodeSelector`, `worker.tolerations`, ... | Pod settings |              |
| `migrate.backoffLimit`          | Retries before the hook fails                  | `3`                       |
| `migrate.activeDeadlineSeconds` | Time limit for the Job                         | `600`                     |
| `migrate.resources`             | Requests and limits                            | 50m / 256Mi, limit 512Mi  |

### Built-in Postgres

| Name                              | Description                                                   | Value          |
| --------------------------------- | ------------------------------------------------------------- | -------------- |
| `postgres.enabled`                | Run Postgres in the release, for trying Zamu out              | `false`        |
| `postgres.image.repository`, `.tag` | Image                                                       | `postgres:18-alpine` |
| `postgres.database`, `.username`  | Database and user                                             | `zamu`, `zamu` |
| `postgres.password`               | Letters and digits; empty: generated and kept                 | `""`           |
| `postgres.persistence.size`       | Volume size                                                   | `8Gi`          |
| `postgres.persistence.storageClass` | StorageClass; empty: default, `-`: none                     | `""`           |
| `postgres.resources`              | Requests and limits                                           | 50m / 256Mi, limit 1Gi |

### Routing, network and tests

| Name                          | Description                                                        | Value   |
| ----------------------------- | ------------------------------------------------------------------ | ------- |
| `ingress.enabled`             | Create an Ingress                                                  | `false` |
| `ingress.className`, `.annotations`, `.hosts`, `.tls` | Ingress settings; paths default to `/`     |         |
| `gatewayApi.enabled`          | Create an HTTPRoute                                                | `false` |
| `gatewayApi.httpRoute.*`      | `hostnames`, `parentRefs` (required), `rules`, `annotations`       |         |
| `networkPolicy.enabled`       | Limit traffic into the pods                                        | `true`  |
| `networkPolicy.ingress`       | Sources allowed to reach web                                       | all pods in all namespaces |
| `tests.enabled`               | `helm test` pod that calls `/api/healthz`                          | `true`  |

`values.schema.json` rejects unknown keys and wrong types, and the chart refuses to render without
`publicUrl` or a database.

## Uninstalling

```bash
helm uninstall zamu --namespace zamu
```

The chart's Secret, the built-in Postgres password and its volume are kept. Delete them by hand to start
over:

```bash
kubectl --namespace zamu delete secret zamu zamu-postgres
kubectl --namespace zamu delete pvc data-zamu-postgres-0
```
