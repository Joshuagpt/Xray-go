#!/bin/bash

export LANG=en_US.UTF-8
export PATH=/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin:/usr/local/sbin:~/bin

green() { echo -e "\e[1;32m$1\033[0m"; }
yellow() { echo -e "\e[1;33m$1\033[0m"; }
red() { echo -e "\e[1;31m$1\033[0m"; }

[[ $EUID -ne 0 ]] && red "请在 root 用户下运行此脚本！" && exit 1

# Cloudflare 安全代理源（“易分享 easysharing”创建）
GITHUB_PROXY=('https://ess.ieshare.workers.dev/')

download_file() {
    local output_path="$1"
    local official_url="$2"
    
    # 智能文件校验函数
    validate_file() {
        local path="$1"
        [ ! -s "$path" ] && return 1
        
        if [[ "$path" == *.zip ]]; then
            head -c 2 "$path" | grep -q "PK"
        elif [[ "$path" == *.tar.gz ]] || [[ "$path" == *.tgz ]]; then
            # 校验 gzip 魔数 (1f 8b)
            local magic=$(od -An -N2 -tx1 "$path" 2>/dev/null | tr -d ' ')
            [ "$magic" = "1f8b" ]
        else
            local fsize=$(stat -c%s "$path" 2>/dev/null || stat -f%z "$path" 2>/dev/null || echo 0)
            [ "$fsize" -gt 5000000 ]
        fi
    }

    clean_garbage() {
        [ -f "$output_path" ] && rm -f "$output_path"
    }

    # 1. 优先尝试：GitHub 官方源
    echo "连接 GitHub 官方源中..."
    if curl -# -L --connect-timeout 20 --max-time 180 -o "$output_path" "$official_url"; then
        if validate_file "$output_path"; then
            green "下载+校验成功！"
            return 0
        else
            yellow "校验失败，切换至 Cloudflare 安全代理..."
            clean_garbage
        fi
    else
        yellow "连接超时，切换至 Cloudflare 安全代理..."
        clean_garbage
    fi
    
    # 2. 备选尝试：Cloudflare 安全代理源
    for proxy in "${GITHUB_PROXY[@]}"; do
        local proxy_url="${proxy}${official_url}"
        if curl -# -L --connect-timeout 30 --max-time 240 -o "$output_path" "$proxy_url"; then
            if validate_file "$output_path"; then
                green "下载+校验成功！"
                return 0
            else
                yellow "校验失败，已清除残留..."
                clean_garbage
            fi
        fi
    done

    # 3. 全部失败
    red "下载或校验失败，请检查网络，稍后再试！"
    clean_garbage
    return 1
}

# ==============================================================================
# 1. 解析一键部署指令参数
# ==============================================================================
ENABLE_HY2=false
HY2_PORT_ARG=""
HY2_DOMAIN=""
HY2_API=""
HY2_PASSWORD_ARG=""

ENABLE_XHTTP_H2=false
XHTTP_H2_PORT_ARG=""
ENABLE_XHTTP_H3=false
XHTTP_H3_PORT_ARG=""
XHTTP_DOMAIN=""
XHTTP_API=""

ARGO_PROTOCOL="http2"
ARGO_PORT="8001"
ARGO_DOMAIN=""
ARGO_TOKEN=""
UUID_ARG=""
ARGO_CONNECTIONS_ARG=""

ENABLE_REALITY=false
REALITY_PORT_ARG=""
REALITY_DEST="addons.mozilla.org"

for arg in "$@"; do
    # 自动过滤双引号、单引号，保留等号用于精准截取
    clean_arg="${arg//\"/}"
    clean_arg="${clean_arg//\'/}"
    
    case "$clean_arg" in
        hy2-domain*)
            val="${clean_arg#hy2-domain}"
            HY2_DOMAIN="${val#=}"
            ;;
        hy2-api*)
            val="${clean_arg#hy2-api}"
            HY2_API="${val#=}"
            ;;
        hy2-password*)
            val="${clean_arg#hy2-password}"
            HY2_PASSWORD_ARG="${val#=}"
            ;;
        hy2*)
            ENABLE_HY2=true
            val="${clean_arg#hy2}"
            HY2_PORT_ARG="${val#=}"
            ;;
        xhttp-h2*)
            ENABLE_XHTTP_H2=true
            val="${clean_arg#xhttp-h2}"
            XHTTP_H2_PORT_ARG="${val#=}"
            ;;
        xhttp-h3*)
            ENABLE_XHTTP_H3=true
            val="${clean_arg#xhttp-h3}"
            XHTTP_H3_PORT_ARG="${val#=}"
            ;;
        xhttp-domain*)
            val="${clean_arg#xhttp-domain}"
            XHTTP_DOMAIN="${val#=}"
            ;;
        xhttp-api*)
            val="${clean_arg#xhttp-api}"
            XHTTP_API="${val#=}"
            ;;
        argo-protocol*)
            val="${clean_arg#argo-protocol}"
            ARGO_PROTOCOL="${val#=}"
            ;;
        argo-port*)
            val="${clean_arg#argo-port}"
            ARGO_PORT="${val#=}"
            ;;
        argo-domain*)
            val="${clean_arg#argo-domain}"
            ARGO_DOMAIN="${val#=}"
            ;;
        argo-token*)
            val="${clean_arg#argo-token}"
            ARGO_TOKEN="${val#=}"
            ;;
        argo-connections*)
            val="${clean_arg#argo-connections}"
            ARGO_CONNECTIONS_ARG="${val#=}"
            ;;
        uuid*)
            val="${clean_arg#uuid}"
            UUID_ARG="${val#=}"
            ;;
        reality-dest*)
            ENABLE_REALITY=true
            val="${clean_arg#reality-dest}"
            val="${val#=}"
            [ -n "$val" ] && REALITY_DEST="$val"
            ;;
        reality-port*)
            ENABLE_REALITY=true
            val="${clean_arg#reality-port}"
            REALITY_PORT_ARG="${val#=}"
            ;;
    esac
done

# 端口分配辅助函数（支持随机生成与防冲突）
USED_PORTS=()
get_free_port() {
    local input="$1"
    local port=""
    if [[ "$input" =~ ^[0-9]+$ ]]; then
        port="$input"
    else
        while : ; do
            port=$(shuf -i 10000-65000 -n 1)
            local conflict=false
            for p in "${USED_PORTS[@]}"; do
                [ "$p" = "$port" ] && conflict=true && break
            done
            [ "$conflict" = false ] && break
        done
    fi
    USED_PORTS+=("$port")
    echo "$port"
}

# 计算各协议启用状态与端口
enable_hy2=false
if [ "$ENABLE_HY2" = true ]; then
    if [ -z "$HY2_DOMAIN" ] || [ -z "$HY2_API" ]; then
        red "错误：Hysteria2 缺少必填参数（hy2-domain / hy2-api），部署已中止！"
        exit 1
    fi
    enable_hy2=true
    hy2_port=$(get_free_port "$HY2_PORT_ARG")
fi

# 2. 严格校验 Argo 隧道必填参数
enable_argo=false
if [ -n "$ARGO_DOMAIN" ] || [ -n "$ARGO_TOKEN" ]; then
    if [ -z "$ARGO_PORT" ] || [ -z "$ARGO_DOMAIN" ] || [ -z "$ARGO_TOKEN" ] || [ -z "$ARGO_PROTOCOL" ]; then
        red "错误：xHTTP Argo 缺少必填参数（port/domain/token），部署已中止！"
        exit 1
    fi
    enable_argo=true
    USED_PORTS+=("$ARGO_PORT")
fi

enable_xhttp_direct=false
if [ "$ENABLE_XHTTP_H2" = true ] || [ "$ENABLE_XHTTP_H3" = true ]; then
    enable_xhttp_direct=true
    [ "$ENABLE_XHTTP_H2" = true ] && xhttp_h2_port=$(get_free_port "$XHTTP_H2_PORT_ARG")
    [ "$ENABLE_XHTTP_H3" = true ] && xhttp_h3_port=$(get_free_port "$XHTTP_H3_PORT_ARG")
fi

reality_port=""
if [ "$ENABLE_REALITY" = true ]; then
    reality_port=$(get_free_port "$REALITY_PORT_ARG")
fi

if [ "$enable_hy2" = false ] && [ "$enable_xhttp_direct" = false ] && [ "$enable_argo" = false ] && [ "$ENABLE_REALITY" = false ]; then
    yellow "提示：未检测到有效协议及变量，脚本未启动！"
    exit 0
fi

# ==============================================================================
# 2. 环境初始化与依赖安装
# ==============================================================================
work_dir="/etc/xray"
HY2_DIR="/usr/local/hysteria"
HY2_CERT_DIR="/root/easyshare/hy2"
XHTTP_CERT_DIR="/root/easyshare/xhttp"

systemctl stop xray 2>/dev/null || rc-service xray stop 2>/dev/null || true
systemctl stop hysteria 2>/dev/null || rc-service hysteria stop 2>/dev/null || true
pkill -9 -f "/usr/local/hysteria/hysteria" 2>/dev/null || true
pkill -9 -f "/usr/local/singbox_naive/sing-box" 2>/dev/null || true
pkill -9 -f cloudflared 2>/dev/null || true

green "正在初始化环境与安装必要依赖，请耐心等待..."
if command -v apt >/dev/null 2>&1; then
    apt update -y >/dev/null 2>&1
    apt install -y curl wget unzip tar openssl iptables coreutils socat jq >/dev/null 2>&1
elif command -v yum >/dev/null 2>&1; then
    yum install -y curl wget unzip tar openssl iptables coreutils socat jq >/dev/null 2>&1
elif command -v apk >/dev/null 2>&1; then
    apk update >/dev/null 2>&1
    apk add --no-cache bash curl wget unzip tar openssl iptables coreutils socat jq gcompat libc6-compat >/dev/null 2>&1
else
    yellow "未识别的系统包管理器，无法自动安装依赖！"
    exit 1
fi

for cmd in curl unzip tar openssl; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        red "错误：系统缺少必要组件 [$cmd]，请手动安装后重试！"
        exit 1
    fi
done

ARCH_RAW=$(uname -m)
case "${ARCH_RAW}" in
    'x86_64' | 'amd64') ARCH='64'; GO_ARCH='amd64' ;;
    'aarch64' | 'arm64') ARCH='arm64-v8a'; GO_ARCH='arm64' ;;
    *) ARCH='64'; GO_ARCH='amd64' ;;
esac

# ==============================================================================
# 3. 公共 ACME 证书申请函数 (Cloudflare DNS-01)
# ==============================================================================
issue_cf_cert() {
    local domain="$1"
    local token="$2"
    local dest_dir="$3"
    
    mkdir -p "$dest_dir"
    green "正在为域名 [${domain}] 通过 Cloudflare DNS-01 申请 SSL 证书..."
    export CF_Token="${token}"
    
    local acme_home="/root/.acme.sh"
    if [ ! -f "$acme_home/acme.sh" ]; then
        echo "正在安装 acme.sh..."
        curl -# -L --connect-timeout 20 https://get.acme.sh | sh -s email=admin@${domain} --nocron >/dev/null 2>&1
    fi
    if [ ! -f "$acme_home/acme.sh" ]; then
        rm -rf /tmp/acme.sh-master
        download_file "/tmp/acme.zip" "https://github.com/acmesh-official/acme.sh/archive/refs/heads/master.zip"
        unzip -qo /tmp/acme.zip -d /tmp/ && rm -f /tmp/acme.zip
        (cd /tmp/acme.sh-master && ./acme.sh --install --home "$acme_home" --nocron --accountemail "admin@${domain}" >/dev/null 2>&1)
        rm -rf /tmp/acme.sh-master
    fi
    if [ ! -f "$acme_home/acme.sh" ]; then
        red "错误：acme.sh 安装失败，请检查网络，稍后再试！"
        exit 1
    fi
    
    "$acme_home/acme.sh" --set-default-ca --server letsencrypt >/dev/null 2>&1
    "$HOME/.acme.sh/acme.sh" --issue --dns dns_cf -d "${domain}" --force || {
        red "错误：[${domain}] 证书申请失败，请检查 DNS & API 设置；若触发次数限制，请更换域名再试！"
        exit 1
    }
    
    "$HOME/.acme.sh/acme.sh" --install-cert -d "${domain}" \
        --cert-file "${dest_dir}/cert.crt" \
        --key-file "${dest_dir}/private.key" \
        --fullchain-file "${dest_dir}/fullchain.cer" \
        --reloadcmd "rc-service xray restart 2>/dev/null; rc-service hysteria restart 2>/dev/null; systemctl restart xray hysteria >/dev/null 2>&1" >/dev/null 2>&1
        
    [[ ! -f "${dest_dir}/fullchain.cer" ]] && red "错误：证书安装至 ${dest_dir} 失败！" && exit 1
    green "域名 [${domain}] 证书申请并配置成功！"
}

# ==============================================================================
# 4. 部署 Hysteria2（官方核心）
# ==============================================================================
if [ "$enable_hy2" = true ]; then
    yellow "---> 开始部署 Hysteria2 (官方核心)..."
    mkdir -p "${HY2_DIR}"

    # 密码：优先使用传入值，否则生成并持久化
    hy2_pass_file="${HY2_DIR}/password"
    if [ -n "$HY2_PASSWORD_ARG" ]; then
        hy2_password="$HY2_PASSWORD_ARG"
        echo "$hy2_password" > "$hy2_pass_file"
    elif [ -f "$hy2_pass_file" ]; then
        hy2_password=$(cat "$hy2_pass_file")
    else
        hy2_password=$(cat /proc/sys/kernel/random/uuid | tr -d '-' | cut -c 1-16)
        echo "$hy2_password" > "$hy2_pass_file"
    fi
    chmod 600 "$hy2_pass_file"

    # Cloudflare DNS-01 申请证书
    issue_cf_cert "$HY2_DOMAIN" "$HY2_API" "$HY2_CERT_DIR"

    # 下载官方 Hysteria2 二进制
    case "${GO_ARCH}" in
        amd64) HY2_BIN_ARCH="amd64" ;;
        arm64) HY2_BIN_ARCH="arm64" ;;
        *) HY2_BIN_ARCH="amd64" ;;
    esac
    echo "正在下载 Hysteria2 官方核心 (linux-${HY2_BIN_ARCH})..."
    download_file "${HY2_DIR}/hysteria" "https://github.com/apernet/hysteria/releases/latest/download/hysteria-linux-${HY2_BIN_ARCH}" || exit 1
    chmod +x "${HY2_DIR}/hysteria"

    # 写入服务端配置
    cat > "${HY2_DIR}/config.yaml" << EOF
listen: :${hy2_port}

tls:
  cert: ${HY2_CERT_DIR}/fullchain.cer
  key: ${HY2_CERT_DIR}/private.key

auth:
  type: password
  password: ${hy2_password}

masquerade:
  type: proxy
  proxy:
    url: https://www.bing.com
    rewriteHost: true
EOF
    chmod 600 "${HY2_DIR}/config.yaml"

    # systemd / OpenRC
    if pidof systemd >/dev/null 2>&1 || [ -d /etc/systemd/system ]; then
        cat > /etc/systemd/system/hysteria.service << EOF
[Unit]
Description=Hysteria2 Server
After=network.target nss-lookup.target

[Service]
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
ExecStart=${HY2_DIR}/hysteria server -c ${HY2_DIR}/config.yaml
Restart=on-failure
RestartSec=5
LimitNOFILE=infinity

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload
        systemctl enable --now hysteria >/dev/null 2>&1
        green "已启动 Hysteria2 服务..."
    else
        cat > /etc/init.d/hysteria << 'EOF'
#!/sbin/openrc-run
description="Hysteria2 Server"
command="/usr/local/hysteria/hysteria"
command_args="server -c /usr/local/hysteria/config.yaml"
pidfile="/run/hysteria.pid"
command_background="yes"

depend() {
    need net
}
EOF
        chmod +x /etc/init.d/hysteria
        rc-update add hysteria default
        rc-service hysteria restart
        green "已启动 Hysteria2 服务 (OpenRC)..."
    fi
fi

# ==============================================================================
# 5. 部署 Xray-core (xHTTP直连 / xHTTP-Argo / Reality)
# ==============================================================================
enable_xray=false
if [ "$enable_xhttp_direct" = true ] || [ "$enable_argo" = true ] || [ "$ENABLE_REALITY" = true ]; then
    enable_xray=true
    mkdir -p "${work_dir}"
   
    # 处理 xHTTP 直连证书（域名+API 证书 vs 自签证书）
    xhttp_use_acme=false
    if [ "$enable_xhttp_direct" = true ]; then
        if [ -n "$XHTTP_DOMAIN" ] && [ -n "$XHTTP_API" ]; then
            yellow "---> 开始部署 XHTTP (Xray-core)..."
            issue_cf_cert "$XHTTP_DOMAIN" "$XHTTP_API" "$XHTTP_CERT_DIR"
            xhttp_cert_file="${XHTTP_CERT_DIR}/fullchain.cer"
            xhttp_key_file="${XHTTP_CERT_DIR}/private.key"
            xhttp_sni="$XHTTP_DOMAIN"
            xhttp_insecure="0"
            xhttp_use_acme=true
        else
            echo "xHTTP 未填写有效域名与 API，将使用自签证书..."
            openssl ecparam -genkey -name prime256v1 -out "${work_dir}/private.key"
            openssl req -new -x509 -days 3650 -key "${work_dir}/private.key" -out "${work_dir}/cert.pem" -subj "/CN=bing.com"
            xhttp_cert_file="${work_dir}/cert.pem"
            xhttp_key_file="${work_dir}/private.key"
            xhttp_sni="bing.com"
            xhttp_insecure="1"
        fi
    fi
    
if [ "$enable_argo" = true ]; then
        echo "正在下载 Cloudflared..."
        download_file "${work_dir}/cloudflared" "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${GO_ARCH}" || exit 1
        chmod +x "${work_dir}/cloudflared"
    fi
 echo "正在下载 Xray-core..."
    download_file "${work_dir}/xray.zip" "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${ARCH}.zip" || exit 1
    unzip -qo "${work_dir}/xray.zip" -d "${work_dir}/" && rm -f "${work_dir}/xray.zip"
    chmod +x "${work_dir}/xray"
    
    if [ -n "$UUID_ARG" ]; then
        uuid="$UUID_ARG"
    else
        uuid=$(cat /proc/sys/kernel/random/uuid)
    fi
    xhttp_h2_path="${uuid}-xh2"
    xhttp_h3_path="${uuid}-xh3"
    argo_path="${uuid}-argo"

# 启动 Cloudflared 服务（已适配 systemd 与 OpenRC 双系统）
    if [ "$enable_argo" = true ]; then
        argo_connections="1"
        argo_proto_lower=$(echo "$ARGO_PROTOCOL" | tr '[:upper:]' '[:lower:]')
        [ "$argo_proto_lower" = "http2" ] && argo_connections="4"
        # 自定义连接数优先
        if [ -n "$ARGO_CONNECTIONS_ARG" ]; then
            if [[ "$ARGO_CONNECTIONS_ARG" =~ ^[1-9][0-9]*$ ]]; then
                argo_connections="$ARGO_CONNECTIONS_ARG"
            else
                red "错误：argo-connections 必须是正整数！"
                exit 1
            fi
        fi

    yellow "---> 启用 xHTTP + Argo 固定隧道 (协议: ${ARGO_PROTOCOL}, 连接数: ${argo_connections})..."
        
        if pidof systemd >/dev/null 2>&1 || [ -d /etc/systemd/system ]; then
            cat <<EOF > /etc/systemd/system/cloudflared.service
[Unit]
Description=Cloudflare Tunnels Service
After=network.target

[Service]
TimeoutStartSec=0
Type=simple
ExecStart=${work_dir}/cloudflared tunnel --no-autoupdate --retries 5 --grace-period 1s --protocol ${ARGO_PROTOCOL} --ha-connections ${argo_connections} run --token ${ARGO_TOKEN}
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
            systemctl daemon-reload
            systemctl enable --now cloudflared >/dev/null 2>&1
        else
            cat > /etc/init.d/cloudflared << EOF
#!/sbin/openrc-run
description="Cloudflare Tunnels Service"
command="${work_dir}/cloudflared"
command_args="tunnel --no-autoupdate --retries 5 --grace-period 1s --protocol ${ARGO_PROTOCOL} --ha-connections ${argo_connections} run --token ${ARGO_TOKEN}"
pidfile="/run/cloudflared.pid"
command_background="yes"

depend() {
    need net
}
EOF
            chmod +x /etc/init.d/cloudflared
            rc-update add cloudflared default >/dev/null 2>&1
            rc-service cloudflared restart
        fi
    fi

    # 生成 Reality 密钥对
    if [ "$ENABLE_REALITY" = true ]; then
       yellow "---> 开始部署 VLESS TCP Reality Vision..."
        key_pair=$("${work_dir}/xray" x25519)
        private_key_x=$(echo "$key_pair" | awk -F':' '/PrivateKey/ {print $2}' | xargs)
        public_key_x=$(echo "$key_pair" | awk -F':' '/Password/ {print $2}' | xargs)
        short_id_x=$(date +%s%N | sha256sum | cut -c 1-8)
    fi

    inbounds_arr=()

    # 4.1 Reality Inbound
    if [ "$ENABLE_REALITY" = true ]; then
        inbounds_arr+=( "{
      \"tag\": \"tcp-reality\",
      \"listen\": \"::\",
      \"port\": $reality_port,
      \"protocol\": \"vless\",
      \"settings\": {
        \"clients\": [{\"id\": \"$uuid\", \"flow\": \"xtls-rprx-vision\"}],
        \"decryption\": \"none\"
      },
      \"streamSettings\": {
        \"network\": \"tcp\",
        \"security\": \"reality\",
        \"realitySettings\": {
          \"fingerprint\": \"chrome\",
          \"target\": \"$REALITY_DEST:443\",
          \"serverNames\": [\"$REALITY_DEST\"],
          \"privateKey\": \"$private_key_x\",
          \"shortIds\": [\"$short_id_x\"]
        }
      },
      \"sniffing\": {\"enabled\": true, \"destOverride\": [\"http\", \"tls\", \"quic\"], \"metadataOnly\": false}
    }" )
    fi

    # 4.2 xHTTP-H2 直连 Inbound
    if [ "$ENABLE_XHTTP_H2" = true ]; then
        inbounds_arr+=( "{
      \"tag\": \"xhttp-h2\",
      \"listen\": \"::\",
      \"port\": $xhttp_h2_port,
      \"protocol\": \"vless\",
      \"settings\": {
        \"clients\": [{\"id\": \"$uuid\", \"flow\": \"\"}],
        \"decryption\": \"none\"
      },
      \"streamSettings\": {
        \"network\": \"xhttp\",
        \"security\": \"tls\",
        \"xhttpSettings\": {
          \"mode\": \"auto\",
          \"path\": \"/$xhttp_h2_path\"
        },
        \"tlsSettings\": {
          \"alpn\": [\"h2\", \"http/1.1\"],
          \"certificates\": [{\"certificateFile\": \"$xhttp_cert_file\", \"keyFile\": \"$xhttp_key_file\"}]
        }
      },
      \"sniffing\": {\"enabled\": true, \"destOverride\": [\"http\", \"tls\", \"quic\"], \"metadataOnly\": false}
    }" )
    fi

    # 4.3 xHTTP-H3 直连 Inbound
    if [ "$ENABLE_XHTTP_H3" = true ]; then
        inbounds_arr+=( "{
      \"tag\": \"xhttp-h3\",
      \"listen\": \"::\",
      \"port\": $xhttp_h3_port,
      \"protocol\": \"vless\",
      \"settings\": {
        \"clients\": [{\"id\": \"$uuid\", \"flow\": \"\"}],
        \"decryption\": \"none\"
      },
      \"streamSettings\": {
        \"network\": \"xhttp\",
        \"security\": \"tls\",
        \"xhttpSettings\": {
          \"mode\": \"auto\",
          \"path\": \"/$xhttp_h3_path\"
        },
        \"tlsSettings\": {
          \"alpn\": [\"h3\"],
          \"certificates\": [{\"certificateFile\": \"$xhttp_cert_file\", \"keyFile\": \"$xhttp_key_file\"}]
        }
      },
      \"sniffing\": {\"enabled\": true, \"destOverride\": [\"http\", \"tls\", \"quic\"], \"metadataOnly\": false}
    }" )
    fi

    # 4.4 xHTTP-Argo Inbound
    if [ "$enable_argo" = true ]; then
        inbounds_arr+=( "{
      \"tag\": \"xhttp-argo\",
      \"listen\": \"127.0.0.1\",
      \"port\": $ARGO_PORT,
      \"protocol\": \"vless\",
      \"settings\": {
        \"clients\": [{\"id\": \"$uuid\"}],
        \"decryption\": \"none\"
      },
      \"streamSettings\": {
        \"network\": \"xhttp\",
        \"security\": \"none\",
        \"xhttpSettings\": {
          \"path\": \"/$argo_path\",
          \"mode\": \"auto\"
        }
      },
      \"sniffing\": {\"enabled\": true, \"destOverride\": [\"http\", \"tls\", \"quic\"], \"metadataOnly\": false}
    }" )
    fi

    inbounds_json=$(IFS=,; echo "${inbounds_arr[*]}")

    cat > "${work_dir}/config.json" << EOF
{
  "log": {
    "loglevel": "warning",
    "error": "${work_dir}/xray.log"
  },
  "inbounds": [
    $inbounds_json
  ],
  "outbounds": [
    {
      "tag": "direct",
      "protocol": "freedom"
    }
  ]
}
EOF

    # 启动 Xray 服务
    if pidof systemd >/dev/null 2>&1 || [ -d /etc/systemd/system ]; then
        green "已启动 Xray-core 服务..."
        cat > /etc/systemd/system/xray.service << EOF
[Unit]
Description=Xray Service
After=network.target nss-lookup.target

[Service]
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
ExecStart=${work_dir}/xray run -config ${work_dir}/config.json
Restart=on-failure
RestartSec=10
LimitNOFILE=infinity

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload
        systemctl enable --now xray
    else
        green "已启动 Xray-core 服务 (OpenRC)..."
        cat > /etc/init.d/xray << 'EOF'
#!/sbin/openrc-run
description="Xray Service"
command="/etc/xray/xray"
command_args="run -config /etc/xray/config.json"
pidfile="/run/xray.pid"
command_background="yes"

depend() {
    need net
}
EOF
        chmod +x /etc/init.d/xray
        rc-update add xray default
        rc-service xray restart
    fi
fi

# ==============================================================================
# 6. 统一防火墙放行
# ==============================================================================
for p in "$hy2_port" "$xhttp_h2_port" "$xhttp_h3_port" "$reality_port"; do
    [ -z "$p" ] && continue
    if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
        ufw allow $p/tcp >/dev/null 2>&1
        ufw allow $p/udp >/dev/null 2>&1
    fi
    if command -v iptables >/dev/null 2>&1; then
        if iptables -L >/dev/null 2>&1; then
            iptables -I INPUT -p tcp --dport $p -j ACCEPT 2>/dev/null
            iptables -I INPUT -p udp --dport $p -j ACCEPT 2>/dev/null
        else
            yellow "提示：检测到 iptables 命令但内核模块未加载，已跳过防火墙规则插入（若遇连接失败请检查云服务器安全组）。"
        fi
    fi
    if command -v ip6tables >/dev/null 2>&1; then
        ip6tables -I INPUT -p tcp --dport $p -j ACCEPT 2>/dev/null
        ip6tables -I INPUT -p udp --dport $p -j ACCEPT 2>/dev/null
    fi
done

# ==============================================================================
# 7. 获取 IP / GeoIP 并生成全协议节点输出
# ==============================================================================
echo "获取服务器 IP 与节点信息中..."
echo "------------------------------------------------------------------------------------------"
raw_ip=$(curl -4 -sm 2 ip.sb || curl -6 -sm 2 ip.sb)
if [[ "$raw_ip" =~ : ]]; then
    server_ip="[$raw_ip]"
else
    server_ip="$raw_ip"
fi

declare -A sc=([A]=ᴀ [B]=ʙ [C]=ᴄ [D]=ᴅ [E]=ᴇ [F]=ꜰ [G]=ɢ [H]=ʜ [I]=ɪ [J]=ᴊ [K]=ᴋ [L]=ʟ [M]=ᴍ [N]=ɴ [O]=ᴏ [P]=ᴘ [Q]=ꞯ [R]=ʀ [S]=ꜱ [T]=ᴛ [U]=ᴜ [V]=ᴠ [W]=ᴡ [X]=x [Y]=ʏ [Z]=ᴢ)

uc=$(curl -sm 3 "https://ipinfo.io/country" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')
if [ -z "$uc" ] || [ ${#uc} -ne 2 ]; then
    uc=$(curl -sm 3 "https://api.ip.sb/geoip" | grep -o '"country_code":"[^"]*"' | cut -d'"' -f4 | tr '[:lower:]' '[:upper:]')
fi

isp="${sc[${uc:0:1}]}${sc[${uc:1:1}]}"
[[ -z "$isp" ]] && isp="ɴᴅ"

ESS="ᴇꜱꜱ"
cfip_h2="www.visa.com.hk"
cfip_h3="www.teamviewer.com"
cfport="443"

# 1. Hysteria2 输出
if [ "$enable_hy2" = true ]; then
    green "[Hysteria2] 官方核心节点 (支持 v2rayN / Hiddify / Karing / NekoBox / Clash Meta)："
    echo -e "\e[1;33mhysteria2://${hy2_password}@${HY2_DOMAIN}:${hy2_port}/?sni=${HY2_DOMAIN}&insecure=0#${isp}%20Hysteria2%20${ESS}\e[0m"
    echo "------------------------------------------------------------------------------------------"
fi

if [ "$enable_xray" = true ]; then
    xhttp_connect_host="$server_ip"
    [ "$xhttp_use_acme" = true ] && xhttp_connect_host="$XHTTP_DOMAIN"

    # 2. xHTTP 直连输出
    if [ "$ENABLE_XHTTP_H2" = true ] || [ "$ENABLE_XHTTP_H3" = true ]; then
        green "[Xray-core] xHTTP 直连节点 (支持 v2rayN / Hiddify / Karing / NekoBox)："
        [ "$ENABLE_XHTTP_H2" = true ] && echo -e "\e[1;33mvless://${uuid}@${xhttp_connect_host}:${xhttp_h2_port}?encryption=none&security=tls&sni=${xhttp_sni}&alpn=h2&fp=chrome&type=xhttp&mode=auto&path=/${xhttp_h2_path}&allowInsecure=${xhttp_insecure}#${isp}%20XHTTP-H2%20${ESS}\e[0m"
        [ "$ENABLE_XHTTP_H3" = true ] && echo -e "\e[1;33mvless://${uuid}@${xhttp_connect_host}:${xhttp_h3_port}?encryption=none&security=tls&sni=${xhttp_sni}&alpn=h3&fp=chrome&type=xhttp&mode=auto&path=/${xhttp_h3_path}&allowInsecure=${xhttp_insecure}#${isp}%20XHTTP-H3%20${ESS}\e[0m"
        echo "------------------------------------------------------------------------------------------"
    fi
    
    # 3. xHTTP Argo 隧道输出
    if [ "$enable_argo" = true ]; then
        green "[Xray-core] xHTTP Argo 隧道节点 (支持 v2rayN / Hiddify / Karing / NekoBox)："
        echo -e "\e[1;33mvless://${uuid}@${cfip_h2}:${cfport}?encryption=none&security=tls&alpn=h2&sni=${ARGO_DOMAIN}&fp=chrome&type=xhttp&mode=auto&host=${ARGO_DOMAIN}&path=/${argo_path}#${isp}%20Argo-H2%20${ESS}\e[0m"
        echo -e "\e[1;33mvless://${uuid}@${cfip_h3}:${cfport}?encryption=none&security=tls&alpn=h3&sni=${ARGO_DOMAIN}&fp=chrome&type=xhttp&mode=auto&host=${ARGO_DOMAIN}&path=/${argo_path}#${isp}%20Argo-H3%20${ESS}\e[0m"
        echo "------------------------------------------------------------------------------------------"
    fi

    # 4. VLESS TCP Reality Vision 输出
    if [ "$ENABLE_REALITY" = true ]; then
        green "[Xray-core] VLESS TCP Reality Vision 节点 (支持 v2rayN / Hiddify / Karing / NekoBox)："
        echo -e "\e[1;33mvless://${uuid}@${server_ip}:${reality_port}?encryption=none&security=reality&sni=${REALITY_DEST}&fp=chrome&pbk=${public_key_x}&sid=${short_id_x}&type=tcp&flow=xtls-rprx-vision#${isp}%20Reality-Vision%20${ESS}\e[0m"
        echo "------------------------------------------------------------------------------------------"
    fi
fi

# ==============================================================================
# 8. 自动配置跨平台证书续期定时任务 (Cron)
# ==============================================================================
# 【只有当 Hysteria2 启用（100%绑定 acme）或者 xHTTP 直连确实成功调用了 acme 申请时才执行
if [ "$enable_hy2" = true ] || [ "$xhttp_use_acme" = true ]; then
    
    if ! command -v crontab >/dev/null 2>&1; then
        if command -v apt >/dev/null 2>&1; then
            apt install -y cron >/dev/null 2>&1 || true
        elif command -v yum >/dev/null 2>&1; then
            yum install -y cronie >/dev/null 2>&1 || true
        elif command -v apk >/dev/null 2>&1; then
            apk add --no-cache dcron >/dev/null 2>&1 || true
            if [ -d /run/openrc ]; then
                rc-update add crond default 2>/dev/null || true
                rc-service crond start 2>/dev/null || true
            else
                crond -b 2>/dev/null || true
            fi
        fi
    fi

    if command -v crontab >/dev/null 2>&1; then
        (crontab -l 2>/dev/null | grep -q "acme.sh") || {
            (crontab -l 2>/dev/null; echo "0 3 * * * \"/root/.acme.sh\"/acme.sh --cron --home \"/root/.acme.sh\" > /dev/null 2>&1") | crontab -
        }
        green "DNS-01 证书 cron 任务运行中（每日凌晨 3 点检查，到期前30天将完成自动续期）..."
        echo "一键查询定时任务状态 & 证书有效期："
        yellow "crontab -l && '/root/.acme.sh/acme.sh' --cron --home '/root/.acme.sh'"
    else
        yellow "提示：当前系统未检测到 crontab 工具，已跳过自动续期任务配置。"
    fi
    echo "=========================================================================================="
fi
echo "一键卸载 (如需移除 Xray-go，请执行)："
yellow "bash <(curl -Ls https://raw.githubusercontent.com/Joshuagpt/Xray-go/main/uninstall.sh)"
