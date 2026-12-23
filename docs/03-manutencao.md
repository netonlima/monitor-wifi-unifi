# Manutenção

Os comandos são no **PowerShell como Administrador**, no servidor do monitor, e supõem a pasta `C:\monitor-wifi-unifi` e a conta `svc-monitorwifi`. Troque se usou outros nomes.

## Ficha do ambiente (preencha e guarde fora do Git)

| Item | Valor |
| --- | --- |
| Servidor do monitor (nome e IP) | |
| Pasta | `C:\monitor-wifi-unifi` |
| Conta do Windows que roda as tarefas | |
| Endereço, versão e site da controladora | |
| Usuário do monitor na controladora | |
| Projeto do Google Cloud | |
| Espaço do Chat | |
| Responsável | |

## Verificar a saúde

1. Tarefas agendadas:

    ```powershell
    $t = Get-ScheduledTask -TaskName "MonitorWifi*"
    $t | Format-Table TaskName, State
    $t | Get-ScheduledTaskInfo | Format-Table TaskName, LastRunTime, LastTaskResult
    ```

    | Tarefa | Normal |
    | --- | --- |
    | `MonitorWifi - Checagem 5 GHz` | **Ready**, último resultado **0** |
    | `MonitorWifi - Comandos Chat` | **Running**, último resultado **267009** ("em execução") |

2. Última checagem. Deve ter menos de 5 minutos no expediente, ou cerca de 1 hora fora dele:

    ```powershell
    $mes = Get-Date -Format yyyy-MM
    Get-Content "C:\monitor-wifi-unifi\logs\metricas-$mes.log" -Tail 1 -Encoding UTF8
    ```

3. Últimos alertas e erros:

    ```powershell
    $mes = Get-Date -Format yyyy-MM
    Get-Content "C:\monitor-wifi-unifi\logs\checagem-$mes.log" -Tail 20 -Encoding UTF8
    ```

4. No Chat, envie `/status`.

## Tarefas comuns

### Reiniciar o ouvinte

Quando o app não responde, ou depois de mudar o `config.json` ou os scripts:

```powershell
Stop-ScheduledTask -TaskName "MonitorWifi - Comandos Chat"
Start-ScheduledTask -TaskName "MonitorWifi - Comandos Chat"
```

A checagem não precisa ser reiniciada: ela lê os arquivos a cada rodada.

### Mudar o config.json

1. Faça uma cópia:

    ```powershell
    cd C:\monitor-wifi-unifi
    $quando = Get-Date -Format yyyyMMdd-HHmm
    Copy-Item config.json "config-copia-$quando.json"
    ```

2. Edite com o Bloco de Notas.
3. Confira se continua válido. Se der erro, falta ou sobra vírgula ou aspas:

    ```powershell
    cd C:\monitor-wifi-unifi
    (Get-Content config.json -Raw -Encoding UTF8 | ConvertFrom-Json).detection
    ```

4. Reinicie o ouvinte.

A lista de campos está em [04-referencia-tecnica.md](04-referencia-tecnica.md#ajustes-configjson).

### Ignorar um AP

Para um AP desligado de propósito, coloque o nome **igual ao da controladora** em `excludeAps` e reinicie o ouvinte. Ele sai de todos os avisos e comandos:

```json
"excludeAps": ["AP DEPOSITO", "AP LABORATORIO"],
```

AP novo entra sozinho no monitor quando é adotado na controladora. AP retirado deve ser removido dela ou incluído em `excludeAps`.

### Dar ou tirar acesso

Adicione a pessoa ao espaço de alertas **e** à Visibilidade do app (Google Cloud → Google Chat API → Configuração). Para tirar, remova dos dois. Quem está no espaço pode reiniciar APs.

### Atualizar os scripts

1. Faça uma cópia dos `.ps1` atuais.
2. Copie os novos. **Não** substitua o `config.json` nem a pasta `segredos`.
3. Libere os arquivos e reinicie o ouvinte:

    ```powershell
    Get-ChildItem C:\monitor-wifi-unifi\*.ps1 | Unblock-File
    ```

4. Espere 5 minutos e verifique a saúde. Se falhar, volte a cópia.

### Pausar e religar

Pause as duas tarefas. Se pausar só uma, a outra avisa que ela parou.

```powershell
Get-ScheduledTask -TaskName "MonitorWifi*" | Stop-ScheduledTask
Get-ScheduledTask -TaskName "MonitorWifi*" | Disable-ScheduledTask
```

Para religar:

```powershell
Get-ScheduledTask -TaskName "MonitorWifi*" | Enable-ScheduledTask
Start-ScheduledTask -TaskName "MonitorWifi - Comandos Chat"
```

## Quando algo muda

| Mudança | O que fazer |
| --- | --- |
| Reinício do servidor | Nada. As tarefas voltam sozinhas |
| IP do servidor do monitor | Nada no `config.json`. Confira o firewall |
| Endereço da controladora | Mude `unifi.baseUrl` e rode o `Configurar.ps1` |
| Certificado novo ou senha nova na controladora | Rode o `Configurar.ps1` |
| Senha da conta do Windows | Rode o `Instalar-Tarefas.ps1`. Se um administrador **redefiniu** a senha, rode também o `Configurar.ps1` |
| Chave nova do Google | Substitua `segredos\conta-servico.json` e reinicie o ouvinte |
| Atualização da controladora | Verifique a saúde logo depois: as APIs podem mudar |
| Migração para o UniFi OS | Exige adaptação do código. Veja [a referência](04-referencia-tecnica.md#controladora-com-unifi-os) |

O `Configurar.ps1` roda sempre **com a conta do monitor**:

```powershell
runas /user:svc-monitorwifi powershell
```

```powershell
cd C:\monitor-wifi-unifi; .\Configurar.ps1
```

## Problemas comuns

| Sintoma | Causa provável | O que fazer |
| --- | --- | --- |
| App não responde ou "Ouvinte de comandos parado" | Tarefa parada ou sem internet | Reiniciar o ouvinte. Ver `comandos-AAAA-MM.log` |
| "ERRO ao ler a controladora" | Controladora, rede, senha ou certificado | Testar a porta. Se só o monitor falha, rodar o `Configurar.ps1` |
| Tarefa falha ao iniciar | Senha da conta ou `config.json` inválido | Validar o arquivo e rodar o `Instalar-Tarefas.ps1` |
| Erro de SSL/TLS com a controladora | O certificado mudou | Rodar o `Configurar.ps1` |
| "ERRO ao ler Pub/Sub" | Internet, chave ou permissão no Google | Conferir a conta de serviço e a assinatura |
| Comandos `/` não aparecem para alguém | Falta a Visibilidade do app | Ver "Dar ou tirar acesso" |
| "nao foi possivel ler o registro de quedas" | O usuário do monitor não acessa os Registros | Conferir a permissão dele na controladora |

## Rotina

- **Toda semana:** o resumo chegou? Algum AP com travamentos ou quedas demais?
- **Todo mês:** verificar a saúde, o espaço em disco (os logs não são apagados sozinhos) e quem está no espaço do Chat.
- **Todo fim de ano:** incluir os feriados do ano seguinte em `detection.holidays`.
- **Cópia de segurança:** guarde os scripts e o `config.json` em local restrito, e a chave do Google num cofre de senhas. O `unifi-cred.xml` não adianta copiar.

## Mudar para outro servidor

Pause as tarefas no servidor antigo **antes** de ligar o novo: dois monitores juntos repetem alertas e dividem os comandos. No novo, refaça o Passo 3 da [instalação](01-instalacao.md). Para manter o histórico da semana, copie também o `estado-checagem.json`.
