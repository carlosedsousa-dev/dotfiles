# Tailscale + Cloudflare WARP: diagnóstico e configuração

> Registro da convivência entre o Tailscale e o cliente Cloudflare WARP
> (Zero Trust) no host `opensuse-maker-pc2`.

- **Atualizado:** 22/12/2026
- **Host:** `opensuse-maker-pc2` (openSUSE, NetworkManager)
- **Interface física:** `br0` (`10.113.110.100/24`, rede do IFTO — DHCP; bridge sobre `em1`)
- **Wi-Fi:** não há adaptador Wi-Fi neste host (apenas Ethernet `em1`) — as "quedas de Wi-Fi" são perda de internet/DNS na rede cabeada
- **Interface Tailscale:** `tailscale0` (`100.112.103.80`)
- **Interface WARP:** `CloudflareWARP` (`100.96.0.1`)
- **Tailscale:** 1.106.7 neste host
- **Cloudflare WARP:** 2026.8.2110.0, `WarpWithDnsOverHttps` (tráfego + DNS
  pelo túnel, modo default/exclude), protocolo **MASQUE** (HTTP/3 com fallback
  HTTP/2), Always On, split tunnel em **Exclude mode**

---

## 1. Resumo da solução atual

A configuração está dividida em três partes:

1. O tráfego marcado pelo `tailscaled` (`fwmark 0x80000`) é encaminhado para
   a tabela do WARP antes das regras padrão do Tailscale.
2. O WARP encaminha o domínio do tailnet para o MagicDNS local do Tailscale.
3. O WARP encaminha o domínio interno do IFTO para os DNS internos da rede.

No Cloudflare Zero Trust, o perfil do dispositivo contém estes Local Domain
Fallbacks:

```text
tail49460f.ts.net -> 100.100.100.100
ifto.local        -> 10.11.0.64, 10.13.0.1
```

Os demais domínios públicos continuam sendo resolvidos pelo Cloudflare
Gateway/DoH.

> **Limite conhecido:** essa configuração resolve DNS e roteamento, mas não a
> descoberta de caminho direto. O STUN/DERP continua saindo pelo WARP, e o WARP
> aplica NAT simétrico — por isso os peers remotos caem no relay DERP `sao`.
> Detalhes e como reverter em §6.

---

## 2. Problema original

Com o WARP conectado em modo de túnel total, o `tailscaled` ficava sem
conseguir completar o login ou atualizar o mapa da rede. Os sintomas eram:

```text
Status: "Needs login: "
tailscale status: Logged out.
tailscale up: context canceled
```

Em outro momento, já autenticado, o problema aparecia como:

```text
Tailscale hasn't received a network map from the coordination server
```

Também havia falha na resolução de nomes do tailnet:

```text
ping opensuse-maker-pc2
Falha temporário na resolução de nome
```

---

## 3. Diagnóstico de roteamento

### 3.1 Regras relevantes

O Tailscale marca o tráfego originado pelo daemon com `0x80000`. O WARP
instala uma regra que envia tráfego não marcado para a tabela `65743`:

```text
5204: not from all fwmark 0x100cf lookup 65743
5205: from all fwmark 0x80000/0xff0000 lookup 65743
5210: from all fwmark 0x80000/0xff0000 lookup main
5230: from all fwmark 0x80000/0xff0000 lookup default
5250: from all fwmark 0x80000/0xff0000 unreachable
5270: from all lookup 52
```

A regra `5205` é necessária porque tem prioridade maior que as regras padrão
do Tailscale (`5210`, `5230` e `5250`). Assim, o tráfego marcado do
`tailscaled` usa a interface `CloudflareWARP`, em vez de escapar para `br0`,
onde o firewall do WARP pode descartar as respostas.

### 3.2 Dispatcher do NetworkManager

O arquivo instalado é:

```text
/etc/NetworkManager/dispatcher.d/90-tailscale-warp-route
```

Conteúdo:

```sh
#!/bin/sh

# Mantém o tráfego marcado do tailscaled dentro do túnel do Cloudflare WARP.
IP=/usr/bin/ip
[ -x "$IP" ] || exit 0

case "$2" in
    up|dhcp4-change|dhcp6-change|reapply|connectivity-change) ;;
    *) exit 0 ;;
esac

# Descobre a tabela usada pelo WARP; 65743 é o valor usual.
TABLE=$("$IP" rule show |
    sed -n 's/.*not from all fwmark 0x100cf lookup \([0-9][0-9]*\).*/\1/p' |
    head -n1)
[ -n "$TABLE" ] || TABLE=65743

"$IP" rule del fwmark 0x80000/0xff0000 lookup "$TABLE" priority 5205 2>/dev/null
"$IP" rule add fwmark 0x80000/0xff0000 lookup "$TABLE" priority 5205 2>/dev/null

exit 0
```

Aplicar manualmente após instalar ou depois de uma alteração de rede:

```sh
sudo /etc/NetworkManager/dispatcher.d/90-tailscale-warp-route \
    CloudflareWARP up
```

Validar:

```sh
ip rule show | grep 5205
ip route get 192.200.0.113 mark 0x80000
```

O segundo comando deve apontar para `CloudflareWARP` e para a tabela `65743`.

---

## 4. DNS: Local Domain Fallback no WARP

### 4.1 Por que o DNS falhava

Quando o WARP era o dono do `/etc/resolv.conf`, o arquivo continha:

```text
nameserver 127.0.2.2
nameserver 127.0.2.3
search tail49460f.ts.net ifto.local
```

O proxy DNS do WARP não conhecia o tailnet e devolvia `NXDOMAIN` para:

```text
opensuse-maker-pc2.tail49460f.ts.net
```

O MagicDNS local, por outro lado, respondia corretamente:

```text
dig @100.100.100.100 opensuse-maker-pc2.tail49460f.ts.net
100.112.103.80
```

Além disso, o domínio `ifto.local` aparecia no search domain, mas não era
resolvido pelo upstream do WARP. Consultas que falhavam podiam levar dezenas
de segundos, atrasando inclusive o long-poll do `tailscaled`.

### 4.2 Configuração no painel Cloudflare

No Cloudflare Zero Trust:

```text
Zero Trust
  > Team & Resources
  > Devices
  > Device profiles
  > General profiles
  > Configure
  > Local Domain Fallback
  > Manage
```

Foram adicionadas estas entradas:

| Domínio | DNS Servers | Descrição |
|---|---|---|
| `tail49460f.ts.net` | `100.100.100.100` | MagicDNS Tailscale |
| `ifto.local` | `10.11.0.64`, `10.13.0.1` | DNS interno IFTO |

O domínio informado deve ser o sufixo, sem `*.`. O cliente aplica a regra a
nomes abaixo desse sufixo.

O fallback de `ifto.local` é alcançável porque `10.0.0.0/8` está excluído do
túnel WARP. Os DNS internos foram testados diretamente:

```text
dig @10.13.0.1 ifto.local
status: NOERROR
Query time: aproximadamente 1–8 ms
```

### 4.3 Resultado confirmado

A política recebida pelo cliente ficou:

```text
{'suffix': 'tail49460f.ts.net',
 'description': 'MagicDNS Tailscale',
 'dns_server': ['100.100.100.100']}

{'suffix': 'ifto.local',
 'description': 'DNS interno IFTO',
 'dns_server': ['10.11.0.64', '10.13.0.1']}
```

O WARP passou a resolver o domínio interno sem o timeout anterior:

```text
dig @127.0.2.2 ifto.local
status: NOERROR
Query time: aproximadamente 58 ms
```

Um host inexistente passou a retornar rapidamente `NXDOMAIN`, em vez de
causar uma espera de dezenas de segundos:

```text
getent hosts nome-inexistente-xyz-abc
tempo total: aproximadamente 0,1 s
```

`NXDOMAIN` para um host que realmente não existe é o resultado esperado; o
importante é a resposta rápida.

### 4.4 Verificação de nomes do tailnet

```sh
dig @127.0.2.2 opensuse-maker-pc2.tail49460f.ts.net
getent hosts opensuse-maker-pc2
getent hosts opensuse-x543mar
getent hosts pc-lab2
getent hosts poco-x6-pro-5g
```

O WARP encaminha `*.tail49460f.ts.net` ao `100.100.100.100`, e os nomes do
tailnet são resolvidos pelo MagicDNS.

### 4.5 Split Tunnels × Local Domain Fallback

São camadas diferentes e se complementam — uma decide **para onde o pacote
vai**, a outra decide **quem responde o DNS**:

| | Split Tunnels | Local Domain Fallback |
| :--- | :--- | :--- |
| Camada | IP / roteamento | DNS |
| Decide | se o destino passa pelo túnel WARP ou sai direto | qual servidor DNS responde o nome |
| Entrada | IP, CIDR ou domínio (resolvido para IP) | sufixo de domínio + servidores DNS |
| Efeito no tráfego | desvia do Gateway (sem log/filtro de rede) | nenhum: o tráfego segue a rota normal |
| Efeito no DNS | nenhum: a consulta continua indo ao Gateway | desvia das políticas de DNS do Gateway |
| Uso típico | VPN concorrente, LAN, Tailscale, M365 | zonas internas (AD), MagicDNS |

No caso deste host:

- `tail49460f.ts.net -> 100.100.100.100` é **fallback**: o WARP não conhece o
  tailnet e devolveria `NXDOMAIN`; o fallback manda a consulta ao MagicDNS. O
  tráfego resultante (`100.x`) já sai direto por causa do `100.64.0.0/10` no
  split tunnel.
- `ifto.local -> 10.11.0.64, 10.13.0.1` é **fallback**: nomes internos que só
  os DNS do IFTO resolvem. O tráfego para `10.x` já sai direto por causa do
  `10.0.0.0/8` no split tunnel.
- `*.tailscale.com` no split tunnel seria **roteamento**: faria STUN/DERP
  saírem pela interface física. O DNS desses nomes é público e pode continuar
  no Gateway.

Regra prática: se o problema é **nome que não resolve**, é fallback; se é
**pacote tomando o caminho errado** (ou precisando escapar do túnel), é split
tunnel. Os dois podem ser necessários ao mesmo tempo, como neste host.

Cuidado: o split tunnel por domínio depende de o cliente WARP resolver o nome
para aprender o IP. Se uma política de DNS do Gateway bloquear o domínio, a
exclusão de rota não se aplica.

---

## 5. Validação do novo dispositivo

O dispositivo conectado durante o diagnóstico foi:

```text
poco-x6-pro-5g
100.98.179.86
```

Validação:

```text
tailscale ping poco-x6-pro-5g
pong from poco-x6-pro-5g (100.98.179.86)

ping 100.98.179.86
3 pacotes enviados, 3 recebidos, 0% de perda
```

O primeiro teste usou o endereço local `10.113.90.106:50584`, indicando uma
conexão direta pela rede local naquele momento.

---

## 6. UDP, DERP e relay: por que a conexão cai no `sao`

### 6.1 Sintoma

Com o WARP conectado, o `netcheck` do pc2 informa:

```text
UDP: false
IPv4: no addr found
Nearest DERP: unknown (no response to latency probes)
```

E, vistos de outro host do tailnet (`opensuse-x543mar`), os peers ficam em
relay mesmo com o link saudável:

```text
$ tailscale status
100.112.103.80  opensuse-maker-pc2  ...  active; relay "sao", tx 107250092 rx 2786893604

$ tailscale ping --verbose 100.112.103.80
pong from opensuse-maker-pc2 (100.112.103.80) via DERP(sao) in 83ms
...
direct connection not established
```

No `status --json` o peer aparece com `"Relay": "sao"` e `"CurAddr": ""`. O
teste inverso (pc2 → x543mar) devolve o mesmo `via DERP(sao)` e o mesmo
`direct connection not established`: **nenhum dos dois lados fecha caminho
direto**, então ambos caem no DERP de São Paulo. O ping pelo relay fica em
~83 ms, contra ~55 ms de RTT até o próprio DERP.

### 6.2 Mecanismo: o WARP exclui o tailnet, mas não o STUN

O split tunnel do WARP (Exclude mode) contém `100.64.0.0/10`, então o tráfego
para os peers do tailnet sai pela interface física:

```text
$ ip route get 100.82.53.95 mark 0x80000
100.82.53.95 via 10.113.90.1 dev br0 src 10.113.90.100 mark 0x80000
```

Já as sondagens de STUN e o próprio DERP vão para IPs públicos, que **não**
estão excluídos e continuam passando pelo túnel:

```text
$ ip route get 207.148.3.137 mark 0x80000      # derp9.tailscale.com
207.148.3.137 dev CloudflareWARP table 65743 src 100.96.0.1 mark 0x80000
```

Resultado: o `tailscaled` descobre o endpoint público do pc2 **através do
WARP**, nunca pelo ISP real. Todos os endpoints `(stun)` anunciados pelo nó são
IPs da Cloudflare:

```text
104.28.163.207:9981 (stun)    104.28.163.207:41641 (stun4localport)
104.28.163.207:11182 (stun)   [2a09:bac5:72c:274b::3ea:4d]:28579 (stun)
```

O IP real do ISP (`179.42.88.235`) só aparece quando o WARP está desconectado
(§6.5). Excluir `100.64.0.0/10` do túnel, portanto, **não basta**: resolve o
tráfego do tailnet, mas não a descoberta do endpoint.

### 6.3 Prova: o WARP aplica NAT simétrico

> **NAT simétrico, em uma frase:** o roteador escolhe uma porta externa
> diferente para cada destino. Um NAT "cone" reutiliza a mesma porta externa
> para qualquer destino; o simétrico não — então o endpoint que um servidor
> STUN enxerga não serve para o peer.
>
> **Por que uma rede faz isso:** quase nunca é escolha explícita. É o padrão
> de CGNAT (um IPv4 público compartilhado por muitos assinantes), de
> firewalls stateful que mapeiam por fluxo e de quem precisa conservar
> portas. O custo é quebrar P2P/VoIP/jogos — e a conexão direta do Tailscale.

Teste com um único socket UDP, enviando Binding Request para destinos
diferentes no pc2:

```text
stun.l.google.com:19302   -> 104.28.163.207:11374
stun.cloudflare.com:3478  -> 104.28.163.207:9695
stun.nextcloud.com:443    -> 104.28.251.33:17604
```

Duas conclusões:

1. **NAT simétrico** — a mesma porta local é mapeada para portas externas
   diferentes conforme o destino (`MappingVariesByDestIP = true`). É o pior
   cenário para hole punching: o endpoint que um peer aprende não serve para
   outro destino.
2. **Saída compartilhada e variável** — o IP público pertence à Cloudflare
   (`104.28.163.207`, `104.28.152.56`, `104.28.251.33`, ...) e é compartilhado
   entre vários clientes WARP. Esse IP **não aceita conexões de entrada**.

Some-se a isso o `nftables` do WARP: pacotes que não saem pelo túnel são
descartados, inclusive forçando a interface ou o IP físico:

```text
bind 10.113.90.100 + STUN -> PermissionError (EPERM)
```

Ou seja, não há como o `tailscaled` "escapar" do WARP para descobrir o caminho
real. O histórico do journal confirma que isso não é recente: desde 26/10/2026
**todos** os endpoints STUN do pc2 são IPs `104.28.x` da Cloudflare.

### 6.4 Consequência prática

- DNS MagicDNS: funcionando;
- control plane: funcionando;
- DERP por TCP/443: funcionando (é por isso que a rede funciona);
- **caminho direto: impossível com o WARP conectado** (NAT simétrico + IP
  compartilhado da Cloudflare);
- peers remotos: sempre em relay DERP, com a latência e a banda do relay;
- peers na mesma LAN: podem conectar direto (o endpoint local `10.113.90.x`
  é alcançável).

### 6.5 Prova complementar: com o WARP fora, o caminho direto aparece

Desconectando **apenas o WARP**, sem tocar no Tailscale:

```bash
sudo warp-cli disconnect
sudo tailscale netcheck        # sem reiniciar o tailscaled
```

Resultado:

```text
UDP: true
IPv4: yes, 179.42.88.235:7963
IPv6: yes, [2801:80:2a00:2090::3007]:32949
Nearest DERP: São Paulo
```

O IP real do ISP aparece e o `netcheck` volta a passar. É a confirmação de que
a causa é o WARP, não a rede do IFTO nem o `tailscaled`.

### 6.6 Como resolver

**a) Se o WARP não for obrigatório:** desconectar resolve na hora.

```bash
sudo warp-cli disconnect
```

Como a política é `Always On`, o cliente pode reconectar sozinho; o
`restore-net` (§6.7) devolve o estado anterior.

**b) Se o WARP for obrigatório (caso atual):** liberar a descoberta no Zero
Trust, em *Settings → WARP Client → Split Tunnels* (modo **Exclude**):

```text
*.tailscale.com        # DERP + STUN (portas 3478 e 443)
```

Passo a passo no painel:

1. <https://one.dash.cloudflare.com> → selecionar a conta/team.
2. **Zero Trust → Team & Resources → Devices → Device profiles → General
   profiles**.
3. Localizar o perfil aplicado ao `opensuse-maker-pc2` → **Configure**.
4. Em **Split Tunnels**, confirmar o modo **Exclude IPs and domains** e
   selecionar **Manage**.
5. Adicionar destino do tipo **Domain**, valor `*.tailscale.com` → **Save
   destination** → salvar o perfil.

O `*.` cobre os subdomínios (`derp9.tailscale.com`, `controlplane.tailscale.com`,
etc.), mas não o apex `tailscale.com` — que não é usado pelo STUN. A política
leva até ~10 min para chegar ao cliente; forçar com
`sudo warp-cli --accept-tos reconnect` e, depois, `sudo tailscale debug restun`.

Verificar no pc2:

```sh
ip route get 207.148.3.137 mark 0x80000   # agora deve sair por br0
tailscale netcheck                        # UDP: true
```

E, de outro host: `tailscale ping <pc2>` deve mostrar `via 179.42.88.235:...`
em vez de `via DERP(sao)`.

Ressalvas:

- o split tunnel por domínio funciona porque o cliente WARP resolve o nome e
  insere o IP na tabela na hora (Linux ≥ 2026.8.1755.1; aqui é 2026.8.2110.0);
- o tráfego excluído **não passa pelo Gateway** (sem log/filtro) — é uma troca
  consciente, que pode precisar de aprovação da org;
- a exclusão vale para todos os dispositivos do perfil. Para restringir ao
  pc2, criar um *custom profile* com regra de match (e-mail, serial etc.);
- se o `netcheck` ainda mostrar `UDP: false`, excluir também os STUN públicos
  usados como fallback (`stun.l.google.com`, `stun1..4.l.google.com`);
- rollback: remover a entrada em **Manage** ou usar **Restore default
  entries**;
- a exclusão por domínio é *lazy*: o cliente só insere o IP na tabela depois
  de resolver o nome. No boot, até o `tailscaled` resolver os nós do DERP map
  (`derp11f/11e/11g.tailscale.com` para `sao`), o `netcheck` continua
  `UDP: false`.

Com isso o STUN sai pela interface física, o `tailscaled` anuncia o endpoint
real do ISP (`179.42.88.235`) e o hole punching volta a ser possível. O
tráfego do tailnet já está coberto por `100.64.0.0/10`; o que falta é apenas a
descoberta. A mudança é de política, no painel, não local.

**c) Se a rede do IFTO também fizer NAT simétrico:** o DERP pode ser o único
caminho. Medido depois da exclusão acima: `UDP: true`, `IPv4: yes,
179.42.88.235`, mas `MappingVariesByDestIP: true` — ou seja, o NAT da própria
rede do IFTO também é simétrico. Tirar o WARP do caminho resolve a descoberta,
mas não basta para este par. Nesse caso `sao` já é o relay mais próximo; para
tirar o tráfego do relay público, a alternativa é um **peer relay** na mesma
LAN do pc2 (`10.113.90.0/24`).

### 6.7 Comando de restauração

Se a rede parar de funcionar (WARP desconectado, regra sumida, DNS quebrado),
um único comando restaura tudo **sem reiniciar nem desativar o Tailscale**:

```bash
sudo restore-net   # completo: cura DNS/deadlock, reconecta WARP, repara regra e Tailscale
restore-net        # rápido, sem senha: apenas tenta reconectar o WARP
```

O script é gerenciado pelo chezmoi em `docs/restore-net.sh` (instalado em
`~/.local/bin/restore-net` pelo `run_onchange_after_install-net-watchdog.sh.tmpl`).
Com root ele delega ao watchdog
(`/usr/local/libexec/tailscale-warp-watchdog repair`, §11), que:

1. quebra o deadlock de DNS forçando o `tailscaled` a usar o DNS da LAN
   (`10.113.110.2`) em vez do proxy do WARP (`127.0.2.2`/`127.0.2.3`);
2. reconecta o WARP (`warp-cli --accept-tos connect`), com restart do
   `warp-svc` como escalonamento;
3. garante o `tailscaled` ativo e a regra de rota `5205` via dispatcher;
4. reafirma `tailscale set --accept-dns=true` e re-sonda (`debug restun`) se o
   MagicDNS continuar falhando;
5. imprime o estado final (WARP, regra, DNS upstream, DNS tailnet e público).

Sem root, `restore-net` só tenta o `warp-cli connect` (pode não resolver se o
DNS estiver em deadlock; use `sudo restore-net`).

---

## 7. Alerta `dns-fight`

O Tailscale pode continuar exibindo:

```text
System DNS config not ideal.
/etc/resolv.conf overwritten.
```

Esse alerta indica que o `/etc/resolv.conf` é gerenciado diretamente por um
arquivo, e não por um gerenciador reconhecido pelo Tailscale, como
`systemd-resolved`. Ele não significa que o DNS esteja falhando.

O estado funcional atual é:

```text
nameserver 100.100.100.100
nameserver fd7a:115c:a1e0::53
search tail49460f.ts.net ifto.local
```

Se o WARP voltar a tomar posse do arquivo, reaplicar o Tailscale pode restaurar
o estado:

```sh
sudo tailscale set --accept-dns=true
sudo systemctl restart tailscaled
```

Depois, validar:

```sh
getent hosts poco-x6-pro-5g
```

---

## 8. Checklist de diagnóstico

```sh
# Estado geral
tailscale status
sudo tailscale netcheck

# Por que o peer cai em relay (rodar em qualquer host do tailnet)
tailscale ping --verbose <ip-do-peer>      # deve dizer "direct connection not established"
tailscale status --json | grep -E '"Relay"|"CurAddr"' | head -4

# Rota do tráfego marcado pelo tailscaled
ip rule show | grep 5205
ip route get 192.200.0.113 mark 0x80000

# STUN/DERP sai pelo WARP? (tailnet vs público)
ip route get 100.82.53.95 mark 0x80000     # deve sair por br0
ip route get 207.148.3.137 mark 0x80000    # derp9: deve sair por CloudflareWARP

# DNS do tailnet via WARP
dig @127.0.2.2 opensuse-maker-pc2.tail49460f.ts.net

# DNS interno via WARP
dig @127.0.2.2 ifto.local

# Resolução pela configuração do sistema
getent hosts opensuse-maker-pc2
getent hosts poco-x6-pro-5g

# Arquivo atualmente usado pelo sistema
grep -vE '^#|^$' /etc/resolv.conf

# Restaurar tudo em um comando (sem reiniciar o Tailscale)
restore-net
sudo restore-net
```

`Onboarding: true` no `settings list` **não** indica perfil: é apenas o toggle
que exibe as telas de privacidade no primeiro uso (padrão `true`). O perfil
aplicado é o `Profile ID`; para conferir, comparar com o *Profile details* do
perfil no painel.

---

## 9. Alternativa

Se o WARP não for obrigatório, desconectá-lo elimina a disputa de roteamento e
devolve o caminho direto entre os peers:

```sh
sudo warp-cli disconnect
```

Como a política atual usa `Always On: true`, o cliente pode reconectar
automaticamente. Para manter WARP e Tailscale juntos, a combinação do
dispatcher de rota com os dois Local Domain Fallbacks é a configuração
recomendada neste host — mas ela resolve **DNS e roteamento**, não o relay:
para sair do DERP é preciso excluir `*.tailscale.com` do túnel (§6.6b).

---

## 10. Quedas recorrentes do acesso à internet (loop de captive portal do WARP)

**Resumo:** a internet não cai por causa do Tailscale nem do DNS em si. O
túnel do WARP expira enquanto ocioso; ao tentar reconectar, o WARP roda a
detecção de captive portal, que precisa de DNS — mas o DNS do sistema está
encadeado no próprio proxy do WARP. Resultado: `CaptivePortalTimedOut` em
loop (~3 min) e todo o DNS morre até o WARP conseguir reconectar (ou o host
reiniciar).

### 10.1 Sintoma

- O acesso "morre" à noite, por volta das **23:00–23:30**, e em geral só volta
  no início da manhã seguinte (às vezes só com reboot).
- `syncthing` e o widget de clima (`dms`) registram:

  ```text
  lookup relays.syncthing.net on [fd7a:115c:a1e0::53]:53 ... i/o timeout
  lookup api.open-meteo.com: i/o timeout
  ```

- O `tailscale status` continua `Running`, mas todo nome externo falha: o
  `/etc/resolv.conf` aponta para `100.100.100.100`, e o Tailscale encaminha
  os nomes fora do tailnet para `127.0.2.2:53` (proxy DNS do WARP), que está
  sem túnel para fazer DoH.
- `warp-taskbar` alterna `TunnelConnecting` → `TunnelUnableToConnect` a cada
  ~3 min; `warp-cli --accept-tos status` mostra `Unable` / `Disconnected`.

### 10.2 Recorrência (boot de 11–17/12)

Janelas em que o túnel WARP ficou fora (transições do `warp-taskbar`):

| Início | Retorno |
|---|---|
| 12/12 23:28 | 14/12 07:00 |
| 14/12 23:16 | 15/12 09:06 |
| 15/12 23:01 | 16/12 08:24 |
| 16/12 23:16 | 17/12 07:00 |
| 17/12 23:16 | só voltou com o reboot seguinte |

Os intervalos de `i/o timeout` de DNS no journal batem com as janelas:
12/12 23:28→06:56, 14/12 23:22→09:06, 15/12 23:01→08:24,
16/12 23:15→07:00, 17/12 23:16→23:59 (quando o journal termina). O episódio
de 17/12 de manhã também aparece em
`/var/log/cloudflare-warp/cfwarp_service_log.txt.3` com o mesmo ciclo
`Unable(CaptivePortalTimedOut)` → `Disconnected(Manual)` (10× entre 06:28 e
07:00 local), antes de reconectar às 07:00.

### 10.3 Mecanismo (dependência circular)

1. `/etc/resolv.conf` → `100.100.100.100` (Tailscale MagicDNS).
2. Para nomes que não são do tailnet, o Tailscale encaminha para o DNS "do
   sistema", que ele detectou como `127.0.2.2` / `127.0.2.3` (proxy local do
   WARP).
3. O proxy do WARP resolve via **DoH dentro do túnel** (`Putting DoH
   connection inside the tunnel`).
4. O túnel expira por ociosidade:

   ```text
   2026-12-18T02:16:45Z WARN warp_connection::connection:
     Connection task experienced error task_name="Tunnel in/out loop"
     err=TunnelError(ExpireConnection)
   ```

   (02:16Z = 23:16 local). O WARP começa a reconectar.
5. Na reconexão ele roda a detecção de captive portal (`cloudflareportal.com`,
   `connectivitycheck.gstatic.com`, `www.msftconnecttest.com`, etc.). Essas
   consultas usam o DNS do sistema → Tailscale → proxy do WARP → túnel morto:
   `captive_portal: Captive portal detection timed out`.
6. `WARP connection startup failed error=CaptivePortalConnectionAttemptTimeout`
   → `Unable(CaptivePortalTimedOut)` → `Disconnected(Manual)`, repetindo a
   cada ~3 min (era a política `Captive Portal: 180`).
7. O `warp-cli dns default-fallbacks` listava `100.100.100.100` / `fd7a:...`
   (o próprio Tailscale) como fallback do WARP — o segundo braço do ciclo.

O gatilho inicial é externo (expiração do túnel enquanto ocioso/NAT), mas o
que transforma uma queda curta em horas sem DNS é esse deadlock do WARP.

### 10.4 Correção aplicada em 18/12/2026 (insuficiente)

**No painel Cloudflare One / Zero Trust** (perfil aplicado a este dispositivo
— `Profile ID 227abf23-ea89-4c4d-8a56-db54a65720eb`,
"Onboarding Device profile: 13/10/2026"):

```text
Cloudflare One > Equipe e recursos > Dispositivos > Perfis de dispositivo
  > Perfis gerais > "Onboarding Device profile: 13/10/2026"
  > Editar configurações do perfil > Configurações
  > Detecção do portal cativo: DESATIVAR
  > Salvar perfil
```

Confirmado no cliente:

```text
$ sudo warp-cli --accept-tos settings list | grep -i captive
(network policy)  Captive Portal: 0      # antes: 180
```

A visão geral do perfil também passou a mostrar "Detecção do portal cativo:
Desativado".

**No host:**

```sh
sudo warp-cli --accept-tos debug connectivity-check disable
```

Remove o probe `Outside-tunnel latency probe TCP connect failed
endpoint=[2606:4700:102::3]:443 err=NetworkUnreachable` que aparecia a cada
2 min (ruído IPv6; não era a causa do bloqueio).

**Resultado real:** a queda noturna **voltou em 18/12 às 23:16**, poucas horas
depois do registro desta correção; veja §11. Desativar o captive portal não
quebrou o ciclo porque a detecção de portal cativo/connectivity continua sendo
executada em tentativas de reconexão (logs de 19/12 mostram
`CaptivePortalDetectionFailed(BadNetwork)`), e o deadlock de DNS permanece.
O campo `disable_auto_fallback` segue `false` e `warp-cli dns
default-fallbacks` continua listando `100.100.100.100`/`fd7a:115c:a1e0::53`
(o próprio Tailscale) — o segundo braço do ciclo. Recomenda-se ligá-lo via API
(`disable_auto_fallback: true` no `PATCH` do device profile, não há toggle no
formulário), mas o watchdog local já neutraliza o problema.

**Recuperação rápida:** `sudo restore-net` (§6.7) — com o watchdog (§11) o
reparo também ocorre sozinho a cada 15 s.

### 10.5 Verificação rápida

```sh
sudo warp-cli --accept-tos settings list | grep -iE 'Captive|Fallback'
sudo warp-cli --accept-tos status
tailscale dns status

# registros do loop no log do WARP (timestamps em UTC):
sudo grep -c CaptivePortalTimedOut \
  /var/log/cloudflare-warp/cfwarp_service_log.txt*

# quedas por noite (journal local, requer sudo):
sudo journalctl -b -1 -o short-iso |
  grep warp-taskbar | grep -oE 'Tunnel(Connected|Disconnected|UnableToConnect)' | uniq -c

# watchdog automático (§11):
tailscale-warp-watchdog check
sudo journalctl -u tailscale-warp-watchdog -n 50 --no-pager
```

---

## 11. Recorrência após a correção e watchdog automático (21/12/2026)

### 11.1 O que os logs mostraram depois do §10.4

A correção de 18/12 **não eliminou o problema**:

| Quando | Evidência |
|---|---|
| 18/12 23:16:57 → 19/12 10:24 | Mesmo ciclo: `TunnelDisconnected` → `TunnelUnableToConnect` a cada ~15 s; **989** entradas `i/o timeout` de DNS entre 18/12 23:33 e 19/12 10:24. Só terminou com o desligamento do PC. |
| 19/12 10:28 → 10:38 | Após o boot, o WARP ficou em `TunnelUnableToConnect`; só destravou com `Disconnected(Manual)` (desconexão manual), depois de o DNS já estar funcionando sem o túnel. |
| 19/12 14:02 → 16:00 | Logs do WARP ainda mostram `captive_portal` rodando e falhando (`CaptivePortalDetectionFailed(BadNetwork)`) apesar de `Captive Portal: 0`. |
| 21/12 (boot atual) | WARP conectou 08:38 (`Connected`, `NetworkHealthy`), mas o `/etc/resolv.conf` oscilou entre o proxy do WARP e o DNS da LAN: `tailscaled` logou `resolve.conf was trampled` às 08:34, 09:18, 14:19 e 18:30. Só depois de o NetworkManager reescrever `nameserver 10.113.110.2` (DHCP6 14:19 / DHCP4 18:30) o upstream do Tailscale saiu de `127.0.2.2/127.0.2.3` e virou `10.113.110.2`. |

Diagnóstico do mecanismo (confirmado no log do `tailscaled`):

- Em 18/12 o resolver do Tailscale foi configurado com
  `Routes:{.:[127.0.2.2 127.0.2.3]}`, isto é, **encaminhando DNS público para o
  proxy local do WARP**; quando o túnel WARP expira, esse proxy fica sem
  acesso ao DoH e todo o DNS morre.
- O `tailscaled` relê `/etc/resolv.conf` quando outro programa o sobrescreve
  (`trample`); dependendo da ordem (WARP gravando `127.0.2.2/2.3` versus
  NetworkManager gravando `10.113.110.2`) o upstream fica ruim ou bom. É uma
  corrida que se resolveu ao acaso em 21/12.
- O outro braço continua: `Disable Auto Fallback: false`, log
  `Using auto fallback: true` e `warp-cli dns default-fallbacks` ainda devolve
  `100.100.100.100` / `fd7a:115c:a1e0::53` (Tailscale). O WARP continua usando
  DNS do sistema (que é o Tailscale) como fallback.
- `Captive Portal: 0` não desligou os testes de conectividade na reconexão; a
  detecção ainda depende de DNS para saber se há portal cativo antes de o
  túnel existir.

Conclusão: o gatilho é externo (expiração do túnel WARP à noite), mas o que
transforma uma queda curta em horas sem internet é a **dependência circular de
DNS + a disputa pelo `/etc/resolv.conf`**.

### 11.2 Correção local definitiva: `tailscale-warp-watchdog`

Foi criado um watchdog que roda como serviço systemd de sistema
(`tailscale-warp-watchdog.service`, `Restart=always`), monitorando a cada 15 s e
tentando reparar sozinho:

- **Arquivos no chezmoi:**
  - `docs/net-watchdog/tailscale-warp-watchdog` → instalado em `~/.local/bin/tailscale-warp-watchdog` e em `/usr/local/libexec/tailscale-warp-watchdog`;
  - `docs/net-watchdog/tailscale-warp-watchdog.service` (unit instalada em `/etc/systemd/system/`);
  - `docs/restore-net.sh` → instalado em `~/.local/bin/restore-net`;
  - `run_onchange_after_install-net-watchdog.sh.tmpl` instala/atualiza os scripts, a cópia root e a unit quando algum deles muda.
- **Detecção (desde 22/12):**
  - `getent hosts google.com` falhando (DNS do sistema quebrado) com a LAN ainda respondendo — se a LAN toda cair, ele apenas registra "rede externa indisponível" e **não** mexe no WARP;
  - **tráfego público real (HTTPS/HTTP)** via `curl` (`google.com/generate_204`, `cloudflare.com/cdn-cgi/trace`, `captive.apple.com`): DNS responder não basta, porque no modo `WarpWithDnsOverHttps` o WARP mantém o firewall fail-closed (`table inet cloudflare-warp`, output policy `drop`) mesmo em `Unable`/`Disconnected`;
  - `tailscale debug localapi /localapi/v0/dns-osconfig` com nameserver
    `127.0.2.2`/`127.0.2.3` (upstream no proxy do WARP);
  - `warp-cli --accept-tos --json status` diferente de `Connected`
    (`Unable`, `Connecting`, etc.);
  - presença da tabela nftables `inet cloudflare-warp` (firewall fail-closed);
  - `tailscaled` inativo, MagicDNS (nomes do tailnet) sem resolver, e regra de
    rota `5205` ausente.
  - Um `warp-cli disconnect` manual com DNS e internet direta funcionando é
    respeitado (não reconecta à força).
- **O que ele faz para reparar** (`heal_incident`):
  1. inicia o `tailscaled` se estiver inativo;
  2. **quebra o deadlock**: regrava `/etc/resolv.conf` com o DNS direto da LAN
     (`10.113.110.2`, via `nmcli`), forçando o `tailscaled` a detectar a
     mudança e trocar o upstream de `127.0.2.2/2/3` para `10.113.110.2` — é o
     mesmo mecanismo que o NetworkManager fez sozinho em 21/12 14:19/18:30,
     sem reiniciar o `tailscaled`;
  3. reconecta/repara o WARP (`warp-cli connect`, espera até 45 s; se não
     conectar, desconecta, reinicia o `warp-svc` e tenta de novo); também força
     reconexão se o WARP estiver `Connected` mas o teste HTTPS público falhar
     (túnel zumbi);
  4. se o WARP reescrever `/etc/resolv.conf` para `127.0.2.2/2.3` ao reconectar,
     reaplica o DNS da LAN de novo;
  5. garante a regra `5205`, `tailscale set --accept-dns=true` e, se o tailnet
     ainda não resolver, `tailscale debug restun`;
  6. **se o WARP não reconectar**, executa `warp-cli disconnect` para derrubar o
     firewall fail-closed (a tabela `inet cloudflare-warp` é removida; testado:
     o HTTPS direto volta a funcionar), marca o estado de **fallback direto**
     em `/run/tailscale-warp-watchdog.warp-fallback` e tenta reconectar o WARP
     a cada `WATCHDOG_WARP_RETRY_INTERVAL` (padrão 600 s). Se a internet direta
     também falhar, classifica como indisponibilidade externa (`external`) e
     apenas aguarda a rede voltar (ex.: bloqueio/queda do IFTO), sem martelar o
     WARP;
  7. valida DNS + HTTPS público + tailnet e registra `RECUPERADO` ou `FALHOU`
     no journal; em falha, tenta de novo com cooldown progressivo (60 s → 120 s
     → … → 300 s).
- **Uso:**
  ```bash
  sudo tailscale-warp-watchdog check      # diagnóstico completo; exit 0/1/2
  tailscale-warp-watchdog check           # sem root: campo upstream aparece como desconhecido
  sudo tailscale-warp-watchdog fix        # repara somente se houver incidente
  sudo tailscale-warp-watchdog repair     # força um ciclo completo (usado pelo restore-net)
  sudo tailscale-warp-watchdog heal-dns   # só força o upstream para o DNS da LAN
  systemctl status tailscale-warp-watchdog
  journalctl -u tailscale-warp-watchdog -f
  ```
- **Trade-off conhecido:** ao reparar, o upstream DNS do Tailscale passa a ser o
  DNS da LAN (`10.113.110.2`) em vez do proxy DoH do WARP, então o DNS público
  deixa de passar pelo Gateway/filtro do Cloudflare enquanto esse estado
  persistir. É o mesmo estado funcional que o host já estava usando desde 21/12
  18:30, porém agora aplicado sob demanda. O WARP eventualmente reage a uma
  troca do `/etc/resolv.conf` e reaplica o proxy (`dns_enforcer` →
  `dns_recovery`); quando isso ocorre durante o reparo, o watchdog reaplica o
  DNS da LAN enquanto o incidente estiver ativo. Se o WARP voltar a vencer a
  disputa depois, o próximo deadlock é detectado e reparado do mesmo jeito (não
  fica mais horas fora). Teste controlado em 21/12 22:07 (`warp-cli disconnect`):
  DNS caiu, o watchdog detectou em ~40 s, forçou `10.113.110.2`, reconectou o
  WARP e terminou com `WARP=Connected`, `DNS=OK`, `upstream=10.113.110.2`.
  Se a organização exigir o filtro DNS do Gateway de forma permanente, a
  alternativa é ligar `disable_auto_fallback: true` no perfil Zero Trust (via
  API, pois não há toggle no formulário) para o WARP não usar o Tailscale como
  fallback, e/ou obter um perfil sem a detecção de captive portal.
- **Ajustes:** variáveis em `/etc/default/tailscale-warp-watchdog`, por exemplo
  `WATCHDOG_INTERVAL=15`, `WATCHDOG_BAD_THRESHOLD=2`,
  `WATCHDOG_RETRY_COOLDOWN=60`, `WATCHDOG_WARP_CONNECT_WAIT=45`,
  `WATCHDOG_WARP_RETRY_INTERVAL=600`.
- **Observação:** o ruído IPv6 `Outside-tunnel latency probe ... NetworkUnreachable`
  a cada 2 min continua aparecendo no log do WARP apesar de
  `Connectivity Checks Disabled: true`; é inofensivo e não afeta o watchdog.

### 11.3 Mudança para MASQUE + `WarpWithDnsOverHttps` (21/12 22:19)

O perfil do dispositivo foi alterado em 21/12 22:19 para:

```text
(network policy) Mode: WarpWithDnsOverHttps   # antes: DnsOverHttps
(network policy) WARP tunnel protocol: MASQUE # HTTP/3 com fallback HTTP/2
(derived)        Always On: true
(network policy) Exclude mode (split tunnel)
```

Confirmado no host logo após a mudança:

```text
WARP log: Starting Warp Connection operation_mode=WarpWithDnsOverHttps ...
          tunnel_mode=Exclude-only Tunnel
WARP log: Connected to 162.159.197.2:443 ... GRU (protocol="masque")

$ ip route get 1.1.1.1
1.1.1.1 dev CloudflareWARP table 65743 src 100.96.0.1

$ curl https://www.cloudflare.com/cdn-cgi/trace
ip=104.28.219.31
colo=GRU
warp=on

$ getent hosts google.com        # OK
$ getent hosts opensuse-maker-pc2 # 100.112.103.80 (MagicDNS OK)
$ ip rule show | grep 5205       # presente
```

Com o túnel ativo, o upstream DNS do Tailscale voltou para
`127.0.2.2 127.0.2.3` (proxy DNS do WARP), o que é o estado normal enquanto o
WARP está `Connected` e o DNS funciona. O watchdog segue compatível: no
`check`, `127.0.2.x` é apenas sinalizado como atenção; ele repara quando o DNS
público falha, quando o teste HTTPS público falha ou quando o WARP sai de
`Connected` (detalhes em §11.4). Se o túnel MASQUE expirar, o watchdog força
`10.113.110.2`, reconecta o WARP e revalida `WARP=Connected`/`DNS=OK`/`tailnet=OK`
— o mesmo mecanismo já testado com `warp-cli disconnect`. A regra `5205`
continua necessária e presente.

### 11.4 Queda de 22/12 23:15 → 07:00: firewall fail-closed + saída externa

**O que aconteceu (timeline):**

- **23:15:05** — o túnel MASQUE caiu com `WARP log: quiche: ... idle timeout
  expired` → `Tunnel in/out loop err=TunnelError(HappyEyeballs(...))`; o WARP
  tentou reconectar a `162.159.197.2:443` e todos os checks (UDP/TCP, MASQUE e
  H2) deram timeout (`HappyEyeballs(AllChecksTimedOut)`), estado
  `Unable(HappyEyeballsFailed)`.
- **23:15:11 → 23:15:39** — o watchdog detectou (DNS falhou com upstream em
  `127.0.2.2/2.3`), forçou o Tailscale para `10.113.110.2`, garantiu a regra
  5205 e tentou reconectar o WARP (inclusive restart do `warp-svc`). **O DNS
  ficou funcionando a noite inteira**: não houve nenhum `i/o timeout` no
  journal (diferente das quedas antigas).
- **23:17 → 23:21** — o WARP continuou em `Unable`; todas as tentativas
  (`warp-cli connect`, restart do `warp-svc`) falharam com
  `HappyEyeballsFailed`.
- **23:22:04** — o watchdog antigo viu `WARP=Disconnected`, DNS OK e upstream
  `10.113.110.2`, classificou como "normalizado" e parou de tentar. **Erro do
  watchdog antigo:** em `WarpWithDnsOverHttps`, o WARP mantém a tabela nftables
  `inet cloudflare-warp` com **output policy `drop` (fail-closed)**, permitindo
  apenas IPs da API/anycast/speedtest/edge e faixas privadas. Com o túnel fora,
  o DNS privado funcionava mas **todo tráfego público era descartado**:
  - `syncthing`: `dial tcp <ip-publico>:443: connect: connection timed out`
    a noite toda (relay só voltou 07:00:33);
  - `tailscaled`: DERP `sao` TCP 443 em timeout/NETUNREACH; `UDP is blocked`;
  - `chronyd`: `Source ... offline` às 23:15:10, sem sincronizar durante a noite;
  - `warp-svc`: API `api.cloudflareclient.com` e edge `162.159.197.2:443` em
    timeout (requests ficaram 331–452 s retentando).
- **07:00:01–07:00:33** — a saída externa voltou **simultaneamente** para
  serviços independentes: requests da API do WARP completaram, o connectivity
  check do WARP deu `ChecksSuccessful` e o WARP reconectou (`162.159.197.2:443`,
  GRU, MASQUE) às 07:00:03, fontes do chrony ficaram online 07:00:04, syncthing
  entrou em relay 07:00:33, Tailscale recuperou DERP. Isso caracteriza uma
  **indisponibilidade/bloqueio externo do caminho público** (provavelmente
  IFTO/upstream) entre ~23:15 e ~07:00, não o deadlock de DNS antigo — e o
  firewall fail-closed do WARP transformou isso em bloqueio total local.

**Verificação controlada (22/12 07:30):** `warp-cli disconnect` manual em
`WarpWithDnsOverHttps` remove a tabela `inet cloudflare-warp` e o HTTPS direto
funciona (`google=204`), e `warp-cli connect` reconecta em < 1 s quando a rede
externa está disponível.

**Correções feitas no watchdog (§11.2):**

1. passou a testar **tráfego público real** (`curl` HTTPS/HTTP), não só DNS;
2. detecta a tabela nftables fail-closed e nunca considera `Disconnected`
   saudável se o HTTPS público falhar;
3. se o WARP não reconectar, chama `warp-cli disconnect` (remove o firewall
   fail-closed), ativa o **fallback direto** em
   `/run/tailscale-warp-watchdog.warp-fallback` e tenta o WARP de volta a cada
   600 s (`WATCHDOG_WARP_RETRY_INTERVAL`);
4. se nem a internet direta funcionar, classifica como `external` e aguarda a
   rede externa voltar sem insistir no WARP; quando voltar, reavalia o retry do
   WARP.

**Limite:** se a rede do IFTO/upstream bloquear a saída pública no horário
noturno, nenhum script local consegue furar esse bloqueio — o watchdog agora
apenas evita que o firewall do WARP piore a situação, libera o tráfego direto
quando possível e restaura o WARP automaticamente assim que a saída externa
retorna.
