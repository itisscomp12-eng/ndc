#!/bin/bash
# OpenVPN Server setup for CentOS 9 (based on the lab document)
# Run on the VM with 2 NICs (NAT + host-only) as: sudo bash openvpn-server-setup.sh
#
# Edit the variables below, or override them on the command line, e.g.:
#   sudo LAN_NET=192.168.237.0 WAN_IF=ens160 SERVER_PUBLIC_IP=192.168.1.10 bash openvpn-server-setup.sh

set -euo pipefail

# ---------------- Variables (edit as needed) ----------------
LAN_NET="${LAN_NET:-192.168.237.0}"          # host-only (LAN side) network address
LAN_MASK="${LAN_MASK:-255.255.255.0}"
VPN_NET="${VPN_NET:-10.8.0.0}"
VPN_MASK="${VPN_MASK:-255.255.255.0}"
VPN_CIDR="${VPN_CIDR:-10.8.0.0/24}"
# Interface connected to the NAT network (the one the client reaches). Auto-detected if empty.
WAN_IF="${WAN_IF:-$(ip route | awk '/^default/ {print $5; exit}')}"
# IP the client will connect to (NAT interface IP). Auto-detected if empty.
SERVER_PUBLIC_IP="${SERVER_PUBLIC_IP:-$(ip -4 addr show "$WAN_IF" | awk '/inet / {print $2}' | cut -d/ -f1 | head -n1)}"
CLIENT_NAME="${CLIENT_NAME:-client1}"
SERVER_NAME="openvpnserver"
CA_NAME="demo-ca"
EASYRSA_VER="3.0.6"

if [[ $EUID -ne 0 ]]; then
  echo "Run this script as root (sudo)." >&2
  exit 1
fi

echo "[*] WAN interface : $WAN_IF"
echo "[*] Server IP     : $SERVER_PUBLIC_IP"
echo "[*] LAN network   : $LAN_NET/$LAN_MASK"

# ---------------- 1. System prep ----------------
echo "[1/9] Updating system and setting hostname..."
dnf update -y
hostnamectl set-hostname "$SERVER_NAME"

echo "[2/9] Disabling SELinux..."
sed -i 's/^SELINUX=.*/SELINUX=disabled/' /etc/selinux/config
setenforce 0 || true

echo "[3/9] Enabling IP forwarding..."
echo 1 > /proc/sys/net/ipv4/ip_forward
grep -q '^net.ipv4.ip_forward' /etc/sysctl.conf \
  && sed -i 's/^net.ipv4.ip_forward.*/net.ipv4.ip_forward = 1/' /etc/sysctl.conf \
  || echo 'net.ipv4.ip_forward = 1' >> /etc/sysctl.conf
sysctl -p

# ---------------- 2. Packages ----------------
echo "[4/9] Installing packages..."
dnf install -y epel-release
dnf install -y openvpn wget tar firewalld
systemctl enable --now firewalld

# ---------------- 3. EasyRSA / PKI ----------------
echo "[5/9] Setting up EasyRSA and PKI..."
mkdir -p /etc/openvpn/server /etc/openvpn/client
cd /etc/openvpn
if [[ ! -d easy-rsa ]]; then
  wget -q "https://github.com/OpenVPN/easy-rsa/releases/download/v${EASYRSA_VER}/EasyRSA-unix-v${EASYRSA_VER}.tgz"
  tar xzf "EasyRSA-unix-v${EASYRSA_VER}.tgz"
  mv "EasyRSA-v${EASYRSA_VER}" easy-rsa
  rm -f "EasyRSA-unix-v${EASYRSA_VER}.tgz"
fi
cd easy-rsa

cat > vars <<'EOF'
set_var EASYRSA "$PWD"
set_var EASYRSA_PKI "$EASYRSA/pki"
set_var EASYRSA_DN "cn_only"
set_var EASYRSA_REQ_COUNTRY "IN"
set_var EASYRSA_REQ_PROVINCE "Maharastra"
set_var EASYRSA_REQ_CITY "Pune"
set_var EASYRSA_REQ_ORG "Demo Labs"
set_var EASYRSA_REQ_EMAIL ""
set_var EASYRSA_REQ_OU "Demo Labs CA"
set_var EASYRSA_KEY_SIZE 2048
set_var EASYRSA_ALGO rsa
set_var EASYRSA_CA_EXPIRE 7500
set_var EASYRSA_CERT_EXPIRE 365
set_var EASYRSA_NS_SUPPORT "no"
set_var EASYRSA_NS_COMMENT "Demo Labs"
set_var EASYRSA_EXT_DIR "$EASYRSA/x509-types"
set_var EASYRSA_SSL_CONF "$EASYRSA/openssl-easyrsa.cnf"
set_var EASYRSA_DIGEST "sha256"
EOF

export EASYRSA_BATCH=1   # no confirmation prompts

./easyrsa init-pki
# Lab convenience: CA without passphrase so the script is non-interactive.
# For real use, remove "nopass" and enter a CA password when prompted.
EASYRSA_REQ_CN="$CA_NAME" ./easyrsa build-ca nopass

EASYRSA_REQ_CN="$SERVER_NAME" ./easyrsa gen-req "$SERVER_NAME" nopass
./easyrsa sign-req server "$SERVER_NAME"
./easyrsa gen-dh

cp pki/ca.crt                         /etc/openvpn/server/
cp pki/dh.pem                         /etc/openvpn/server/
cp "pki/private/${SERVER_NAME}.key"   /etc/openvpn/server/
cp "pki/issued/${SERVER_NAME}.crt"    /etc/openvpn/server/

# Client certificate
EASYRSA_REQ_CN="$CLIENT_NAME" ./easyrsa gen-req "$CLIENT_NAME" nopass
./easyrsa sign-req client "$CLIENT_NAME"

cp pki/ca.crt                         /etc/openvpn/client/
cp "pki/issued/${CLIENT_NAME}.crt"    /etc/openvpn/client/
cp "pki/private/${CLIENT_NAME}.key"   /etc/openvpn/client/

# ---------------- 4. server.conf ----------------
echo "[6/9] Writing server.conf..."
cat > /etc/openvpn/server/server.conf <<EOF
port 1194
proto udp
dev tun
ca /etc/openvpn/server/ca.crt
cert /etc/openvpn/server/${SERVER_NAME}.crt
key /etc/openvpn/server/${SERVER_NAME}.key
dh /etc/openvpn/server/dh.pem
server ${VPN_NET} ${VPN_MASK}
#push "redirect-gateway def1"
push "route ${LAN_NET} ${LAN_MASK}"
#push "dhcp-option DNS 208.67.222.222"
#push "dhcp-option DNS 208.67.220.220"
duplicate-cn
cipher AES-256-CBC
data-ciphers AES-256-GCM:AES-128-GCM:AES-256-CBC
tls-version-min 1.2
tls-cipher TLS-DHE-RSA-WITH-AES-256-GCM-SHA384:TLS-DHE-RSA-WITH-AES-256-CBC-SHA256:TLS-DHE-RSA-WITH-AES-128-GCM-SHA256:TLS-DHE-RSA-WITH-AES-128-CBC-SHA256
auth SHA512
auth-nocache
keepalive 20 60
persist-key
persist-tun
compress lz4
user nobody
group nobody
log-append /var/log/openvpn.log
verb 3
EOF

# ---------------- 5. Client .ovpn ----------------
echo "[7/9] Writing client .ovpn..."
cat > "/etc/openvpn/client/${CLIENT_NAME}.ovpn" <<EOF
client
dev tun
proto udp
remote ${SERVER_PUBLIC_IP} 1194
ca ca.crt
cert ${CLIENT_NAME}.crt
key ${CLIENT_NAME}.key
cipher AES-256-CBC
data-ciphers AES-256-GCM:AES-128-GCM:AES-256-CBC
auth SHA512
auth-nocache
tls-version-min 1.2
tls-cipher TLS-DHE-RSA-WITH-AES-256-GCM-SHA384:TLS-DHE-RSA-WITH-AES-256-CBC-SHA256:TLS-DHE-RSA-WITH-AES-128-GCM-SHA256:TLS-DHE-RSA-WITH-AES-128-CBC-SHA256
resolv-retry infinite
compress lz4
nobind
persist-key
persist-tun
mute-replay-warnings
verb 3
EOF
chmod 600 /etc/openvpn/client/*.key

# ---------------- 6. Firewall ----------------
echo "[8/9] Configuring firewalld..."
firewall-cmd --permanent --add-service=openvpn
firewall-cmd --permanent --zone=trusted --add-service=openvpn
firewall-cmd --permanent --zone=trusted --change-interface=tun0 || true
firewall-cmd --add-masquerade
firewall-cmd --permanent --add-masquerade
firewall-cmd --permanent --direct --passthrough ipv4 -t nat -A POSTROUTING -s "$VPN_CIDR" -o "$WAN_IF" -j MASQUERADE
firewall-cmd --reload

# ---------------- 7. Start service ----------------
echo "[9/9] Starting OpenVPN server..."
systemctl enable --now openvpn-server@server
systemctl --no-pager status openvpn-server@server || true

cat <<EOF

=====================================================================
Server setup complete.

Copy the client files to the VPN client VM:
  sudo scp /etc/openvpn/client/* admin@<vpn-client-ip>:/home/admin

Then run openvpn-client-setup.sh on the client VM.
Log file: /var/log/openvpn.log
=====================================================================
EOF
