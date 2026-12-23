# Usar outro chat no lugar do Google

É possível. Hoje o código só fala com o Google Chat, então a troca exige adaptar os scripts; não basta mudar o `config.json`. As regras de detecção, os textos dos alertas, o resumo, os logs e a parte da controladora continuam os mesmos.

| Chat | Só receber alertas | Alertas e comandos (`/status`, `/reiniciar`) | O que precisa |
| --- | --- | --- | --- |
| **Telegram** | Simples | **O mais simples dos três**: o servidor busca os comandos por conexão de saída, sem abrir porta | Criar o bot no @BotFather, guardar o token, colocar o bot no grupo e anotar o ID do grupo. Liberar a saída para `api.telegram.org` |
| **Microsoft Teams** | Simples: um fluxo do app Workflows (Power Automate) gera um endereço que publica no canal | Mais trabalhoso: exige um bot registrado no Azure e um endereço HTTPS público | Para alertas: permissão para criar o fluxo na equipe. Para comandos: conta no Azure, apoio do administrador do Microsoft 365 e um serviço intermediário na nuvem, para não abrir porta no servidor |
| **Slack** | Simples, com um webhook de entrada | Possível sem abrir porta, pelo Socket Mode (WebSocket) | Criar o app no Slack, instalar no espaço de trabalho e guardar os tokens |

O que muda no código:

- **Enviar mensagem:** `Send-ChatMessage` e `Update-ChatMessage`, no `common.ps1`.
- **Botões de reinício:** `New-RestartCard`. O formato dos botões é diferente em cada chat.
- **Receber comandos:** `Receive-PubSubMessages`, `Confirm-PubSubMessages`, `Resolve-SlashCommand` e `Get-ChatEventInfo`, no `common.ps1`, e o ciclo do `Ouvir-ComandosChat.ps1`.
- **Quem pode usar:** `Test-ChatUserAllowed`. Os usuários passam a ser identificados pelo ID do novo chat.
- **Configuração:** trocar o bloco `google` do `config.json`, guardar o token ou o endereço do webhook na pasta `segredos` e ajustar o teste do `Configurar.ps1`.

Se bastarem os alertas, sem comandos, a tarefa do ouvinte deixa de ser necessária. Nesse caso, desligue também o vigia (`watchdog`), e os reinícios passam a ser feitos pela controladora. Antes de escolher, confira se a empresa permite o chat, porque os alertas levam nomes de APs e de aparelhos. Teste em um grupo separado antes de trocar. Os serviços mudam as regras com o tempo: confirme na documentação oficial (informações conferidas em dezembro de 2026).

## Cuidados ao adaptar

- Mantenha as mesmas proteções do reinício: confirmação, validade de 5 minutos, só quem pediu confirma e intervalo mínimo por AP.
- Aceite comandos só do grupo configurado e confira o ID de quem enviou.
- Ajuste o destaque do texto: as mensagens usam `**negrito**` e listas com `-`, e cada chat tem o próprio formato e limite de tamanho.
- No Telegram, a busca de comandos (`getUpdates`) não funciona se o bot tiver um webhook configurado. Confirme cada lote avançando o `offset`, para não repetir um comando.
- No Teams, os antigos conectores do Office 365 foram descontinuados. Use o app Workflows.
- Trate o token e o endereço do webhook como senha: só na pasta `segredos`, nunca no Git.

## Documentação oficial

- [Google Chat API](https://developers.google.com/workspace/chat)
- [Telegram Bot API](https://core.telegram.org/bots/api)
- [Teams: webhooks e Workflows](https://learn.microsoft.com/en-us/microsoftteams/platform/webhooks-and-connectors/how-to/add-incoming-webhook)
- [Teams: bot atrás de firewall](https://learn.microsoft.com/en-us/azure/architecture/example-scenario/teams/securing-bot-teams-channel)
- [Slack: Socket Mode](https://docs.slack.dev/apis/events-api/using-socket-mode/)
