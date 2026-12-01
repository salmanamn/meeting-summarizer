{{/* The image, always by digest (the platform's admission policy wants a version; this chart wants the digest). */}}
{{- define "meeting.image" -}}
{{- $repository := required "image.repository is required (the platform's registry)" .Values.image.repository -}}
{{- $digest := required "image.digest is required (sha256:...)" .Values.image.digest -}}
{{- if not (regexMatch "^sha256:[0-9a-f]{64}$" $digest) -}}
{{- fail (printf "image.digest must be sha256:<64 hex>, got %q" $digest) -}}
{{- end -}}
{{ $repository }}@{{ $digest }}
{{- end -}}

{{- define "meeting.labels" -}}
app.kubernetes.io/name: meeting-summarizer
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "meeting.selector" -}}
app.kubernetes.io/name: meeting-summarizer
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/* Pod Security "restricted", no Kubernetes API token (the platform's rules, D7 and D9 there). */}}
{{- define "meeting.podSecurity" -}}
automountServiceAccountToken: false
enableServiceLinks: false
securityContext:
  runAsNonRoot: true
  runAsUser: 10001
  runAsGroup: 10001
  fsGroup: 10001
  seccompProfile:
    type: RuntimeDefault
{{- end -}}

{{- define "meeting.containerSecurity" -}}
allowPrivilegeEscalation: false
capabilities:
  drop: [ALL]
{{- end -}}

{{/* python3 -m meeting.fetch_job finds the app's packages and the app (the Functions host sets these itself). */}}
{{- define "meeting.pythonPath" -}}
- name: PYTHONPATH
  value: /home/site/wwwroot/.python_packages/lib/site-packages:/home/site/wwwroot
- name: MODELS_DIR
  value: /models
{{- end -}}

{{/* Azure mode (D58): the platform's values, checked once. */}}
{{- define "meeting.azure" -}}
{{- $azure := .Values.azure -}}
{{- if $azure.enabled -}}
{{- range $key := list "serviceAccount" "tenantId" "clientId" -}}
{{- if not (index $azure $key) -}}
{{- fail (printf "azure.%s is required with azure.enabled" $key) -}}
{{- end -}}
{{- end -}}
{{- if or (not $azure.keyVault.name) (not $azure.keyVault.keyFiles) -}}
{{- fail "azure.keyVault.name and azure.keyVault.keyFiles are required with azure.enabled" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* A file or setting name as its Key Vault secret name: vault names take letters, digits and dashes only. */}}
{{- define "meeting.vaultName" -}}
{{- regexReplaceAll "[._]" . "-" -}}
{{- end -}}

{{/* A Functions host loading only the given functions. dict: root, functions, resources, ready (readiness path),
models (mount the models read-only after checking them). The host answers /admin/host/ping without a key;
/api/health (anonymous) only once the Python worker has indexed. Read-only root, /tmp writable (D58). In Azure
mode: the platform's service account, the keys from Key Vault. */}}
{{- define "meeting.functionsPod" -}}
{{- $root := .root -}}
{{- include "meeting.azure" $root -}}
{{ include "meeting.podSecurity" $root }}
{{- if $root.Values.azure.enabled }}
serviceAccountName: {{ $root.Values.azure.serviceAccount }}
{{- end }}
{{- if .models }}
initContainers:
  - name: check-models
    image: {{ include "meeting.image" $root }}
    imagePullPolicy: IfNotPresent
    command: ["python3", "-m", "meeting.fetch_job", "check", {{ range $i, $n := $root.Values.models.names }}{{ if $i }}, {{ end }}{{ $n | quote }}{{ end }}]
    env:
      {{- include "meeting.pythonPath" $root | nindent 6 }}
    securityContext:
      {{- include "meeting.containerSecurity" $root | nindent 6 }}
      readOnlyRootFilesystem: true
    resources:
      {{- toYaml $root.Values.models.resources | nindent 6 }}
    volumeMounts:
      - name: models
        mountPath: /models
        readOnly: true
{{- end }}
containers:
  - name: functions
    image: {{ include "meeting.image" $root }}
    imagePullPolicy: IfNotPresent
    ports:
      - name: http
        containerPort: 8080
    envFrom:
      - configMapRef:
          name: {{ $root.Release.Name }}-config
    env:
      {{- range $i, $name := .functions }}
      - name: AzureFunctionsJobHost__functions__{{ $i }}
        value: {{ $name | quote }}
      {{- end }}
      {{- range $root.Values.secretSettings.keys }}
      - name: {{ . }}
        valueFrom:
          secretKeyRef:
            name: {{ $root.Values.secretSettings.secretName }}
            key: {{ . }}
      {{- end }}
    securityContext:
      {{- include "meeting.containerSecurity" $root | nindent 6 }}
      readOnlyRootFilesystem: true
    resources:
      {{- toYaml .resources | nindent 6 }}
    startupProbe:
      httpGet: { path: /admin/host/ping, port: http }
      periodSeconds: 5
      failureThreshold: 36
    readinessProbe:
      httpGet: { path: {{ .ready }}, port: http }
      periodSeconds: 10
    livenessProbe:
      httpGet: { path: /admin/host/ping, port: http }
      periodSeconds: 20
      timeoutSeconds: 5
    volumeMounts:
      - name: tmp
        mountPath: /tmp
      - name: function-keys
        mountPath: /run/secrets/functions-keys
        readOnly: true
      {{- if and $root.Values.azure.enabled $root.Values.secretSettings.keys }}
      - name: settings
        mountPath: /run/secrets/settings
        readOnly: true
      {{- end }}
      {{- if .models }}
      - name: models
        mountPath: /models
        readOnly: true
      {{- end }}
volumes:
  - name: tmp
    emptyDir:
      sizeLimit: {{ $root.Values.tmp.sizeLimit }}
  {{- if $root.Values.azure.enabled }}
  {{- range $name := ternary (list "function-keys" "settings") (list "function-keys") (not (empty $root.Values.secretSettings.keys)) }}
  - name: {{ $name }}
    csi:
      driver: secrets-store.csi.k8s.io
      readOnly: true
      volumeAttributes:
        secretProviderClass: {{ $root.Release.Name }}-{{ $name }}
  {{- end }}
  {{- else }}
  - name: function-keys
    secret:
      secretName: {{ $root.Values.functionKeys.secretName }}
  {{- end }}
  {{- if .models }}
  - name: models
    persistentVolumeClaim:
      claimName: {{ $root.Release.Name }}-models
      readOnly: true
  {{- end }}
{{- end -}}

{{- define "meeting.byName" -}}
{{- /* dict: root, name, component(s), hosts: a CiliumNetworkPolicy to these hosts on 443. The DNS rule lets
Cilium's proxy see the answers (toFQDNs learns the addresses); the platform's NetworkPolicy allows DNS itself. */ -}}
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: {{ .root.Release.Name }}-{{ .name }}
  namespace: {{ .root.Release.Namespace }}
  labels:
    {{- include "meeting.labels" .root | nindent 4 }}
spec:
  endpointSelector:
    matchLabels:
      app.kubernetes.io/name: meeting-summarizer
      app.kubernetes.io/instance: {{ .root.Release.Name }}
    matchExpressions:
      - { key: app.kubernetes.io/component, operator: In, values: [{{ join ", " .components }}] }
  egress:
    - toEndpoints:
        - matchLabels:
            "k8s:io.kubernetes.pod.namespace": kube-system
            "k8s:k8s-app": kube-dns
      toPorts:
        - ports:
            - { port: "53", protocol: ANY }
          rules:
            dns:
              - matchPattern: "*"
    - toFQDNs:
        {{- range .hosts }}
        - {{ if contains "*" . }}matchPattern{{ else }}matchName{{ end }}: {{ . | quote }}
        {{- end }}
      toPorts:
        - ports:
            - { port: "443", protocol: TCP }
{{- end -}}
