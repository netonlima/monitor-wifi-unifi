# Instalação

Passo a passo para um ambiente novo, com Google Chat. Para outro chat, veja antes [05-outros-chats.md](05-outros-chats.md).

## Antes de começar

Tenha em mãos:

- o endereço da controladora, por exemplo `https://192.168.1.10:8443`;
- o identificador do site: é o trecho do endereço do navegador depois de `/manage/`. No primeiro site costuma ser `default`;
- um servidor Windows sempre ligado, com conta de administrador;
- acesso para criar um projeto no Google Cloud;
- o horário de expediente e os feriados do local.

**Confira o tipo de controladora.** Se o endereço não usa a porta 8443 e a tela inicial é a do UniFi OS, o código precisa de adaptação. Veja [Controladora com UniFi OS](04-referencia-tecnica.md#controladora-com-unifi-os).

Teste o acesso a partir do servidor (troque o IP). `TcpTestSucceeded` deve ser **True** nos dois:

```powershell
Test-NetConnection 192.168.1.10 -Port 8443
```

```powershell
Test-NetConnection chat.googleapis.com -Port 443
```

## Passo 1 – Usuário na controladora

1. Crie um **administrador local** só para o monitor (por exemplo `monitor-wifi`), com senha forte e sem verificação em duas etapas.
2. Dê a menor permissão que ainda permita **reiniciar dispositivos**. Se houver "Somente leitura" com essa opção, use-a.
3. Entre com esse usuário e confira se ele abre a tela **Registros** (Logs). O aviso de quedas repetidas depende dela.

## Passo 2 – Google Cloud

1. Em [console.cloud.google.com](https://console.cloud.google.com), crie um projeto e anote o **ID do projeto**.
2. Em **APIs e serviços → Biblioteca**, ative a **Google Chat API** e a **Cloud Pub/Sub API**.
3. Em **Pub/Sub → Tópicos**, crie o tópico `monitor-wifi`:
    1. nas permissões do tópico, adicione `chat-api-push@system.gserviceaccount.com` com o papel **Publicador do Pub/Sub**;
    2. crie a assinatura `monitor-wifi-sub`, do tipo **Pull**.
4. Em **IAM → Contas de serviço**, crie a conta `monitor-wifi-bot`:
    1. na assinatura `monitor-wifi-sub`, dê a essa conta o papel **Assinante do Pub/Sub**;
    2. na conta de serviço, em **Chaves → Adicionar chave → JSON**, baixe o arquivo. Guarde-o com cuidado, porque ele dá acesso ao app. Se a criação de chaves estiver bloqueada, fale com o administrador do Google Cloud.
5. Em **Google Chat API → Configuração**:
    - nome do app: `Monitor WiFi`, com avatar e descrição à sua escolha;
    - ative os recursos interativos: **Receber mensagens 1:1** e **Participar de espaços e conversas em grupo**;
    - se aparecer a opção de criar o app como complemento do Workspace, deixe **desmarcada**;
    - conexão: **Cloud Pub/Sub**, com o tópico `projects/<ID-DO-PROJETO>/topics/monitor-wifi`;
    - visibilidade: só as pessoas que vão usar. O mais prático é um grupo do Google.
6. Na mesma tela, em **Comandos**, cadastre os seis abaixo como **Comando de barra**, sem caixa de diálogo. **O código usa o ID**, então mantenha os números:

    | ID | Nome | Descrição (até 50 caracteres) |
    | --- | --- | --- |
    | 1 | `/status` | Aparelhos em cada AP |
    | 2 | `/reiniciar` | Reinicia um AP, com confirmação |
    | 3 | `/confirmar` | Confirma o reinício pelo código |
    | 4 | `/resumo` | Resumo da semana até agora |
    | 5 | `/saturacao` | Canais saturados nos últimos 7 dias |
    | 6 | `/ajuda` | Lista os comandos |

7. Salve. Se depois o Chat não deixar adicionar o app, o administrador do Workspace precisa permitir apps do Chat no Admin Console.

## Passo 3 – Servidor

1. Copie os arquivos do projeto para `C:\monitor-wifi-unifi`. Abra o PowerShell **como Administrador** e libere-os:

    ```powershell
    Get-ChildItem C:\monitor-wifi-unifi -Recurse | Unblock-File
    ```

2. Crie uma conta local do Windows para rodar o monitor (por exemplo `svc-monitorwifi`), sem privilégio de administrador. Ela precisa de:
    - permissão para **modificar** a pasta `C:\monitor-wifi-unifi`, onde grava configuração, logs e estado;
    - o direito **Fazer logon como um trabalho em lotes**. Se a tarefa falhar por falta dele, inclua a conta em `secpol.msc` → Políticas Locais → Atribuição de direitos de usuário.

3. Crie o arquivo de configuração:

    ```powershell
    Copy-Item C:\monitor-wifi-unifi\config.example.json C:\monitor-wifi-unifi\config.json
    ```

    ```powershell
    notepad C:\monitor-wifi-unifi\config.json
    ```

    Preencha:

    | Campo | Valor |
    | --- | --- |
    | `unifi.baseUrl` | Endereço da controladora, com a porta |
    | `unifi.site` | Identificador do site |
    | `google.projectId` | ID do projeto do Google |
    | `detection.businessHours` | Início, fim e dias do expediente (0 = domingo) |
    | `detection.holidays` | Feriados. O modelo traz os nacionais do Brasil até 2027 |
    | `excludeAps` | APs que devem ser ignorados, com o nome igual ao da controladora |
    | `allowedUsers` | E-mails que podem usar o app em conversa direta. Pode ficar vazio |

    Deixe `certSha256` e `alertSpace` vazios por enquanto.

4. Crie a pasta `segredos` e coloque nela a chave do Google, com o nome `conta-servico.json`.

5. Abra um PowerShell **com a conta do monitor** e rode a configuração:

    ```powershell
    runas /user:svc-monitorwifi powershell
    ```

    ```powershell
    cd C:\monitor-wifi-unifi; .\Configurar.ps1
    ```

    Ela pede o usuário e a senha da controladora e mostra a impressão digital do certificado. Compare com a do navegador e só responda `s` se for igual. No fim, lista os APs encontrados.

    Se o Windows disser que a execução de scripts está desabilitada, libere só nesta janela e tente de novo:

    ```powershell
    Set-ExecutionPolicy -Scope Process RemoteSigned
    ```

6. Descubra o identificador do espaço. Na mesma janela, inicie o ouvinte:

    ```powershell
    .\Ouvir-ComandosChat.ps1
    ```

    No Google Chat, crie o espaço de alertas e adicione o app `Monitor WiFi`. Ele responde com o identificador (`spaces/...`). Coloque-o em `google.alertSpace`, no `config.json`, e pare o ouvinte com Ctrl+C.

7. Teste. O comando manda ao espaço a situação de todos os APs:

    ```powershell
    .\Checar-Radios5G.ps1 -Teste
    ```

8. Num PowerShell **como Administrador**, crie as tarefas agendadas. Informe a conta do monitor e a senha dela:

    ```powershell
    C:\monitor-wifi-unifi\Instalar-Tarefas.ps1
    ```

## Passo 4 – Conferir

- No Chat, `/status` responde com a lista de APs.
- `/reiniciar <AP>` mostra os botões. Clique em **Cancelar**: nada acontece com o AP.
- Depois de 5 a 10 minutos, `logs\metricas-AAAA-MM.log` tem linhas novas. Fora do expediente, espere até 1 hora.
- `logs\checagem-AAAA-MM.log` não tem linhas com `ERRO`.

## Passo 5 – Ajustar nas primeiras semanas

| Regra | Como começa | O que observar |
| --- | --- | --- |
| Rádio travado (clientes) | Avisando | Precisa de cerca de meio dia de expediente para aprender quais aparelhos usam 5 GHz |
| Rádio mudo | **Só registrando** | Veja as linhas `RADIO MUDO` no log. Se só aparecerem em travamentos reais, mude `silentRadio.mode` para `"alert"` |
| Quedas repetidas | Avisando com 20 ou mais por hora | Se houver alarme falso, aumente `disconnects.threshold` |
| Canal saturado | Só registrando | Use `/saturacao`. Mude para `"alert"` se os avisos forem úteis |

O rádio mudo começa só registrando porque depende da rede: com a taxa mínima do 5 GHz alta, um AP bom pode parecer mudo.
