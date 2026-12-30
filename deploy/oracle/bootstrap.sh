#!/usr/bin/env bash
# First-boot script for the Oracle Cloud VM (cloud-init user data, runs once as
# root). create-server.sh passes this file to the instance; nobody runs it by
# hand. Takes a bare Ubuntu image to a running SentinelOps by preparing what is
# specific to Oracle, then handing over to ../compose/provision.sh, which is the
# same script every other cloud uses.
#
# Follow it on the server with:  sudo tail -f /var/log/sentinelops-setup.log
set -euo pipefail
exec > >(tee -a /var/log/sentinelops-setup.log) 2>&1

REPO_URL="https://github.com/Aboiaboiaboi/sentinelops.git"
APP_USER="ubuntu"
APP_DIR="/home/${APP_USER}/sentinelops"

echo "==> Opening ports 80 and 443 in the host firewall"
# Oracle's Ubuntu images ship iptables rules that reject everything except SSH,
# separately from the cloud-side security list. Both have to allow the traffic.
for port in 80 443; do
    iptables -C INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null ||
        iptables -I INPUT 1 -p tcp --dport "$port" -j ACCEPT
    if [ -f /etc/iptables/rules.v4 ] &&
        ! grep -q -- "--dport ${port} -j ACCEPT" /etc/iptables/rules.v4; then
        # Edited in place rather than with iptables-save, which would also
        # persist whatever chains Docker has added by then.
        sed -i "0,/^-A INPUT/s//-A INPUT -p tcp -m tcp --dport ${port} -j ACCEPT\n-A INPUT/" \
            /etc/iptables/rules.v4
    fi
done

echo "==> Adding swap, so an image build during a scan cannot exhaust 4 GB"
if [ ! -f /swapfile ]; then
    fallocate -l 4G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    echo "/swapfile none swap sw 0 0" >>/etc/fstab
fi

echo "==> Installing git and Docker"
export DEBIAN_FRONTEND=noninteractive
apt-get -o DPkg::Lock::Timeout=300 update
apt-get -o DPkg::Lock::Timeout=300 install --yes git curl openssl
command -v docker >/dev/null 2>&1 || curl -fsSL https://get.docker.com | sh
usermod -aG docker "$APP_USER"

echo "==> Fetching the application"
[ -d "$APP_DIR/.git" ] || sudo -u "$APP_USER" git clone "$REPO_URL" "$APP_DIR"

echo "==> Working out the domain"
# sslip.io resolves <ip-with-dashes>.sslip.io to that IP, so Caddy can get a
# real certificate without a registered domain. The address is attached outside
# the VM, so the VM has to ask what it is.
PUBLIC_IP=""
for _ in $(seq 1 30); do
    PUBLIC_IP="$(curl -fsS --max-time 5 https://checkip.amazonaws.com | tr -d '[:space:]' || true)"
    [ -n "$PUBLIC_IP" ] && break
    sleep 5
done
if [ -z "$PUBLIC_IP" ]; then
    echo "Could not determine the public IP." >&2
    exit 1
fi
DOMAIN="${PUBLIC_IP//./-}.sslip.io"

cd "$APP_DIR/deploy/compose"
if [ ! -f .env ]; then
    sudo -u "$APP_USER" cp .env.example .env
    chmod 600 .env
    sed -i "s/^DOMAIN=.*/DOMAIN=${DOMAIN}/" .env
fi

echo "==> Provisioning ${DOMAIN}"
# A login shell, so the docker group membership added above applies.
sudo -iu "$APP_USER" bash -c "cd '$APP_DIR/deploy/compose' && ./provision.sh"

# The first deploy has no predecessor to roll back to unless this is recorded.
sudo -iu "$APP_USER" bash -c \
    "cd '$APP_DIR' && git rev-parse HEAD > deploy/compose/.last-good-deploy"

echo "==> Scheduling the weekly scanner database refresh"
cat >/etc/cron.d/sentinelops-warm <<EOF
0 3 * * 0 ${APP_USER} cd ${APP_DIR}/deploy/compose && docker compose -f docker-compose.prod.yml --env-file .env run --rm -T warm-trivy </dev/null && docker compose -f docker-compose.prod.yml --env-file .env run --rm -T warm-semgrep </dev/null
EOF

echo "==> Setup finished: https://${DOMAIN}"
