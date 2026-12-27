{{- define "bifroest-wes.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "bifroest-wes.fullname" -}}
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

{{- define "bifroest-wes.labels" -}}
helm.sh/chart: {{ include "bifroest-wes.name" . }}
{{ include "bifroest-wes.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "bifroest-wes.selectorLabels" -}}
app.kubernetes.io/name: {{ include "bifroest-wes.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "bifroest-wes.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "bifroest-wes.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{- define "bifroest-wes.configSecretName" -}}
{{- default (printf "%s-configuration" (include "bifroest-wes.fullname" .)) .Values.configuration.existingSecret -}}
{{- end }}

{{- /* Writable state directory (PVC mount): host keys. */ -}}
{{- define "bifroest-wes.dataDir" -}}
/var/lib/engity/bifroest
{{- end }}

{{- /* Session storage and its sibling runtime metadata share this volume. */ -}}
{{- define "bifroest-wes.sessionStateDir" -}}
/run/bifroest/session-state
{{- end }}

{{- /* TLS secret for tls.mode: secret — explicit existingSecret wins, else
       the one created by certificate.create. Empty when neither applies. */ -}}
{{- define "bifroest-wes.tlsSecretName" -}}
{{- if .Values.tls.existingSecret -}}
{{- .Values.tls.existingSecret -}}
{{- else if and (eq .Values.tls.mode "secret") .Values.certificate.create -}}
{{- printf "%s-tls" (include "bifroest-wes.fullname" .) -}}
{{- end -}}
{{- end }}