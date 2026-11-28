{{/*
Names, labels and the pieces shared by the web, worker, migrate and test pods.
*/}}

{{- define "zamu.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Fully qualified app name, truncated at 63 characters (DNS names). A release name that already contains
the chart name is used as is.
*/}}
{{- define "zamu.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "zamu.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "zamu.postgres.fullname" -}}
{{- printf "%s-postgres" (include "zamu.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Selector labels: stable across chart versions (Deployment selectors are immutable). Takes a dict with
ctx (the root context), component and tier.
*/}}
{{- define "zamu.selectorLabels" -}}
app: {{ include "zamu.name" .ctx }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/name: {{ include "zamu.name" .ctx }}
component: {{ .component }}
tier: {{ .tier }}
{{- end }}

{{/*
Full label set for metadata and pod templates: the selector labels plus the version-bearing ones, in
alphabetical order (kube-linter sorted-keys).
*/}}
{{- define "zamu.labels" -}}
app: {{ include "zamu.name" .ctx }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/managed-by: {{ .ctx.Release.Service }}
app.kubernetes.io/name: {{ include "zamu.name" .ctx }}
app.kubernetes.io/part-of: zamu
{{- if .ctx.Chart.AppVersion }}
app.kubernetes.io/version: {{ .ctx.Chart.AppVersion | quote }}
{{- end }}
component: {{ .component }}
helm.sh/chart: {{ include "zamu.chart" .ctx }}
tier: {{ .tier }}
{{- end }}

{{/*
Labels every pod of this release carries, used by the built-in Postgres NetworkPolicy.
*/}}
{{- define "zamu.releaseSelector" -}}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/name: {{ include "zamu.name" . }}
{{- end }}

{{- define "zamu.image" -}}
{{- printf "%s:%s" .Values.image.repository (.Values.image.tag | default .Chart.AppVersion) }}
{{- end }}

{{- define "zamu.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "zamu.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Refuses settings that cannot work, with a message naming the value to set. Called from the ConfigMap,
which every install renders.
*/}}
{{- define "zamu.validate" -}}
{{- $_ := required "publicUrl is required: the URL people open Zamu on, e.g. --set publicUrl=https://zamu.example.com" .Values.publicUrl }}
{{- if not (regexMatch "^https?://" .Values.publicUrl) }}
{{- fail (printf "publicUrl must start with http:// or https://, got %q" .Values.publicUrl) }}
{{- end }}
{{- if and (not .Values.postgres.enabled) (not .Values.existingSecret.name) (not .Values.database.url) }}
{{- fail "no database: set database.url, existingSecret.name (a Secret with DATABASE_URL) or postgres.enabled=true" }}
{{- end }}
{{- if not (has .Values.passwordLogin (list "enabled" "disabled")) }}
{{- fail (printf "passwordLogin must be enabled or disabled, got %q" .Values.passwordLogin) }}
{{- end }}
{{- if and (eq .Values.passwordLogin "disabled") (not .Values.oidc.enabled) }}
{{- fail "passwordLogin=disabled needs oidc.enabled=true: nobody could sign in" }}
{{- end }}
{{- if .Values.oidc.enabled }}
{{- $_ := required "oidc.issuer is required when oidc.enabled is true" .Values.oidc.issuer }}
{{- $_ := required "oidc.clientId is required when oidc.enabled is true" .Values.oidc.clientId }}
{{- if and (not .Values.existingSecret.name) (not .Values.secrets.oidcClientSecret) }}
{{- fail "oidc.enabled needs a client secret: set secrets.oidcClientSecret or existingSecret.name" }}
{{- end }}
{{- end }}
{{- if and .Values.postgres.enabled (not (regexMatch "^[A-Za-z0-9]*$" (toString .Values.postgres.password))) }}
{{- fail "postgres.password may only contain letters and digits: it goes into DATABASE_URL as is" }}
{{- end }}
{{- end }}

{{/*
DATABASE_URL for a container. Takes a dict with ctx and migrate (true for the hook Job, which runs before
the chart's own Secret exists on a first install).
*/}}
{{- define "zamu.databaseEnv" -}}
{{- $ctx := .ctx }}
{{- if $ctx.Values.postgres.enabled }}
- name: ZAMU_POSTGRES_PASSWORD
  valueFrom:
    secretKeyRef:
      key: password
      name: {{ include "zamu.postgres.fullname" $ctx }}
- name: DATABASE_URL
  value: {{ printf "postgres://%s:$(ZAMU_POSTGRES_PASSWORD)@%s:5432/%s" $ctx.Values.postgres.username (include "zamu.postgres.fullname" $ctx) $ctx.Values.postgres.database | quote }}
{{- else if $ctx.Values.existingSecret.name }}
- name: DATABASE_URL
  valueFrom:
    secretKeyRef:
      key: {{ $ctx.Values.existingSecret.keys.databaseUrl }}
      name: {{ $ctx.Values.existingSecret.name }}
{{- else }}
- name: DATABASE_URL
  valueFrom:
    secretKeyRef:
      key: DATABASE_URL
      name: {{ if .migrate }}{{ include "zamu.fullname" $ctx }}-migrate{{ else }}{{ include "zamu.fullname" $ctx }}{{ end }}
{{- end }}
{{- end }}

{{/*
Secrets for the web and worker containers.
*/}}
{{- define "zamu.secretEnv" -}}
{{- $name := .Values.existingSecret.name | default (include "zamu.fullname" .) }}
{{- $keys := .Values.existingSecret.keys }}
{{- $own := not .Values.existingSecret.name }}
- name: BETTER_AUTH_SECRET
  valueFrom:
    secretKeyRef:
      key: {{ ternary "BETTER_AUTH_SECRET" $keys.betterAuthSecret $own }}
      name: {{ $name }}
- name: APP_ENCRYPTION_KEY
  valueFrom:
    secretKeyRef:
      key: {{ ternary "APP_ENCRYPTION_KEY" $keys.encryptionKey $own }}
      name: {{ $name }}
      optional: {{ not $own }}
{{- if .Values.oidc.enabled }}
- name: OIDC_CLIENT_SECRET
  valueFrom:
    secretKeyRef:
      key: {{ ternary "OIDC_CLIENT_SECRET" $keys.oidcClientSecret $own }}
      name: {{ $name }}
{{- end }}
{{- end }}

{{/*
Affinity: the values block when set, else Linux nodes and, when spread is true, a preference for
spreading the component's pods over nodes. Takes a dict with ctx, affinity, component, tier and spread.
*/}}
{{- define "zamu.affinity" -}}
{{- if .affinity }}
{{- toYaml .affinity }}
{{- else }}
nodeAffinity:
  requiredDuringSchedulingIgnoredDuringExecution:
    nodeSelectorTerms:
      - matchExpressions:
          - key: kubernetes.io/os
            operator: In
            values:
              - linux
{{- if .spread }}
podAntiAffinity:
  preferredDuringSchedulingIgnoredDuringExecution:
    - podAffinityTerm:
        labelSelector:
          matchLabels:
            {{- include "zamu.selectorLabels" . | nindent 12 }}
        topologyKey: kubernetes.io/hostname
      weight: 100
{{- end }}
{{- end }}
{{- end }}

{{/*
Volumes and mounts every Zamu container gets: /tmp as an emptyDir (the root filesystem is read-only),
plus extraVolumes and extraVolumeMounts.
*/}}
{{- define "zamu.volumes" -}}
- emptyDir: {}
  name: tmp
{{- with .Values.extraVolumes }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{- define "zamu.volumeMounts" -}}
- mountPath: /tmp
  name: tmp
{{- with .Values.extraVolumeMounts }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{/*
Restart pods when the settings or the secrets set in values change. Generated secrets are left out: they
never change after the first install, and hashing a fresh render would differ from the stored one.
*/}}
{{- define "zamu.checksums" -}}
checksum/config: {{ include (print .Template.BasePath "/secret/configmap.yaml") . | sha256sum }}
{{- if not .Values.existingSecret.name }}
checksum/secret: {{ dict "secrets" .Values.secrets "database" .Values.database "postgres" .Values.postgres.password | toJson | sha256sum }}
{{- end }}
{{- end }}
