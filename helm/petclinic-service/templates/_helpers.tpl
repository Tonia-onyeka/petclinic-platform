{{/*
Shared helpers for the petclinic-service chart (PETPLAT-107).
Spec: docs/technical-spec.md#standard-labels-all-resources
*/}}

{{/*
Chart name. Used for the helm.sh/chart label and as the fallback for "name".
*/}}
{{- define "petclinic-service.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Resource name, and the service's identity. Pods reach each other by Service name
(config-server, customers-service, ...), so this must equal the service name.
Set fullnameOverride in helm-values/{service}.yaml. It is deliberately NOT derived from
the release name first: ArgoCD names releases "{service}-{env}", which would break DNS.
Kubernetes names are limited to 63 characters.
*/}}
{{- define "petclinic-service.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}

{{/*
Chart name and version, for the helm.sh/chart label.
*/}}
{{- define "petclinic-service.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Effective values for this service: .Values with serviceOverrides.<fullname> deep-merged over it.
Returns YAML. Templates use it as:
  {{- $v := include "petclinic-service.values" . | fromYaml }}
and then read $v.replicaCount, $v.autoscaling.enabled and so on, instead of .Values.
Only keys present in the override change; nothing else is touched. Lists are replaced whole.
*/}}
{{- define "petclinic-service.values" -}}
{{- $override := get (default dict .Values.serviceOverrides) (include "petclinic-service.fullname" .) | default dict }}
{{- mergeOverwrite (deepCopy .Values) (deepCopy $override) | toYaml }}
{{- end }}

{{/*
Selector labels. Immutable on a Deployment, so keep this set small and stable.
app.kubernetes.io/name is the service name, as in the existing k8s/base manifests.
*/}}
{{- define "petclinic-service.selectorLabels" -}}
app.kubernetes.io/name: {{ include "petclinic-service.fullname" . }}
{{- end }}

{{/*
Standard labels, applied to every resource and to the pod template.
managed-by is .Release.Service, which is "Helm" under helm and ArgoCD.
component is one of: server, service, gateway, admin.
*/}}
{{- define "petclinic-service.labels" -}}
{{- $v := include "petclinic-service.values" . | fromYaml -}}
{{ include "petclinic-service.selectorLabels" . }}
app.kubernetes.io/part-of: petclinic
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/component: {{ $v.component }}
helm.sh/chart: {{ include "petclinic-service.chart" . }}
{{- end }}
