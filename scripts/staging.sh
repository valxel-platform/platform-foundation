#!/usr/bin/env bash
# scripts/staging.sh <gcp|azure|aws> <up|down|status|enforce>
#
# Brings a staging plane up for a release run and down after it (docs/staging-runs.md).
#
#   up       everything running: the database (and on Azure a stopped cluster) started, then tofu
#            apply with mode=up
#   down     by LIFECYCLE: teardown (the default) destroys the cluster and the file share and stops
#            the database; idle keeps them, with no nodes and the database stopped
#   status   what exists and what runs
#   enforce  between runs: stops a database that started itself again (Azure PostgreSQL and AWS RDS
#            restart after seven days stopped); staging-sweep.yml runs it daily
#
# OpenTofu only ever sees the database running: it is started before an apply and stopped after.
#
# Run from anywhere, signed in to the cloud (gcloud, az, or aws: the staging account, or the
# management account with the stack's assume_role_arn set) as someone, or something, allowed to apply
# tofu/live/<cloud>-staging. Its state backend: either already initialised, or BACKEND_HCL names a
# backend config file to initialise with. Its variables: terraform.tfvars in the stack, or TFVARS
# names the file.
set -euo pipefail

cloud=${1:?usage: staging.sh <gcp|azure|aws> <up|down|status|enforce>}
action=${2:?usage: staging.sh <gcp|azure|aws> <up|down|status|enforce>}
lifecycle=${LIFECYCLE:-teardown}
case "$cloud" in gcp | azure | aws) ;; *) echo "cloud is gcp, azure or aws, not $cloud" >&2; exit 2 ;; esac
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
  # ${a[@]+...}: macOS's bash 3.2 calls an empty array unbound under set -u
  tf apply -input=false -auto-approve -lock-timeout=10m ${varfile[@]+"${varfile[@]}"} -var "mode=$1" >&2
}

# Down destroys the cluster, and Flux's releases go with it: forget them first, since there's no cluster
# left for the helm provider to delete them from (Google Cloud and Azure: tofu/modules/flux).
forget_flux() { tf state rm 'module.flux[0]' >/dev/null 2>&1 || true; }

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


# ---------------------------------------------------------------- AWS's start and stop (RDS; tofu switches the cluster)

aws_signed_in=""
aws_in() { # the staging account's credentials, assumed once when the stack names a role
  [ -n "$aws_signed_in" ] && return 0
  aws_signed_in=1
  local role; role=$(name role)
  [ -n "$role" ] || return 0
  # Already in the staging account (CI's release role): nothing to assume.
  [ "$(aws sts get-caller-identity --query Account --output text)" = "$(cut -d: -f5 <<<"$role")" ] && return 0
  local creds
  creds=$(aws sts assume-role --role-arn "$role" --role-session-name staging-sh --query Credentials --output json)
  AWS_ACCESS_KEY_ID=$(jq -r .AccessKeyId <<<"$creds")
  AWS_SECRET_ACCESS_KEY=$(jq -r .SecretAccessKey <<<"$creds")
  AWS_SESSION_TOKEN=$(jq -r .SessionToken <<<"$creds")
  export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
}
aws_dbs() { tf output -json names 2>/dev/null | jq -r '.databases[]?' 2>/dev/null || true; }
aws_db_state() { # available | stopped | starting | stopping | ... | absent
  aws rds describe-db-instances --region "$(name region)" --db-instance-identifier "$1" \
    --query 'DBInstances[0].DBInstanceStatus' --output text 2>/dev/null || echo absent
}
aws_db() { # start | stop, every database the stack names
  local db state
  aws_in
  for db in $(aws_dbs); do
    state=$(aws_db_state "$db")
    case "$1/$state" in
      start/available | stop/stopped | */absent) continue ;;
      start/stopping) aws rds wait db-instance-stopped --region "$(name region)" --db-instance-identifier "$db" ;;
      stop/starting | stop/modifying | stop/backing-up) aws rds wait db-instance-available --region "$(name region)" --db-instance-identifier "$db" ;;
    esac
    say "database $db: $1"
    aws rds "$1-db-instance" --region "$(name region)" --db-instance-identifier "$db" >/dev/null
  done
  if [ "$1" = start ]; then
    for db in $(aws_dbs); do
      [ "$(aws_db_state "$db")" = absent ] || aws rds wait db-instance-available --region "$(name region)" --db-instance-identifier "$db"
    done
  fi
}
aws_cluster_nodes() { # running EC2 nodes of the cluster, or "absent"
  [ -n "$(name cluster)" ] || { echo absent; return; }
  aws_in
  aws eks describe-cluster --region "$(name region)" --name "$(name cluster)" >/dev/null 2>&1 || { echo absent; return; }
  aws ec2 describe-instances --region "$(name region)" \
    --filters "Name=tag:kubernetes.io/cluster/$(name cluster),Values=owned" "Name=instance-state-name,Values=pending,running" \
    --query 'length(Reservations[].Instances[])' --output text
}
aws_karpenter_nodes_off() { # idle: the system nodes are gone, so Karpenter can't remove its own
  local ids
  ids=$(aws ec2 describe-instances --region "$(name region)" \
    --filters "Name=tag:kubernetes.io/cluster/$(name cluster),Values=owned" "Name=tag-key,Values=karpenter.sh/nodepool" \
    "Name=instance-state-name,Values=pending,running" --query 'Reservations[].Instances[].InstanceId' --output text)
  [ -n "$ids" ] || return 0
  say "Karpenter's nodes: terminate $ids"
  # shellcheck disable=SC2086 # one ID per word
  aws ec2 terminate-instances --region "$(name region)" --instance-ids $ids >/dev/null
}

case "$cloud/$action" in
  gcp/up)
    gcp_db ALWAYS
    apply up ;;
  gcp/down)
    gcp_db ALWAYS
    if [ "$lifecycle" = idle ]; then apply idle; else forget_flux; apply down; fi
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
      forget_flux
      apply down
    fi
    az_db stop ;;
  azure/status)
    echo "cluster: $(az_cluster_state)"
    echo "database: $(az_db_state)" ;;
  azure/enforce)
    if [ -z "$(name database)" ]; then
      # No state to read (its backend isn't configured, or never initialised): find the plane's
      # servers in the signed-in subscription by their tag instead, so a restarted one still stops.
      if [ -n "$(az aks list --query "[?tags.\"valxel:managed-by\"=='platform-foundation' && powerState.code=='Running'].name" -o tsv)" ]; then
        say "a cluster runs: a run is on, nothing to enforce"
      else
        az postgres flexible-server list \
          --query "[?tags.\"valxel:managed-by\"=='platform-foundation' && state=='Ready'].[resourceGroup,name]" -o tsv |
          while read -r rg db; do
            say "database $db: stop (found by its tag)"
            az postgres flexible-server stop -g "$rg" -n "$db" >&2
          done
      fi
    elif [ "$(az_cluster_state)" = Running ]; then
      say "the cluster runs: a run is on, nothing to enforce"
    else
      az_db stop
    fi ;;

  aws/up)
    aws_db start
    apply up ;;
  aws/down)
    aws_db start
    if [ "$lifecycle" = idle ]; then
      apply idle
      aws_karpenter_nodes_off
    else
      apply down
    fi
    aws_db stop ;;
  aws/status)
    echo "cluster nodes: $(aws_cluster_nodes)"
    aws_in
    for db in $(aws_dbs); do echo "database $db: $(aws_db_state "$db")"; done ;;
  aws/enforce)
    nodes=$(aws_cluster_nodes)
    if [ "$nodes" = absent ] || [ "$nodes" = 0 ]; then aws_db stop; else say "the cluster runs: a run is on, nothing to enforce"; fi ;;

  *) echo "action is up, down, status or enforce, not $action" >&2; exit 2 ;;
esac
