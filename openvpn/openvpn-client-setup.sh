#!/bin/bash
# OpenVPN Client setup for CentOS 9 (VPN client VM, single NIC in NAT mode)
# Prerequisite: ca.crt, client1.crt, client1.key and client1.ovpn were copied
# from the server into /home/admin (via scp).
#
# Usage: sudo bash openvpn-client-setup.sh [SERVER_IP] [LAN_COMPUTER_IP]
#   e.g. sudo bash openvpn-client-setup.sh 192.168.1.10 192.168.237.20

set -euo pipefail

SERVER_IP="${1:-}"
LAN_IP="${2:-}"
CLIENT_NAME="${CLIENT_NAME:-client1}"
SRC_DIR="${SRC_DIR:-/home/admin}"

if [[ $EUID -ne 0 ]]; then
  echo "Run this script as root (sudo)." >&2
  exit 1
fi

echo "[1/5] Updating system and setting hostname..."
dnf update -y
hostnamectl set-hostname "$CLIENT_NAME"

echo "[2/5] Installing OpenVPN..."
dnf install -y epel-release
dnf install -y openvpn

echo "[3/5] Disabling SELinux..."
sed -i 's/^SELINUX=.*/SELINUX=disabled/' /etc/selinux/config
setenforce 0 || true

echo "[4/5] Installing client files..."
mkdir -p /etc/openvpn/client
for f in ca.crt "${CLIENT_NAME}.crt" "${CLIENT_NAME}.key" "${CLIENT_NAME}.ovpn"; do
  if [[ ! -f "$SRC_DIR/$f" ]]; then
    echo "Missing $SRC_DIR/$f - copy it from the server first." >&2
    exit 1
  fi
  cp "$SRC_DIR/$f" /etc/openvpn/client/
done
chmod 600 "/etc/openvpn/client/${CLIENT_NAME}.key"

if [[ -n "$SERVER_IP" ]]; then
  sed -i "s/^remote .*/remote ${SERVER_IP} 1194/" "/etc/openvpn/client/${CLIENT_NAME}.ovpn"
fi
echo "Current remote line: $(grep '^remote' /etc/openvpn/client/${CLIENT_NAME}.ovpn)"

echo "[5/5] Done."
cat <<EOF

=====================================================================
Start the VPN (this terminal will stay busy; use a second terminal to test):

  cd /etc/openvpn/client
  sudo openvpn --config ${CLIENT_NAME}.ovpn

Look for: "Initialization Sequence Completed"

In another terminal verify:
  ip a                      # tun0 should have a 10.8.0.x address
  ping ${LAN_IP:-<LAN-computer-IP>}
  ssh admin@${LAN_IP:-<LAN-computer-IP>}

Press Ctrl+C to disconnect, then confirm the ping/ssh no longer work.
=====================================================================
EOF
