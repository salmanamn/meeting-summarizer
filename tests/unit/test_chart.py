"""The Helm chart (D56, D58): what it may never render, read from its templates (CI's chart job renders them)."""

import re
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[2]
CHART = ROOT / "deploy" / "chart" / "meeting-summarizer"
TEMPLATES = {p.name: p.read_text() for p in (CHART / "templates").iterdir()}
VALUES = yaml.safe_load((CHART / "values.yaml").read_text())


@pytest.mark.parametrize("name", sorted(TEMPLATES))
def test_the_chart_never_renders_a_secret_a_service_account_or_a_reachable_service(name):
    text = TEMPLATES[name]
    assert not re.search(r"^kind: (Secret|ServiceAccount)\b", text, re.M), "the platform's (D56, D58)"
    assert "type: NodePort" not in text and "type: LoadBalancer" not in text


def test_functions_hosts_have_a_read_only_root_and_a_writable_tmp():
    """D58: the platform's M7 probe ran both hosts with only /tmp writable."""
    helpers = TEMPLATES["_helpers.tpl"]
    pod = helpers[helpers.index('define "meeting.functionsPod"') :]
    functions = pod[pod.index("  - name: functions") :]  # the host's container, not the models check before it
    assert functions.index("readOnlyRootFilesystem: true") < functions.index("startupProbe")
    assert "mountPath: /tmp" in pod and "sizeLimit: {{ $root.Values.tmp.sizeLimit }}" in pod


def test_azure_mode_uses_the_platforms_service_account():
    helpers = TEMPLATES["_helpers.tpl"]
    assert "serviceAccountName: {{ $root.Values.azure.serviceAccount }}" in helpers
    assert "automountServiceAccountToken: false" in helpers
    for name in ("deployment-http.yaml", "deployment-worker.yaml"):
        assert 'azure.workload.identity/use: "true"' in TEMPLATES[name]


def test_key_vault_names_and_aliases():
    assert '{{- regexReplaceAll "[._]" . "-" -}}' in TEMPLATES["_helpers.tpl"]
    vault = TEMPLATES["keyvault.yaml"]
    assert vault.count('usePodIdentity: "false"') == 2
    assert vault.count('objectName: {{ include "meeting.vaultName" . }}') == 2


def test_models_reach_the_internet_by_address_only_in_cidr_mode():
    """On AKS (fqdn) the models Job reaches Hugging Face by name, never 0.0.0.0/0 (D58)."""
    policies = TEMPLATES["networkpolicies.yaml"]
    assert '{{- if and .Values.models.enabled (eq .Values.network.modelEgress "cidr") }}' in policies
    assert VALUES["network"]["modelEgress"] == "cidr"
    assert "huggingface.co" in VALUES["network"]["fqdn"]["modelHosts"]


def test_by_name_policies_allow_443_only():
    helpers = TEMPLATES["_helpers.tpl"]
    by_name = helpers[helpers.index('define "meeting.byName"') :]
    assert "kind: CiliumNetworkPolicy" in by_name
    assert by_name.split("- toFQDNs:")[1].count('port: "443"') == 1
    assert VALUES["azure"]["fqdnHosts"] == ["login.microsoftonline.com"]


def test_azure_mode_scales_on_the_queue_without_a_connection():
    worker = TEMPLATES["deployment-worker.yaml"]
    assert "accountName: {{ . | quote }}" in worker
    assert "connectionFromEnv" not in worker
