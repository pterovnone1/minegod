#!/usr/bin/env bash
set -Eeuo pipefail

APP_NAME="godcloud-hkvm"
INSTALL_DIR="/opt/${APP_NAME}"
SERVICE_NAME="${APP_NAME}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ARCHIVE=""
SOURCE_DIR=""

# The installer bundle already contains app.js and package.json.
# If run from an extracted bundle, install directly from that directory.
if [[ -f "${SCRIPT_DIR}/app.js" && -f "${SCRIPT_DIR}/package.json" ]]; then
  SOURCE_DIR="$SCRIPT_DIR"
else
  # Also accept the common archive names beside install.sh.
  for candidate in \
    "${SCRIPT_DIR}/godcloud-hkvm-app.zip" \
    "${SCRIPT_DIR}/GODCLOUD-HKVM-Installer.zip" \
    "${SCRIPT_DIR}/hkvm-2-1.zip"; do
    if [[ -f "$candidate" ]]; then ARCHIVE="$candidate"; break; fi
  done
fi

need_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "Hay chay bang root: sudo bash install.sh"
    exit 1
  fi
}
pause_menu() { echo; read -r -p "Nhan Enter de quay lai menu..." _; }

install_app() {
  need_root
  echo "=== Cai dat GODCLOUD HKVM Web ==="
  read -r -p "Port web [6767]: " WEB_PORT
  WEB_PORT="${WEB_PORT:-6767}"
  if ! [[ "$WEB_PORT" =~ ^[0-9]+$ ]] || (( WEB_PORT < 1 || WEB_PORT > 65535 )); then
    echo "Port khong hop le."; return 1
  fi
  if [[ -e "$INSTALL_DIR" ]]; then
    echo "Da ton tai $INSTALL_DIR. Hay go cai dat truoc hoac sao luu du lieu."
    return 1
  fi
  read -r -p "Email admin: " ADMIN_EMAIL
  while [[ -z "$ADMIN_EMAIL" || "$ADMIN_EMAIL" != *@*.* ]]; do
    echo "Email chua hop le."; read -r -p "Email admin: " ADMIN_EMAIL
  done
  while true; do
    read -r -s -p "Mat khau admin (toi thieu 8 ky tu): " ADMIN_PASSWORD; echo
    if (( ${#ADMIN_PASSWORD} >= 8 )); then break; fi
    echo "Mat khau qua ngan."
  done

  if [[ -z "$SOURCE_DIR" && -z "$ARCHIVE" ]]; then
    echo "Khong tim thay ma nguon HKVM."
    echo "Hay giai nen GODCLOUD-HKVM-Installer.zip, sau do chay install.sh ngay trong thu muc co app.js va package.json."
    return 1
  fi

  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y ca-certificates curl unzip python3 build-essential
  if ! command -v node >/dev/null 2>&1; then
    curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
    apt-get install -y nodejs
  fi
  NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]')"
  if (( NODE_MAJOR < 18 )); then
    echo "Can Node.js 18 tro len."; return 1
  fi

  mkdir -p "$INSTALL_DIR"
  if [[ -n "$SOURCE_DIR" ]]; then
    # Copy the extracted application, but do not copy the installer bundle into itself.
    cp -a "$SOURCE_DIR"/. "$INSTALL_DIR"/
    rm -f "$INSTALL_DIR/install.sh"
  else
    unzip -q "$ARCHIVE" -d "$INSTALL_DIR"
    rm -f "$INSTALL_DIR/install.sh"
  fi
  mkdir -p "$INSTALL_DIR/data"
  cat > "$INSTALL_DIR/.env" <<EOF
PORT=${WEB_PORT}
HKVM_DATA_DIR=${INSTALL_DIR}/data
PANEL_NAME=GODCLOUD HKVM
DEFAULT_LOGO_URL=/images/logo.png
ADMIN_EMAIL=${ADMIN_EMAIL}
ADMIN_PASSWORD=${ADMIN_PASSWORD}
NODE_ENV=production
EOF
  chmod 600 "$INSTALL_DIR/.env"
  unset ADMIN_PASSWORD

  cd "$INSTALL_DIR"
  npm ci --omit=dev
  cat > "/etc/systemd/system/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=GODCLOUD HKVM Web Panel
After=network.target

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}
EnvironmentFile=${INSTALL_DIR}/.env
ExecStart=$(command -v node) ${INSTALL_DIR}/app.js
Restart=always
RestartSec=5
User=root

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now "${SERVICE_NAME}"
  echo
  echo "Cai dat xong!"
  echo "Web: http://IP-VPS:${WEB_PORT}"
  echo "Tai khoan: admin"
  echo "Email admin: ${ADMIN_EMAIL}"
  echo "Kiem tra: systemctl status ${SERVICE_NAME}"
  echo "Nhat ky: journalctl -u ${SERVICE_NAME} -f"
}

install_tunnel() {
  need_root
  echo "=== Cloudflare Tunnel ==="
  WEB_PORT="6767"
  if [[ -f "$INSTALL_DIR/.env" ]]; then
    WEB_PORT="$(sed -n 's/^PORT=//p' "$INSTALL_DIR/.env" | head -n1)"
    WEB_PORT="${WEB_PORT:-6767}"
  fi
  if ! command -v cloudflared >/dev/null 2>&1; then
    apt-get update
    apt-get install -y curl ca-certificates
    ARCH="$(dpkg --print-architecture)"
    case "$ARCH" in
      amd64) CF_ARCH="amd64" ;;
      arm64) CF_ARCH="arm64" ;;
      armhf) CF_ARCH="arm" ;;
      *) echo "Kien truc chua ho tro: $ARCH"; return 1 ;;
    esac
    TMP_DEB="/tmp/cloudflared-linux-${CF_ARCH}.deb"
    curl -fL "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_ARCH}.deb" -o "$TMP_DEB"
    dpkg -i "$TMP_DEB" || apt-get install -f -y
    rm -f "$TMP_DEB"
  fi

  while true; do
    echo "Mo Cloudflare Zero Trust > Networks > Tunnels > chon tunnel > Configure."
    echo "Copy lenh/token install connector (token bat dau bang eyJ...)"
    read -r -p "Dan token Tunnel roi nhan Enter: " CF_TOKEN
    echo
    if [[ -z "$CF_TOKEN" ]]; then
      echo "Token rong, vui long dan token moi."
      continue
    fi
    if [[ "$CF_TOKEN" == *" "* || "$CF_TOKEN" == *$'\n'* ]]; then
      echo "Token co khoang trang khong hop le. Dan lai token nguyen ven."
      unset CF_TOKEN
      continue
    fi
    # Replace an old connector service, then register the new token.
    cloudflared service uninstall >/dev/null 2>&1 || true
    if cloudflared service install "$CF_TOKEN"; then
      unset CF_TOKEN
      systemctl enable --now cloudflared
      if systemctl is-active --quiet cloudflared; then
        echo "Cloudflare Tunnel dang chay."
        echo "Trong Public Hostname, dat Service = http://localhost:${WEB_PORT:-6767}"
        echo "Neu chua cai web, hay dat Service = http://localhost:6767."
        break
      fi
    fi
    unset CF_TOKEN
    echo "Khong cai duoc tunnel. Hay kiem tra token va dan token moi, nhan Enter."
    cloudflared service uninstall >/dev/null 2>&1 || true
  done
}

uninstall_all() {
  need_root
  echo "CANH BAO: thao tac nay xoa web GODCLOUD HKVM, database va cau hinh Cloudflare Tunnel tren may."
  read -r -p "Nhap YES de xac nhan xoa tat ca: " CONFIRM
  [[ "$CONFIRM" == "YES" ]] || { echo "Da huy."; return 0; }
  systemctl disable --now "${SERVICE_NAME}" >/dev/null 2>&1 || true
  rm -f "/etc/systemd/system/${SERVICE_NAME}.service"
  cloudflared service uninstall >/dev/null 2>&1 || true
  rm -rf "$INSTALL_DIR"
  systemctl daemon-reload
  echo "Da xoa web, database va service tunnel. Goi cloudflared binary van duoc giu lai."
}

while true; do
  clear 2>/dev/null || true
  echo "======================================"
  echo "       GODCLOUD HKVM WEB INSTALLER"
  echo "======================================"
  echo "1) Install web"
  echo "2) Cloudflare Tunnel token"
  echo "3) Uninstall xoa tat ca"
  echo "0) Exit"
  echo "======================================"
  read -r -p "Chon: " CHOICE
  case "$CHOICE" in
    1) install_app || true; pause_menu ;;
    2) install_tunnel || true; pause_menu ;;
    3) uninstall_all || true; pause_menu ;;
    0) exit 0 ;;
    *) echo "Lua chon khong hop le."; pause_menu ;;
  esac
done
