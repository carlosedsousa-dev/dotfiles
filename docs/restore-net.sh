#!/usr/bin/env bash
# restore-net — restaura a convivencia WARP + Tailscale em um unico comando.
#
# USO:
#   sudo restore-net          # versao completa (caso algo tenha parado)
#   restore-net               # versao rapida, sem senha (só reconecta o WARP)
#
# Nao reinicia nem desativa o tailscaled. Apenas re-sonda a rede se preciso.
set -u

core() {
    echo "== Reconectando WARP =="
    systemctl start warp-svc >/dev/null 2>&1
    warp-cli --accept-tos connect >/dev/null 2>&1
    for _ in $(seq 1 40); do
        warp-cli status 2>/dev/null | grep -qi "Connected" && break
        sleep 1
    done
    sleep 3   # o dispatcher recria a regra 5205 no evento de rede
}

full() {
    echo "== Reparo completo (root) =="
    systemctl start tailscaled >/dev/null 2>&1
    [ -x /etc/NetworkManager/dispatcher.d/90-tailscale-warp-route ] && \
        /etc/NetworkManager/dispatcher.d/90-tailscale-warp-route CloudflareWARP up
    tailscale set --accept-dns=true >/dev/null 2>&1
    sleep 2
    tailscale debug restun >/dev/null 2>&1   # re-sonda sem reiniciar o daemon
}

core
[ "$(id -u)" = "0" ] && full

echo "== Estado final =="
printf '  WARP        : %s\n' "$(warp-cli status 2>/dev/null | grep -qi Connected && echo OK || echo FALHOU)"
printf '  Regra 5205  : %s\n' "$(ip rule show | grep -q 5205 && echo OK || echo FALHOU)"
printf '  DNS tailnet : %s\n' "$(getent hosts opensuse-maker-pc2 >/dev/null 2>&1 && echo OK || echo FALHOU)"
printf '  DNS publico : %s\n' "$(getent hosts google.com >/dev/null 2>&1 && echo OK || echo FALHOU)"
printf '  DNS         : %s\n' "$(getent hosts opensuse-maker-pc2 2>/dev/null | awk '{print $1" "$2}')"
echo "== Concluido =="
