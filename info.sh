#!/bin/bash

green() { echo -e "\e[1;32m$1\033[0m"; }
yellow() { echo -e "\e[1;33m$1\033[0m"; }
red() { echo -e "\e[1;31m$1\033[0m"; }

ARGO_DOMAIN_FILE="/etc/xray/argo_domain"
HY2_CONF="/usr/local/hysteria/config.yaml"
HY2_PASS_FILE="/usr/local/hysteria/password"
HY2_CERT="/root/easyshare/hy2/fullchain.cer"
XRAY_CONF="/etc/xray/config.json"

# 1. 若传入了域名参数，则保存固定 Argo 域名
if [ -n "$1" ]; then
    mkdir -p /etc/xray
    echo "$1" | tr -d "[:space:]" > "$ARGO_DOMAIN_FILE"
    chmod 600 "$ARGO_DOMAIN_FILE"
    green "已保存固定 Argo 域名: $(cat "$ARGO_DOMAIN_FILE")"
fi

if [ ! -f "$HY2_CONF" ] && [ ! -f "$XRAY_CONF" ]; then
    red "未检测到任何已部署的节点配置！"
    exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
    red "缺少 jq 工具，请先安装 jq（如 apt install -y jq 或 apk add jq）后再查询。"
    exit 1
fi

echo "正在查询已部署节点信息..."
echo "------------------------------------------------------------------------------------------"

raw_ip=$(curl -4 -sm 2 ip.sb || curl -6 -sm 2 ip.sb)
[[ "$raw_ip" =~ : ]] && server_ip="[$raw_ip]" || server_ip="$raw_ip"

uc=$(curl -sm 3 "https://ipinfo.io/country" | tr -d "[:space:]" | tr "[:lower:]" "[:upper:]")
if [ -z "$uc" ] || [ ${#uc} -ne 2 ]; then
    uc=$(curl -sm 3 "https://api.ip.sb/geoip" | grep -o "\"country_code\":\"[^\"]*\"" | cut -d"\"" -f4 | tr "[:lower:]" "[:upper:]")
fi

isp=$(echo "$uc" | sed "y/ABCDEFGHIJKLMNOPQRSTUVWXYZ/ᴀʙᴄᴅᴇꜰɢʜɪᴊᴋʟᴍɴᴏᴘꞯʀꜱᴛᴜᴠᴡxʏᴢ/")
[[ -z "$isp" ]] && isp="ɴᴅ"
ESS="ᴇꜱꜱ"

# 2. Hysteria2 节点
if [ -f "$HY2_CONF" ]; then
    hy2_domain=$(openssl x509 -in "$HY2_CERT" -noout -subject 2>/dev/null | sed -n "s/.*CN *= *\([^,]*\).*/\1/p" | xargs)
    hy2_password=$(cat "$HY2_PASS_FILE" 2>/dev/null | tr -d "[:space:]")
    hy2_port=$(grep -E "^listen:" "$HY2_CONF" 2>/dev/null | sed -E "s/.*:([0-9]+).*/\1/")

    if [ -n "$hy2_password" ] && [ -n "$hy2_domain" ] && [ -n "$hy2_port" ]; then
        green "[Hysteria2] 官方核心节点 (支持 v2rayN / Hiddify / Karing / NekoBox / Clash Meta)："
        yellow "hysteria2://${hy2_password}@${hy2_domain}:${hy2_port}/?sni=${hy2_domain}&insecure=0#${isp}%20Hysteria2%20${ESS}"
        echo "------------------------------------------------------------------------------------------"
    fi
fi

# 3. Xray-core 节点
if [ -f "$XRAY_CONF" ]; then
    uuid=$(jq -r ".inbounds[0].settings.clients[0].id // empty" "$XRAY_CONF")

    # 3.1 xHTTP 直连
    xh2_port=$(jq -r ".inbounds[] | select(.tag==\"xhttp-h2\") | .port // empty" "$XRAY_CONF")
    xh3_port=$(jq -r ".inbounds[] | select(.tag==\"xhttp-h3\") | .port // empty" "$XRAY_CONF")
    if [ -n "$xh2_port" ] || [ -n "$xh3_port" ]; then
        cert_file=$(jq -r ".inbounds[] | select(.tag==\"xhttp-h2\" or .tag==\"xhttp-h3\") | .streamSettings.tlsSettings.certificates[0].certificateFile" "$XRAY_CONF" | head -n 1)
        xhttp_sni=$(openssl x509 -in "$cert_file" -noout -subject 2>/dev/null | sed -n "s/.*CN *= *\([^,]*\).*/\1/p" | xargs)
        if [[ "$cert_file" == *"/easyshare/xhttp/"* ]]; then
            xhttp_host="$xhttp_sni"
            xhttp_insecure="0"
        else
            xhttp_host="$server_ip"
            xhttp_insecure="1"
        fi
        green "[Xray-core] xHTTP 直连节点 (支持 v2rayN / Hiddify / Karing / NekoBox)："
        if [ -n "$xh2_port" ]; then
            xh2_path=$(jq -r ".inbounds[] | select(.tag==\"xhttp-h2\") | .streamSettings.xhttpSettings.path" "$XRAY_CONF")
            yellow "vless://${uuid}@${xhttp_host}:${xh2_port}?encryption=none&security=tls&sni=${xhttp_sni}&alpn=h2&fp=chrome&type=xhttp&mode=auto&path=${xh2_path}&allowInsecure=${xhttp_insecure}#${isp}%20XHTTP-H2%20${ESS}"
        fi
        if [ -n "$xh3_port" ]; then
            xh3_path=$(jq -r ".inbounds[] | select(.tag==\"xhttp-h3\") | .streamSettings.xhttpSettings.path" "$XRAY_CONF")
            yellow "vless://${uuid}@${xhttp_host}:${xh3_port}?encryption=none&security=tls&sni=${xhttp_sni}&alpn=h3&fp=chrome&type=xhttp&mode=auto&path=${xh3_path}&allowInsecure=${xhttp_insecure}#${isp}%20XHTTP-H3%20${ESS}"
        fi
        echo "------------------------------------------------------------------------------------------"
    fi

    # 3.2 xHTTP Argo 固定隧道
    argo_path=$(jq -r ".inbounds[] | select(.tag==\"xhttp-argo\") | .streamSettings.xhttpSettings.path // empty" "$XRAY_CONF")
    if [ -n "$argo_path" ]; then
        argo_domain=$(cat "$ARGO_DOMAIN_FILE" 2>/dev/null | tr -d "[:space:]")
        red "[Xray-core] xHTTP Argo 固定隧道节点，需手动在Host、SNI两处补上Argo域名 (支持 v2rayN / Hiddify / Karing / NekoBox)："
        if [ -n "$argo_domain" ]; then
            yellow "vless://${uuid}@www.visa.com.hk:443?encryption=none&security=tls&alpn=h2&sni=${argo_domain}&fp=chrome&type=xhttp&mode=auto&host=${argo_domain}&path=${argo_path}#${isp}%20Argo-H2%20${ESS}"
            yellow "vless://${uuid}@www.teamviewer.com:443?encryption=none&security=tls&alpn=h3&sni=${argo_domain}&fp=chrome&type=xhttp&mode=auto&host=${argo_domain}&path=${argo_path}#${isp}%20Argo-H3%20${ESS}"
        else
            yellow "vless://${uuid}@www.visa.com.hk:443?encryption=none&security=tls&alpn=h2&sni=你的Argo域名&fp=chrome&type=xhttp&mode=auto&host=你的Argo域名&path=${argo_path}#${isp}%20Argo-H2%20${ESS}"
            yellow "vless://${uuid}@www.teamviewer.com:443?encryption=none&security=tls&alpn=h3&sni=你的Argo域名&fp=chrome&type=xhttp&mode=auto&host=你的Argo域名&path=${argo_path}#${isp}%20Argo-H3%20${ESS}"
            yellow "提示：可执行 bash info.sh 你的Argo域名 以保存域名并生成完整链接"
        fi
        echo "------------------------------------------------------------------------------------------"
    fi

    # 3.3 Reality
    reality_port=$(jq -r ".inbounds[] | select(.tag==\"tcp-reality\") | .port // empty" "$XRAY_CONF")
    if [ -n "$reality_port" ]; then
        pbk=$(jq -r ".inbounds[] | select(.tag==\"tcp-reality\") | .streamSettings.realitySettings.publicKey // empty" "$XRAY_CONF" 2>/dev/null)
        # public key may not be in server config - try private only server side
        sid=$(jq -r ".inbounds[] | select(.tag==\"tcp-reality\") | .streamSettings.realitySettings.shortIds[0] // empty" "$XRAY_CONF")
        sni=$(jq -r ".inbounds[] | select(.tag==\"tcp-reality\") | .streamSettings.realitySettings.serverNames[0] // empty" "$XRAY_CONF")
        green "[Xray-core] VLESS TCP Reality Vision 节点："
        yellow "vless://${uuid}@${server_ip}:${reality_port}?encryption=none&security=reality&sni=${sni}&fp=chrome&sid=${sid}&type=tcp&flow=xtls-rprx-vision#${isp}%20Reality-Vision%20${ESS}"
        yellow "提示：Reality 公钥请以部署时输出为准（服务端配置通常仅存私钥）"
        echo "------------------------------------------------------------------------------------------"
    fi
fi
