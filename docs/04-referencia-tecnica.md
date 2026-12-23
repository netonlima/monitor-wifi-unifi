# Referência técnica

Regras de detecção, funcionamento interno e todos os ajustes. Para instalar, veja [01-instalacao.md](01-instalacao.md).

## Regras de detecção

### Rádio de 5 GHz travado

São duas regras:

1. **Regra de clientes (só no expediente):** considera travado o AP que tem **0 clientes em 5 GHz** e **5 ou mais clientes em 2,4 GHz com sinal forte** (−67 dBm ou melhor) **que costumam usar 5 GHz**, em **2 checagens seguidas**.
    - O monitor aprende sozinho quais aparelhos funcionam em 5 GHz: guarda os que aparecem conectados em 5 GHz e esquece quem não aparece há 30 dias. Aparelhos que só funcionam em 2,4 GHz (celulares antigos, sensores) não contam.
    - Fora do expediente ela fica desligada, porque à noite o 5 GHz fica vazio com os notebooks desligados. Um alerta dessa regra que ainda estiver aberto às 18h é encerrado com a mensagem "Fim do expediente".
    - Logo após instalar, a lista começa vazia e a regra quase não dispara até o monitor conhecer os aparelhos. Meio dia de expediente basta.
2. **Regra do rádio mudo (vale sempre, inclusive com o AP vazio):** um rádio funcionando envia os anúncios da rede o tempo todo, mesmo sem clientes, o que aparece como 1% a 4% de tempo de transmissão próprio. Um rádio travado fica em **0% de transmissão e 0% de recepção**.
    - A regra dispara depois de **3 checagens seguidas** assim no expediente (cerca de 15 min) ou **2** fora dele.
    - Com `"mode": "log"`, ela só grava uma linha "RADIO MUDO (modo registro, sem alerta)" em `logs\checagem-AAAA-MM.log`. Com `"mode": "alert"`, também avisa no Chat.
    - **Cuidado:** se a taxa mínima de dados do 5 GHz for aumentada (por exemplo, para 12 Mbps), os anúncios ficam bem mais curtos e um AP saudável pode aparecer com 0%. Nesse caso, volte a regra para `"log"` e reavalie.

Enquanto o travamento continuar, o alerta se repete a cada 60 min no expediente e a cada 2 h fora dele. O monitor avisa quando normalizar.

### AP fora do ar

- Se um AP fica **sem contato com a controladora por 10 minutos**, o monitor avisa. A causa costuma ser falta de energia, cabo solto ou porta do switch (PoE) desligada.
- O aviso diz desde que horas o AP está fora. Enquanto não voltar, repete no mesmo intervalo dos outros alertas.
- Quando o AP volta, o monitor avisa ("De volta") e diz se ele reiniciou. Se reiniciou, a causa provável foi falta de energia ou do PoE.
- Fora do expediente o aviso pode chegar até 1 h depois, porque as checagens são de hora em hora.
- APs listados em `excludeAps` nunca geram esse aviso. Veja [03-manutencao.md](03-manutencao.md).

### Quedas repetidas

Pega o AP "meio travado": o rádio continua no ar e com clientes, mas derruba os mesmos aparelhos várias vezes, mesmo com sinal bom, e os empurra para outros APs. As regras de travamento não pegam esse caso.

- A cada checagem, o monitor lê o registro de eventos da controladora (o mesmo da tela **Registros** do UniFi) da **última hora** e conta, por AP, as desconexões.
- Conta só as **quedas repetidas**: as desconexões além da primeira de cada aparelho. Assim, a saída para o almoço ou o fim do expediente (muitos aparelhos caindo uma vez cada) não conta.
- **Avisa com 20 quedas repetidas ou mais na última hora**, só no expediente. O limite veio de um ambiente real, em que APs saudáveis ficavam em até 10 por hora e um AP com defeito passou de 60. Ajuste-o para o seu.
- O aviso traz o total de desconexões, quantos aparelhos, o sinal mediano na hora da queda, as trocas para outros APs e os aparelhos mais afetados. Termina com o comando para reiniciar. Exemplo:
    ```
    Alerta - quedas repetidas - AP DEPOSITO: 58 desconexoes de 4 aparelhos nos ultimos 60 min
    com sinal mediano de -52 dBm (os mesmos aparelhos caindo de novo), alem de 41 trocas para outros APs.
    - Mais afetados: iPhone aa:01 (47x), iPhone bb:02 (8x)
    Para reiniciar, escreva: /reiniciar AP DEPOSITO
    ```
- Enquanto continuar, repete a cada 60 min. Avisa quando normalizar, depois de 2 checagens com menos da metade do limite (10). Às 18h, uma ocorrência aberta é encerrada sem aviso.
- Se a leitura do registro falhar, só essa regra fica de fora da checagem (com um aviso no `checagem-AAAA-MM.log`); as outras seguem normais.

### Aviso de reinício

- A cada checagem, o monitor compara o tempo ligado de cada AP com o da checagem anterior. Se diminuiu, o AP reiniciou, qualquer que tenha sido o motivo.
- **Reinício pedido pelo Chat:** a mensagem diz que o AP voltou e quem pediu.
- **Reinício fora do Chat** (pela controladora, por falta de energia ou sozinho): a mensagem diz o horário e até quando novos pedidos de reinício pelo Chat ficam bloqueados.
- A controladora não registra quem reiniciou o AP, por isso a mensagem não diz se foi a controladora ou uma falta de energia.
- Se o AP estava com alerta de "fora do ar", sai só o aviso "De volta", para não repetir.

### Canal saturado

- O monitor registra quando o uso de um canal (2,4 ou 5 GHz) passa de **80% por 3 checagens seguidas** no expediente (cerca de 15 min). Registra também quando ele volta ao normal, depois de 2 checagens abaixo de 80%.
- Cada registro informa:
    - o uso do canal;
    - quanto desse uso é **deste AP** (tráfego dos nossos clientes) e quanto é **de fora** (outros APs no mesmo canal e redes vizinhas);
    - o aparelho com mais tráfego no AP;
    - os outros APs nossos no mesmo canal.
- Exemplo:
    ```
    CANAL SATURADO: AP ESCRITORIO 5 GHz canal 36 - uso 91% (deste AP 78%, de fora 13%) desde 09:05. Maior consumo: NOTE-010 1,9 MB/s. No mesmo canal: AP RECEPCAO 76%.
    CANAL NORMALIZADO: AP ESCRITORIO 5 GHz canal 36 - durou 50 min (desde 09:05), pico 93%
    ```
- **Começa em modo registro** (`"mode": "log"`): grava em `logs\saturacao-AAAA-MM.log` e não manda nada ao Chat. Para ver os registros, use o comando `/saturacao` no Chat ou abra o arquivo. Depois de 1 a 2 semanas, avalie os registros e, se fizer sentido, mude para `"mode": "alert"` para receber os avisos no Chat.

### Resumo semanal

Toda **segunda às 8h** (na primeira checagem depois desse horário), o monitor manda ao Chat o resumo dos dias anteriores:

- travamentos (alertas) por AP;
- reinícios pelo Chat e fora do Chat;
- APs que ficaram fora do ar;
- APs com quedas repetidas;
- ocorrências de canal saturado;
- uso médio dos canais no expediente, com os três mais altos;
- parcela de aparelhos conectados em 2,4 GHz;
- versão de firmware dos APs.

O primeiro resumo depois da instalação cobre só os dias desde a instalação. A qualquer momento, o comando `/resumo` mostra a semana até agora.

### Vigia (o monitor vigiando a si mesmo)

- **Monitor parado:** o ouvinte confere a cada minuto quando foi a última checagem. Se ela atrasar mais de 15 min no expediente, ou mais de 75 min fora dele, o ouvinte avisa no Chat uma vez, com o último erro registrado. Avisa de novo quando as checagens voltarem.
- **Ouvinte parado:** o ouvinte grava um sinal de vida a cada minuto. Se a checagem não vir sinal por 10 min, avisa que os comandos do Chat não estão respondendo. Avisa de novo quando ele voltar.
- **Limite:** se o servidor inteiro desligar, os dois param juntos e ninguém avisa. Nesse caso, a falta do resumo de segunda e a falta de resposta ao `/status` são os sinais.

## Por dentro

### Arquivos

| Arquivo | Função |
| --- | --- |
| `common.ps1` | Biblioteca usada pelos outros scripts: configuração, logs, estado em JSON, acesso à controladora, regras de detecção, resumo semanal, vigia, Google (token da conta de serviço, Chat, Pub/Sub) e leitura dos comandos |
| `Checar-Radios5G.ps1` | A checagem (tarefa a cada 5 min) |
| `Ouvir-ComandosChat.ps1` | O ouvinte de comandos (tarefa sempre ligada) |
| `Configurar.ps1` | Configuração inicial: grava a senha da controladora cifrada, mostra e grava a impressão digital do certificado, testa o acesso |
| `Instalar-Tarefas.ps1` | Cria as duas tarefas agendadas |
| `config.example.json` | Modelo do `config.json` |

Arquivos criados no servidor durante o uso (não copie de um servidor para outro sem motivo):

| Arquivo | Conteúdo |
| --- | --- |
| `config.json` | Ajustes deste servidor |
| `segredos\unifi-cred.xml` | Usuário e senha da controladora, cifrados para a conta do monitor (DPAPI) |
| `segredos\conta-servico.json` | Chave da conta de serviço do Google |
| `estado-checagem.json` | Memória da checagem: situação de cada AP (pelo MAC), aparelhos que usam 5 GHz (`_dualband`), semana em andamento (`_semana`), vigia (`_vigia`), última checagem (`_meta`) |
| `estado-ouvinte.json` | Sinal de vida do ouvinte e situação do vigia da checagem. Os pedidos de reinício abertos ficam só na memória do ouvinte: se ele reiniciar, o pedido se perde e é só pedir de novo |
| `reinicios-chat.json` | Reinícios pedidos pelo Chat, para a checagem dizer quem pediu |

Os arquivos de estado são gravados primeiro num arquivo temporário e depois trocados de uma vez, para não corromper se o servidor desligar no meio. Se um deles for apagado, o monitor recomeça do zero (perde a memória de 5 GHz e a contagem da semana), sem outros efeitos.

### Ciclo da checagem

1. Decide se roda agora (sempre no expediente; fora dele, se já passou `offHoursIntervalMinutes` desde a última).
2. Entra na controladora (`/api/login`), lê os dispositivos (`stat/device`), os clientes (`stat/sta`) e o registro de eventos de clientes da última hora (`/v2/api/site/<site>/system-log/all`, categoria `CLIENT_DEVICES`), e sai.
3. Atualiza a memória de aparelhos que já usaram 5 GHz e monta um retrato de cada AP: clientes por banda, uso do canal, transmissão e recepção próprias, pacotes enviados, tempo ligado e cliente que mais consome.
4. Grava a linha de métricas em `logs\metricas-*.log`.
5. Roda as regras. Cada regra é uma função `Get-...Actions` que recebe a configuração, o estado e os dados, atualiza o estado e devolve uma lista de ações (`Kind` = tipo, `Text` = mensagem): vigia do ouvinte, reinícios, fora do ar, travamento, quedas repetidas, saturação e resumo semanal.
6. Envia as ações ao Chat ou ao log, conforme o tipo. Se o envio falhar, o estado é desfeito para tentar de novo na próxima checagem.
7. Grava o estado.

### Ciclo do ouvinte

- A cada volta, busca até 10 mensagens na assinatura Pub/Sub `monitor-wifi-sub` (pull). Sem mensagens, espera 2 s.
- Cada mensagem é um evento do Chat: comando `/` (pelo ID do comando), menção ao app, mensagem direta ou clique em botão. O ouvinte confere quem mandou, executa e responde no espaço.
- A cada minuto grava o sinal de vida e confere se a checagem está em dia (vigia).
- O reinício usa `cmd/devmgr` com `cmd = restart` na controladora, só depois do clique em **Reiniciar agora** e das conferências (tempo desde o último reinício, AP no ar).
- A tarefa reinicia o ouvinte sozinha se ele cair (até 999 vezes, a cada 1 min) e o inicia com o Windows.

### Acesso ao Google

- O script assina um token (JWT) com a chave da conta de serviço e o troca por um token de acesso, sem bibliotecas extras.
- Mensagens: Google Chat API (`spaces.messages.create` e `update`), como app.
- Comandos: o Google Chat publica os eventos no tópico Pub/Sub `monitor-wifi`; o ouvinte busca na assinatura e confirma (`acknowledge`) cada mensagem tratada.

### APIs da controladora usadas e úteis para análise

| Endereço | Para que |
| --- | --- |
| `POST /api/login` e `/api/logout` | Entrar e sair (sessão por cookie e cabeçalho `X-Csrf-Token`) |
| `GET /api/s/<site>/stat/device` | APs: `radio_table`, `radio_table_stats` (`cu_total`, `cu_self_tx`, `cu_self_rx`, `num_sta`, canal, potência), `vap_table` (`tx_packets`), `uptime`, `state`, `last_seen`, `version` |
| `GET /api/s/<site>/stat/sta` | Clientes: AP, banda, sinal, taxa, tempo conectado, consumo |
| `POST /api/s/<site>/cmd/devmgr` | `{"cmd":"restart","mac":"..."}` reinicia um AP |
| `GET /api/s/<site>/rest/wlanconf` | Configuração das redes (fast roaming, BSS transition, taxa mínima) |
| `POST /v2/api/site/<site>/system-log/all` | Registro de eventos (o da tela Registros). Corpo: `timestampFrom`, `timestampTo` (ms), `pageSize` (até 1000), `pageNumber`, `categories` (`CLIENT_DEVICES`, `AUDIT`, `UNIFI_DEVICES` etc.). Guarda cerca de 12 dias |
| `GET /v2/api/site/<site>/radio-ai/isolation-matrix` | Quanto cada AP enxerga os outros, por canal |

Na versão testada (10.3.x), `stat/event` e `stat/alarm` vêm vazios; use o `system-log`.

### Controladora com UniFi OS

O código foi feito para o UniFi Network Server clássico. Em consoles com UniFi OS e no UniFi OS Server, o acesso muda. **Isto não foi testado neste projeto**; as informações vêm de clientes da comunidade, então confirme na sua versão:

| Item | Clássico (este código) | UniFi OS |
| --- | --- | --- |
| Porta | 8443 | 443 nos consoles; 11443 no UniFi OS Server |
| Login | `/api/login` | `/api/auth/login` |
| Endereços da API | `/api/s/<site>/...` e `/v2/api/...` | Os mesmos, com `/proxy/network` na frente |
| Proteção CSRF | Cookie `csrf_token` | Token devolvido no cabeçalho da resposta do login, exigido nas chamadas `POST` |

Funções a adaptar, todas no `common.ps1`: `Connect-Unifi`, `Invoke-UnifiApi` e `Disconnect-Unifi`. As regras não mudam se os dados vierem com os mesmos campos.

### Como acrescentar uma regra nova

1. Em `common.ps1`, crie uma função `Get-<Nome>Actions($Config, [hashtable]$State, ..., [datetime]$Now, [bool]$BusinessHours)` no mesmo modelo de `Get-OfflineActions` ou `Get-DisconnectActions`: guarde a situação de cada AP em `$State[<mac>]`, use `reminderMinutes` para lembretes, chame `Add-WeeklyEvent` no primeiro alerta e devolva a lista com `return , $actions`.
2. Em `Checar-Radios5G.ps1`, acrescente a função na linha que monta `$actions` e trate o `Kind` novo no `switch`.
3. Ponha os ajustes em `detection.<nome>` com valores padrão no código (o `config.json` dos servidores não precisa ter o campo).
4. Se a regra contar para o resumo, acrescente a linha em `Format-WeeklySummary`.
5. Teste com dados inventados (veja `testes\Testar-Quedas.ps1`) antes de copiar para o servidor.

### Cuidados com o Windows PowerShell 5.1

- O PowerShell não diferencia maiúsculas: `$aps` e `$Aps` são a mesma variável.
- Para devolver uma lista que pode estar vazia, use `return , $lista`.
- `ConvertFrom-Json` devolve objetos, não hashtables. O estado é convertido com `ConvertTo-HashtableDeep`.
- Grave os `.ps1` em UTF-8 com BOM. As mensagens do Chat ficam sem acento no código para evitar problemas de codificação.

## Ajustes (config.json)

Todos os campos abaixo, menos os do Google e da controladora, são opcionais. Se um campo não estiver no `config.json`, vale o padrão.

| Campo | Padrão | Para que serve |
| --- | --- | --- |
| `excludeAps` | lista vazia | APs ignorados por todo o monitor. Veja [03-manutencao.md](03-manutencao.md) |
| `allowAlertSpaceMembers` | true | Qualquer membro do espaço de alertas pode dar comandos (`false` = só `allowedUsers`) |
| `allowedUsers` | lista vazia | E-mails que podem dar comandos fora do espaço de alertas |
| `detection.businessHours` | 7h–18h, seg–sex | Expediente, com checagem a cada 5 min (`days`: 0 = domingo) |
| `detection.holidays` | feriados nacionais até 2027 | Datas tratadas como fora do expediente (`AAAA-MM-DD`). Inclua os feriados estaduais e municipais |
| `detection.offHoursIntervalMinutes` | 60 | Intervalo da checagem fora do expediente |
| `detection.reminderMinutes` | 60 | Intervalo do lembrete enquanto o problema continuar, no expediente |
| `detection.offHoursReminderMinutes` | 120 | O mesmo, fora do expediente |
| `detection.minStrongClients24` | 5 | Regra de clientes: mínimo de clientes fortes em 2,4 GHz |
| `detection.strongSignalDbm` | −67 | Regra de clientes: o que conta como sinal forte |
| `detection.consecutiveChecks` | 2 | Regra de clientes: checagens seguidas antes de alertar (cerca de 10 min) |
| `detection.clientRuleBusinessHoursOnly` | true | A regra de clientes só vale no expediente (`false` = vale sempre) |
| `detection.dualBandMemoryDays` | 30 | Por quantos dias o monitor lembra que um aparelho usa 5 GHz |
| `detection.silentRadio.mode` | `log` se o campo não existir | Rádio mudo: `log` só registra; `alert` também avisa no Chat. Observe os registros por alguns dias antes de mudar para `alert` |
| `detection.silentRadio.consecutiveChecks` | 3 | Rádio mudo: checagens seguidas para disparar, no expediente |
| `detection.silentRadio.offHoursConsecutiveChecks` | 2 | O mesmo, fora do expediente |
| `detection.offline.enabled` | true | Liga o aviso de AP fora do ar |
| `detection.offline.minutes` | 10 | Minutos sem contato antes de avisar |
| `detection.disconnects.enabled` | true | Liga o aviso de quedas repetidas |
| `detection.disconnects.mode` | `alert` | Quedas repetidas: `alert` avisa no Chat; `log` só registra no `checagem-AAAA-MM.log` |
| `detection.disconnects.threshold` | 20 | Quedas repetidas (além da primeira de cada aparelho) na janela que disparam o aviso |
| `detection.disconnects.windowMinutes` | 60 | Janela de tempo contada, em minutos |
| `detection.saturation.mode` | `log` | Canal saturado: `log` só registra; `alert` também avisa no Chat |
| `detection.saturation.thresholdPercent` | 80 | Uso do canal que conta como saturado |
| `detection.saturation.consecutiveChecks` | 3 | Checagens seguidas acima do limite (cerca de 15 min) |
| `summary.enabled` | true | Liga o resumo semanal |
| `summary.dayOfWeek` | 1 | Dia do resumo (0 = domingo, 1 = segunda...) |
| `summary.hour` | 8 | Hora do resumo |
| `watchdog.enabled` | true | Liga os avisos de monitor parado e ouvinte parado |
| `watchdog.checkerMaxMinutes` | 15 | Atraso da checagem que gera aviso, no expediente (fora dele, soma o intervalo de 60 min) |
| `watchdog.listenerMaxMinutes` | 10 | Tempo sem sinal do ouvinte que gera aviso |
| `restart.cooldownMinutes` | 30 | Intervalo mínimo entre reinícios do mesmo AP |
| `restart.confirmTimeoutMinutes` | 5 | Validade dos botões de confirmação de reinício |

