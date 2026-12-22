#!/usr/bin/env bash
# restore-net — restaura a convivencia WARP + Tailscale em um unico comando.
#
# USO:
#   sudo restore-net          # completo: cura DNS/deadlock, rota, WARP e Tailscale
#   restore-net               # rapido, sem senha: só tenta reconectar o WARP
#
# Nao reinicia nem desativa o tailscaled (exceto o fallback sem watchdog).
# Quando instalado, delega o reparo completo ao `tailscale-warp-watchdog repair`.
set -u

WATCHDOG=/usr/local/libexec/tailscale-warp-watchdog

core() {
    echo "== Reconectando WARP =="
    systemctl start warp-svc >/dev/null 2>&1
    timeout 10 warp-cli --accept-tos connect >/dev/null 2>&1
    for _ in $(seq 1 40); do
        warp-cli --accept-tos status 2>/dev/null | grep -qi "Connected" && break
        sleep 1
    done
    sleep 3   # o dispatcher recria a regra 5205 no evento de rede
}

full() {
    echo "== Reparo completo (root) =="
    if [ -x "$WATCHDOG" ]; then
        "$WATCHDOG" repair
        return 0
    fi

    # Fallback caso o watchdog ainda nao esteja instalado.
    systemctl start warp-svc >/dev/null 2>&1
    systemctl start tailscaled >/dev/null 2>&1
    [ -x /etc/NetworkManager/dispatcher.d/90-tailscale-warp-route ] && \
        /etc/NetworkManager/dispatcher.d/90-tailscale-warp-route CloudflareWARP up
    timeout 10 warp-cli --accept-tos connect >/dev/null 2>&1
    for _ in $(seq 1 40); do
        warp-cli --accept-tos status 2>/dev/null | grep -qi "Connected" && break
        sleep 1
    done
    tailscale set --accept-dns=true >/dev/null 2>&1
    sleep 2
    tailscale debug restun >/dev/null 2>&1   # re-sonda sem reiniciar o daemon
}

if [ "$(id -u)" = "0" ]; then
    full
else
    core
fi

echo "== Estado final =="
printf '  WARP        : %s\n' "$(warp-cli --accept-tos status 2>/dev/null | grep -qi Connected && echo OK || echo FALHOU)"
printf '  Regra 5205  : %s\n' "$(ip rule show | grep -q 5205 && echo OK || echo FALHOU)"
if [ "$(id -u)" = "0" ]; then
    upstream=$(timeout 5 tailscale debug localapi /localapi/v0/dns-osconfig 2>/dev/null |
        sed -n 's/.*"Nameservers":\[\([^]]*\)\].*/\1/p' | tr -d '"')
    [ -n "$upstream" ] && printf '  DNS upstream: %s\n' "$upstream"
fi
printf '  DNS tailnet : %s\n' "$(getent hosts opensuse-maker-pc2 >/dev/null 2>&1 && echo OK || echo FALHOU)"
printf '  DNS publico : %s\n' "$(getent hosts google.com >/dev/null 2>&1 && echo OK || echo FALHOU)"
printf '  DNS         : %s\n' "$(getent hosts opensuse-maker-pc2 2>/dev/null | awk '{print $1" "$2}')"
echo "== Concluido =="
