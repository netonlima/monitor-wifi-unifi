# Monitor de WiFi UniFi

Vigia os pontos de acesso (APs) UniFi e avisa num espaço do Google Chat quando:

- um rádio de 5 GHz trava, mesmo com o AP ligado e "online" na controladora;
- um AP fica fora do ar;
- um AP fica derrubando as conexões dos aparelhos (quedas repetidas);
- um AP reinicia;
- o próprio monitor para.

Pelo próprio Chat, a equipe consulta a situação dos APs e reinicia um deles, com confirmação por botão. Toda segunda-feira chega um resumo da semana.

Feito em **Windows PowerShell 5.1**, que já vem no Windows. Não instala nada, não usa banco de dados e não abre nenhuma porta para a internet.

## Como funciona

```mermaid
flowchart LR
    A[Controladora UniFi] <-->|rede local| B[Servidor Windows<br/>checagem + ouvinte]
    B -->|alertas e respostas| C[Google Chat API]
    C --> D[Espaço de alertas]
    D -->|comandos| E[Cloud Pub/Sub]
    B -->|busca os comandos| E
```

| Parte | O que faz |
| --- | --- |
| `Checar-Radios5G.ps1` | A checagem: lê os APs a cada 5 min no expediente (1 vez por hora fora dele), aplica as regras e envia os alertas |
| `Ouvir-ComandosChat.ps1` | O ouvinte: fica sempre ligado, recebe os comandos do Chat e responde |
| `Configurar.ps1` | Configuração inicial: senha da controladora, certificado e testes |
| `Instalar-Tarefas.ps1` | Cria as duas tarefas agendadas do Windows |
| `common.ps1` | Biblioteca usada pelos outros scripts |
| `config.example.json` | Modelo do arquivo de configuração |
| `testes\Testar-Quedas.ps1` | Testes automáticos, com dados inventados |

## Comandos no Chat

| Comando | O que faz |
| --- | --- |
| `/status` | Aparelhos em 2,4 e 5 GHz de cada AP |
| `/reiniciar <AP>` | Reinicia um AP, depois da confirmação |
| `/confirmar <código>` | Confirma o reinício se o botão não funcionar |
| `/resumo` | Resumo da semana até agora |
| `/saturacao` | Canais muito ocupados nos últimos 7 dias |
| `/ajuda` | Lista os comandos |

## Requisitos

- **Controladora:** UniFi Network Server (o aplicativo clássico, normalmente na porta 8443). Testado na versão 10.3.x, com APs U7LR, U7LT e U7PG2.
- **Servidor:** Windows sempre ligado, com acesso à controladora e saída HTTPS para a internet.
- **Chat:** Google Workspace, com permissão para criar um projeto no Google Cloud e um app do Chat.

**Ainda não funciona sem adaptação em:**

- consoles com **UniFi OS** (Cloud Gateway, Dream Machine, Cloud Key, UniFi OS Server). O login e os endereços da API são diferentes. Veja [o que muda](docs/04-referencia-tecnica.md#controladora-com-unifi-os);
- **Teams, Telegram, Slack** ou outro chat. Veja [05-outros-chats.md](docs/05-outros-chats.md).

## Por onde começar

| Quero | Vá para |
| --- | --- |
| Instalar com a ajuda de uma IA | [PROMPT-INSTALACAO-IA.md](PROMPT-INSTALACAO-IA.md) |
| Instalar seguindo o passo a passo | [docs/01-instalacao.md](docs/01-instalacao.md) |
| Ensinar a equipe a usar | [docs/02-guia-de-uso.md](docs/02-guia-de-uso.md) |
| Cuidar do monitor no dia a dia | [docs/03-manutencao.md](docs/03-manutencao.md) |
| Entender as regras, ajustes e o código | [docs/04-referencia-tecnica.md](docs/04-referencia-tecnica.md) |
| Usar outro chat | [docs/05-outros-chats.md](docs/05-outros-chats.md) |

## Segurança

- **Nunca publique** o `config.json`, a pasta `segredos`, os `logs` nem os arquivos `estado-*.json`. O `.gitignore` já os deixa de fora, mas ele só protege quem usa o Git: num envio manual pelo site, confira os arquivos.
- A senha da controladora fica cifrada pelo Windows (DPAPI) e só abre na conta e no servidor em que foi gravada.
- O monitor só aceita o certificado da controladora que você conferiu na configuração.
- Quem está no espaço de alertas pode reiniciar APs. Coloque nele só quem precisa.
- Se uma chave ou senha for publicada por engano, **troque-a**. Apagar o arquivo não basta, porque ele continua no histórico do Git.

## Limitações

- Se o servidor inteiro desligar, ninguém avisa. Os sinais são o `/status` sem resposta e a falta do resumo semanal.
- AP sem 5 GHz, ou com o 5 GHz desligado, não aparece no `/status` nem pode ser reiniciado pelo Chat. Só o aviso de fora do ar vale para ele.
- O monitor usa APIs internas do UniFi, sem garantia de que continuem iguais. Teste depois de atualizar a controladora.
- Reiniciar o AP resolve o travamento na hora, mas não corrige a causa, que pode ser o firmware.

Projeto independente, sem vínculo com a Ubiquiti ou o Google.

## Licença

[MIT](LICENSE). O código é fornecido sem garantia.
