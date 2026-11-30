#!/usr/bin/env bash
# scripts/staging.sh <gcp|azure> <up|down|status|enforce>
#
# Brings a staging plane up for a release run and down after it (docs/staging-runs.md).
#
#   up       everything running: the database (and on Azure a stopped cluster) started, then tofu
#            apply with mode=up
#   down     by LIFECYCLE: teardown (the default) destroys the cluster and the file share and stops
#            the database; idle keeps them, with no nodes and the database stopped
#   status   what exists and what runs
#   enforce  between runs: stops a database that started itself again (Azure PostgreSQL restarts
#            after seven days stopped); staging-sweep.yml runs it daily
#
# OpenTofu only ever sees the database running: it is started before an apply and stopped after.
#
# Run from anywhere, signed in to the cloud (gcloud or az) as someone, or something, allowed to apply
# tofu/live/<cloud>-staging. Its state backend: either already initialised, or BACKEND_HCL names a
# backend config file to initialise with. Its variables: terraform.tfvars in the stack, or TFVARS
# names the file.
set -euo pipefail

cloud=${1:?usage: staging.sh <gcp|azure> <up|down|status|enforce>}
action=${2:?usage: staging.sh <gcp|azure> <up|down|status|enforce>}
lifecycle=${LIFECYCLE:-teardown}
case "$cloud" in gcp | azure) ;; *) echo "cloud is gcp or azure (AWS: docs/staging-runs.md), not $cloud" >&2; exit 2 ;; esac
case "$lifecycle" in teardown | idle) ;; *) echo "LIFECYCLE is teardown or idle, not $lifecycle" >&2; exit 2 ;; esac

stack="$(cd "$(dirname "$0")/.." && pwd)/tofu/live/$cloud-staging"
tf() { tofu -chdir="$stack" "$@"; }
say() { echo "staging.sh $cloud: $*" >&2; }

if [ -n "${BACKEND_HCL:-}" ]; then
  tf init -input=false -backend-config="$BACKEND_HCL" >&2
fi
varfile=()
if [ -n "${TFVARS:-}" ]; then varfile=(-var-file="$TFVARS"); fi

apply() { # mode
  say "tofu apply, mode=$1"
  tf apply -input=false -auto-approve -lock-timeout=10m "${varfile[@]}" -var "mode=$1" >&2
}

# What the stack named (empty before its first apply).
name() { tf output -json names 2>/dev/null | jq -r ".$1 // empty" 2>/dev/null || true; }

# ---------------------------------------------------------------- Azure's start and stop (no tofu switch)

az_cluster_state() { # Running | Stopped | absent
  [ -n "$(name cluster)" ] || { echo absent; return; }
  az aks show -g "$(name resource_group)" -n "$(name cluster)" --subscription "$(name subscription)" \
    --query powerState.code -o tsv 2>/dev/null || echo absent
}
az_db_state() { # Ready | Stopped | Starting | Stopping | ... | absent (before the first apply)
  [ -n "$(name database)" ] || { echo absent; return; }
  az postgres flexible-server show -g "$(name resource_group)" -n "$(name database)" \
    --subscription "$(name subscription)" --query state -o tsv 2>/dev/null || echo absent
}
az_db() { # start | stop
  local state; state=$(az_db_state)
  case "$1/$state" in
    start/Ready | stop/Stopped | */absent) return 0 ;;
  esac
  say "database: $1 ($state)"
  az postgres flexible-server "$1" -g "$(name resource_group)" -n "$(name database)" \
    --subscription "$(name subscription)" >&2
}

# ---------------------------------------------------------------- Google Cloud's state (tofu switches it)

gcp_cluster_nodes() { # node count, or "absent"
  [ -n "$(name cluster)" ] || { echo absent; return; }
  gcloud container clusters describe "$(name cluster)" --location "$(name location)" \
    --project "$(name project)" --format 'value(currentNodeCount)' 2>/dev/null || echo absent
}
gcp_db_policy() { # ALWAYS | NEVER | absent (before the first apply)
  [ -n "$(name database)" ] || { echo absent; return; }
  gcloud sql instances describe "$(name database)" --project "$(name project)" \
    --format 'value(settings.activationPolicy)' 2>/dev/null || echo absent
}
gcp_db() { # ALWAYS | NEVER: OpenTofu only ever sees the database running, so it starts first and stops last
  case "$(gcp_db_policy)" in "$1" | absent) return 0 ;; esac
  say "database: activation policy $1"
  gcloud sql instances patch "$(name database)" --project "$(name project)" --activation-policy "$1" --quiet >&2
}

case "$cloud/$action" in
  gcp/up)
    gcp_db ALWAYS
    apply up ;;
  gcp/down)
    gcp_db ALWAYS
    if [ "$lifecycle" = idle ]; then apply idle; else apply down; fi
    gcp_db NEVER ;;
  gcp/status)
    echo "cluster nodes: $(gcp_cluster_nodes)"
    echo "database: $(gcp_db_policy)" ;;
  gcp/enforce)
    # Cloud SQL stays stopped (activation policy NEVER) until told otherwise.
    if [ "$(gcp_cluster_nodes)" = absent ] || [ "$(gcp_cluster_nodes)" = 0 ]; then gcp_db NEVER; fi ;;

  azure/up)
    if [ "$(az_cluster_state)" = Stopped ]; then
      say "cluster: start"
      az aks start -g "$(name resource_group)" -n "$(name cluster)" --subscription "$(name subscription)" >&2
    fi
    az_db start
    apply up ;;
  azure/down)
    az_db start
    if [ "$lifecycle" = idle ]; then
      apply idle
      if [ "$(az_cluster_state)" = Running ]; then
        say "cluster: stop"
        az aks stop -g "$(name resource_group)" -n "$(name cluster)" --subscription "$(name subscription)" >&2
      fi
    else
      apply down
    fi
    az_db stop ;;
  azure/status)
    echo "cluster: $(az_cluster_state)"
    echo "database: $(az_db_state)" ;;
  azure/enforce)
    if [ "$(az_cluster_state)" = Running ]; then
      say "the cluster runs: a run is on, nothing to enforce"
    else
      az_db stop
    fi ;;

  *) echo "action is up, down, status or enforce, not $action" >&2; exit 2 ;;
esac
