#!/usr/bin/env bash
# Creates the SentinelOps server on Oracle Cloud's Always Free tier. Run it in
# Oracle's Cloud Shell (the >_ icon in the console), where the `oci` command is
# already signed in:
#
#   curl -fsSL https://raw.githubusercontent.com/Aboiaboiaboi/sentinelops/main/deploy/oracle/create-server.sh -o create-server.sh
#   bash create-server.sh
#
# Safe to re-run: everything is looked up by name first and only created when
# missing. See README.md for the sizing and the free-tier limits.
set -euo pipefail

NAME="sentinelops"
RAW="https://raw.githubusercontent.com/Aboiaboiaboi/sentinelops/main/deploy/oracle"
SHAPE="VM.Standard.A1.Flex"
KEY="$HOME/.ssh/sentinelops-deploy"
# How long to keep asking when Oracle has no free machine available.
TRIES="${TRIES:-600}"
C="${COMPARTMENT_ID:-${OCI_TENANCY:?run this in Oracle Cloud Shell, or set OCI_TENANCY}}"

# `oci ... list` prints nothing at all for an empty result, and --raw-output
# prints "null" for a query that matches nothing. Both become "".
lookup() {
    local out
    out="$(oci "$@" --raw-output)"
    [ "$out" = "null" ] && out=""
    printf '%s' "$out"
}

mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
# RSA, not Ed25519: Cloud Shell runs in FIPS mode, which refuses Ed25519 keys.
[ -f "$KEY" ] || ssh-keygen -q -t rsa -b 4096 -N "" -C "$NAME-deploy" -f "$KEY"

echo "==> Network"
VCN="$(lookup network vcn list -c "$C" --display-name "$NAME" --lifecycle-state AVAILABLE --query 'data[0].id')"
if [ -z "$VCN" ]; then
    VCN="$(lookup network vcn create -c "$C" --display-name "$NAME" --cidr-block 10.0.0.0/16 \
        --dns-label "$NAME" --wait-for-state AVAILABLE --query 'data.id')"
fi

IGW="$(lookup network internet-gateway list -c "$C" --vcn-id "$VCN" --query 'data[0].id')"
if [ -z "$IGW" ]; then
    IGW="$(lookup network internet-gateway create -c "$C" --vcn-id "$VCN" --is-enabled true \
        --display-name "$NAME" --wait-for-state AVAILABLE --query 'data.id')"
fi
RT="$(lookup network vcn get --vcn-id "$VCN" --query 'data."default-route-table-id"')"
oci network route-table update --rt-id "$RT" --force --route-rules \
    "[{\"destination\":\"0.0.0.0/0\",\"destinationType\":\"CIDR_BLOCK\",\"networkEntityId\":\"$IGW\"}]" >/dev/null

# 22 is open to every address because GitHub's runners have no fixed one; the
# image accepts keys only, never passwords.
rule() { printf '{"protocol":"6","source":"0.0.0.0/0","tcpOptions":{"destinationPortRange":{"min":%s,"max":%s}}}' "$1" "$1"; }
SL="$(lookup network security-list list -c "$C" --vcn-id "$VCN" --display-name "$NAME" --query 'data[0].id')"
if [ -z "$SL" ]; then
    SL="$(lookup network security-list create -c "$C" --vcn-id "$VCN" --display-name "$NAME" \
        --ingress-security-rules "[$(rule 22),$(rule 80),$(rule 443)]" \
        --egress-security-rules '[{"protocol":"all","destination":"0.0.0.0/0"}]' \
        --wait-for-state AVAILABLE --query 'data.id')"
fi

SUBNET="$(lookup network subnet list -c "$C" --vcn-id "$VCN" --display-name "$NAME" --query 'data[0].id')"
if [ -z "$SUBNET" ]; then
    SUBNET="$(lookup network subnet create -c "$C" --vcn-id "$VCN" --display-name "$NAME" \
        --cidr-block 10.0.0.0/24 --dns-label app --security-list-ids "[\"$SL\"]" \
        --wait-for-state AVAILABLE --query 'data.id')"
fi

echo "==> Server"
ID=""
for state in RUNNING PROVISIONING STARTING; do
    [ -n "$ID" ] || ID="$(lookup compute instance list -c "$C" --display-name "$NAME" \
        --lifecycle-state "$state" --query 'data[0].id')"
done

if [ -z "$ID" ]; then
    IMAGE="$(lookup compute image list -c "$C" --operating-system "Canonical Ubuntu" \
        --operating-system-version "24.04" --shape "$SHAPE" \
        --sort-by TIMECREATED --sort-order DESC --query 'data[0].id')"
    [ -n "$IMAGE" ] || { echo "No Ubuntu 24.04 image for $SHAPE in this region." >&2; exit 1; }
    curl -fsSL "$RAW/bootstrap.sh" -o "$HOME/sentinelops-bootstrap.sh"
    ADS="$(oci iam availability-domain list -c "$C" --query "join(' ', data[].name)" --raw-output)"
    ERR="$(mktemp)"

    for try in $(seq 1 "$TRIES"); do
        for AD in $ADS; do
            # --no-retry because the CLI otherwise spends minutes re-asking on its
            # own before reporting that there is no capacity.
            # 2 OCPU / 4 GB, not the full free 12 GB, on purpose: see README.md.
            if ID="$(oci --no-retry compute instance launch -c "$C" --availability-domain "$AD" \
                --display-name "$NAME" --shape "$SHAPE" \
                --shape-config '{"ocpus":2,"memoryInGBs":4}' \
                --image-id "$IMAGE" --boot-volume-size-in-gbs 50 \
                --subnet-id "$SUBNET" --assign-public-ip true \
                --ssh-authorized-keys-file "$KEY.pub" \
                --user-data-file "$HOME/sentinelops-bootstrap.sh" \
                --query 'data.id' --raw-output 2>"$ERR")"; then
                break 2
            fi
            ID=""
            if ! grep -qiE 'out of (host )?capacity|TooManyRequests|ServiceUnavailable|InternalError|timed out|connection' "$ERR"; then
                cat "$ERR" >&2
                exit 1
            fi
        done
        echo "    Oracle has no free machine right now (try $try of $TRIES)."
        [ "$try" -eq "$TRIES" ] || sleep 60
    done
fi

if [ -z "$ID" ]; then
    echo "" >&2
    echo "Oracle is out of free machines in this region. Nothing is wrong with" >&2
    echo "your account: run this same script again later." >&2
    exit 1
fi

echo "==> Waiting for its address"
IP=""
for _ in $(seq 1 40); do
    IP="$(lookup compute instance list-vnics --instance-id "$ID" --query 'data[0]."public-ip"' 2>/dev/null || true)"
    [ -n "$IP" ] && break
    sleep 5
done
[ -n "$IP" ] || { echo "The server exists but has no public address yet; re-run this script." >&2; exit 1; }

DOMAIN="${IP//./-}.sslip.io"
echo ""
echo "Server created. It is now installing SentinelOps by itself."
echo ""
echo "  Site:      https://$DOMAIN"
echo "  Log in:    ssh -i $KEY ubuntu@$IP"
echo "  Progress:  ssh -i $KEY ubuntu@$IP sudo tail -f /var/log/sentinelops-setup.log"
