#!/bin/bash
# NAT instance (Amazon Linux 2023, arm64). ADR-0002: one NAT instance instead
# of two NAT Gateways (~$65/month) to stay inside the $25 budget.
set -euo pipefail
exec > >(tee /var/log/nat-bootstrap.log) 2>&1

# t4g.nano has 512 MiB RAM: dnf's repo metadata alone gets it OOM-killed, so
# add 1 GiB of swap first (kept for later security updates too).
if [ ! -f /swapfile ]; then
  dd if=/dev/zero of=/swapfile bs=1M count=1024 status=none
  chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
  echo '/swapfile none swap defaults 0 0' >> /etc/fstab
fi

dnf install -y iptables-services dnf-automatic
# automatic security updates
sed -i 's/^upgrade_type.*/upgrade_type = security/; s/^apply_updates.*/apply_updates = yes/' /etc/dnf/automatic.conf
systemctl enable --now dnf-automatic.timer

# no SSH daemon: access is through SSM Session Manager only
systemctl disable --now sshd || true

cat > /etc/sysctl.d/90-nat.conf <<'EOF'
net.ipv4.ip_forward = 1
EOF
sysctl --system

IFACE=$(ip -o -4 route show to default | awk '{print $5}' | head -1)
iptables -t nat -F
iptables -t nat -A POSTROUTING -o "$IFACE" -s 10.0.0.0/8 -j MASQUERADE
iptables -F FORWARD
iptables -A FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT
iptables -A FORWARD -s 10.0.0.0/8 -o "$IFACE" -j ACCEPT
iptables -P FORWARD DROP
service iptables save
systemctl enable --now iptables
echo "NAT ready on $IFACE"
