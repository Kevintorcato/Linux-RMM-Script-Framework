#!/usr/bin/env bash
set -e

# ===========================
# Placeholders filled by the Tactical RMM backend
# ===========================
DEBUG=0
INSECURE=0
NOMESH=0

agentDL='agentDLChange'
meshDL='meshDLChange'

apiURL='apiURLChange'
token='tokenChange'
clientID='clientIDChange'
siteID='siteIDChange'
agentType='agentTypeChange'
proxy=''

agentBinPath='/usr/local/bin'
binName='tacticalagent'
agentBin="${agentBinPath}/${binName}"
agentConf='/etc/tacticalagent'
agentSvcName='tacticalagent.service'
agentSysD="/etc/systemd/system/${agentSvcName}"
agentDir='/opt/tacticalagent'
meshDir='/opt/tacticalmesh'
meshSystemBin="${meshDir}/meshagent"
meshSvcName='meshagent.service'
meshSysD="/lib/systemd/system/${meshSvcName}"

deb=(ubuntu debian raspbian kali linuxmint)
rhe=(fedora rocky centos rhel amzn arch opensuse)

# ===========================
# Helper functions
# ===========================
set_locale_deb() {
  locale-gen "en_US.UTF-8" || true
  localectl set-locale LANG=en_US.UTF-8 || true
  [ -f /etc/default/locale ] && . /etc/default/locale || true
}
set_locale_rhel() {
  localedef -c -i en_US -f UTF-8 en_US.UTF-8 >/dev/null 2>&1 || true
  localectl set-locale LANG=en_US.UTF-8 || true
  [ -f /etc/locale.conf ] && . /etc/locale.conf || true
}

RemoveOldAgent() {
  systemctl disable ${agentSvcName} || true
  systemctl stop ${agentSvcName} || true
  rm -f "${agentSysD}"
  rm -f "${agentConf}"
  rm -f "${agentBin}"
  rm -rf "${agentDir}"
  systemctl daemon-reload || true
}

InstallMesh() {
  if [ -f /etc/os-release ]; then
    . /etc/os-release
    if [[ " ${deb[*]} " =~ " ${ID} " || " ${deb[*]} " =~ " ${ID_LIKE} " ]]; then
      set_locale_deb
    else
      set_locale_rhel
    fi
  fi

  meshTmpDir='/root/meshtemp'
  mkdir -p "$meshTmpDir"
  meshTmpBin="${meshTmpDir}/meshagent"

  wget --no-check-certificate -q -O "${meshTmpBin}" "${meshDL}"
  chmod +x "${meshTmpBin}"
  mkdir -p "${meshDir}"

  env LC_ALL=en_US.UTF-8 LANGUAGE=en_US XAUTHORITY=foo DISPLAY=bar "${meshTmpBin}" -install --installPath="${meshDir}"
  sleep 1
  rm -rf "${meshTmpDir}"
}

RemoveMesh() {
  env XAUTHORITY=foo DISPLAY=bar "${meshSystemBin}" -uninstall || true
  sleep 1
  systemctl stop ${meshSvcName} >/dev/null 2>&1 || true
  systemctl disable ${meshSvcName} >/dev/null 2>&1 || true
  rm -f "${meshSysD}"
  rm -rf "${meshDir}"
  systemctl daemon-reload || true
}

install_go() {
  ARCH=$(uname -m)
  case "$ARCH" in
    x86_64) go_url="https://go.dev/dl/go1.21.6.linux-amd64.tar.gz" ;;
    i386|i686) go_url="https://go.dev/dl/go1.21.6.linux-386.tar.gz" ;;
    aarch64) go_url="https://go.dev/dl/go1.21.6.linux-arm64.tar.gz" ;;
    armv6l) go_url="https://go.dev/dl/go1.21.6.linux-armv6l.tar.gz" ;;
    *) echo "Unsupported architecture"; exit 1 ;;
  esac

  if ! command -v go &>/dev/null; then
    echo "Installing Go..."
    wget -q -O /tmp/go.tar.gz "$go_url"
    tar -C /usr/local -xzf /tmp/go.tar.gz
    export PATH=$PATH:/usr/local/go/bin
  fi
}

agent_compile() {
  echo "Compiling Tactical RMM agent..."
  wget -q -O /tmp/rmmagent.tar.gz "https://github.com/amidaware/rmmagent/archive/refs/heads/master.tar.gz"
  tar -xf /tmp/rmmagent.tar.gz -C /tmp/
  cd /tmp/rmmagent-master || exit 1
  ARCH=$(uname -m)
  case "$ARCH" in
    x86_64) env CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -ldflags "-s -w" -o "${agentBin}" ;;
    i386|i686) env CGO_ENABLED=0 GOOS=linux GOARCH=386 go build -ldflags "-s -w" -o "${agentBin}" ;;
    aarch64) env CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -ldflags "-s -w" -o "${agentBin}" ;;
    armv6l) env CGO_ENABLED=0 GOOS=linux GOARCH=arm go build -ldflags "-s -w" -o "${agentBin}" ;;
    *) echo "Unsupported architecture"; exit 1 ;;
  esac
  cd /tmp
  rm -rf /tmp/rmmagent*
}

install_service() {
  cat <<EOF > "${agentSysD}"
[Unit]
Description=Tactical RMM Linux Agent
[Service]
Type=simple
ExecStart=${agentBin} -m svc
User=root
Group=root
Restart=always
RestartSec=5s
LimitNOFILE=1000000
KillMode=process
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable ${agentSvcName}
  systemctl start ${agentSvcName}
}

main() {
  if [ $EUID -ne 0 ]; then echo "Run as root"; exit 1; fi
  HAS_SYSTEMD=$(ps --no-headers -o comm 1)
  if [ "${HAS_SYSTEMD}" != 'systemd' ]; then echo "Systemd is required"; exit 1; fi
  if [[ $DISPLAY ]]; then echo "Graphical environment detected. Run via SSH"; exit 1; fi

  RemoveOldAgent
  install_go
  agent_compile

  if [[ ${NOMESH} -eq 0 ]]; then
    RemoveMesh
    InstallMesh
    sleep 2
    MESH_NODE_ID=$(env XAUTHORITY=foo DISPLAY=bar "${agentBin}" -m nixmeshnodeid || true)
  fi

  INSTALL_CMD="${agentBin} -m install -api ${apiURL} -client-id ${clientID} -site-id ${siteID} -agent-type ${agentType} -auth ${token}"
  [ -n "${MESH_NODE_ID}" ] && INSTALL_CMD+=" --meshnodeid ${MESH_NODE_ID}"
  [ -n "${proxy}" ] && INSTALL_CMD+=" --proxy ${proxy}"
  [[ ${DEBUG} -eq 1 ]] && INSTALL_CMD+=" --log debug"
  [[ ${INSECURE} -eq 1 ]] && INSTALL_CMD+=" --insecure"

  eval ${INSTALL_CMD}
  install_service
  echo "✅ Installation complete."
}

main
