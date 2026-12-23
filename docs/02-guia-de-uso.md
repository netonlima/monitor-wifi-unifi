# Guia de uso

Para quem está no espaço de alertas. Os nomes e números são exemplos. As mensagens do app saem sem acento de propósito.

**AP** é a antena que distribui o WiFi em cada área. A maioria tem duas faixas: **5 GHz** (rápida) e **2,4 GHz** (mais lenta, com alcance maior).

## Enviar um comando

1. Abra o espaço de alertas no Google Chat.
2. Digite `/` e escolha o comando na lista.
3. Complete, se precisar (por exemplo, com o nome do AP), e envie.

O comando e a resposta aparecem para todos do espaço.

## Ver a situação: `/status`

> **Monitor WiFi:** @Ana **Situacao atual:**
>
> - AP ESCRITORIO: 2,4 GHz 8 | 5 GHz 21 (canal 149)
> - AP FINANCEIRO: 2,4 GHz 9 | 5 GHz 0 (canal 165) - **5 GHz sem clientes**
> - AP RECEPCAO: 2,4 GHz 1 | 5 GHz 11 (canal 48)

- **"5 GHz sem clientes"** é sinal de possível travamento. Se continuar, o alerta chega sozinho.
- **5 GHz com 0, sem esse destaque,** costuma ser normal: não há ninguém usando.
- **AP que não aparece** está fora do ar, desligado ou na lista de ignorados.

## Reiniciar um AP: `/reiniciar`

1. Envie `/reiniciar` e o nome do AP, por exemplo `/reiniciar financeiro`. Pode ser parte do nome.
2. Confira o nome na resposta e clique em **Reiniciar agora**. Os botões valem por 5 minutos e só quem pediu pode clicar.

    > **Monitor WiFi:** @Ana Confirma o reinicio de **AP FINANCEIRO**? Ele tem 9 clientes em 2,4 GHz e 0 em 5 GHz, que ficarao sem WiFi por cerca de 2 minutos.
    >
    > `[ Reiniciar agora ]` `[ Cancelar ]`

3. Espere. Os aparelhos reconectam sozinhos e o monitor avisa quando o AP voltar.

Se o botão não funcionar, envie `/confirmar` com o código da mensagem.

**Antes de reiniciar, lembre:** todos os aparelhos daquele AP ficam sem WiFi por cerca de 2 minutos. Se outro AP se conecta por ele sem cabo, os dois caem. Reinicie uma vez; se o problema voltar, avise a TI.

| Se o app responder | Faça |
| --- | --- |
| "Nenhum AP encontrado para..." | Veja o nome certo com `/status` |
| "Mais de um AP corresponde a..." | Escreva o nome mais completo |
| "... foi reiniciado ha X minutos..." | Aguarde: há um intervalo de 30 minutos por AP |
| "Pedido de reinicio invalido ou expirado..." | Envie `/reiniciar` de novo |
| "Somente quem pediu o reinicio pode..." | Quem pediu deve clicar, ou faça um pedido seu |

## O que fazer em cada aviso

| A mensagem começa com | Significa | O que fazer |
| --- | --- | --- |
| **Alerta - (nome do AP)** | Rádio de 5 GHz travado | Reiniciar o AP |
| **Alerta - quedas repetidas** | O AP derruba os mesmos aparelhos várias vezes | Reiniciar o AP. Se voltar no mesmo dia, avisar a TI |
| **Alerta - AP fora do ar** | Sem energia ou sem rede | Ver a energia e o cabo. Reiniciar pelo Chat não resolve |
| **Continua** | Lembrete de um problema não resolvido | Agir como no primeiro alerta |
| **Normalizado**, **Quedas normalizadas** ou **De volta** | O problema passou | Nada |
| **Fim do expediente** | O alerta foi encerrado, porque à noite o 5 GHz vazio é normal | Nada |
| **Reiniciado pelo Chat** ou **fora do Chat** | O AP reiniciou e voltou | Nada. Se repetir muito, avisar a TI |
| **Resumo semanal do WiFi** | Balanço da semana | Só leitura |
| **Monitor parado** | As verificações pararam | **Avisar a TI** |
| **Ouvinte de comandos parado** | Os comandos não respondem, mas os alertas continuam | **Avisar a TI** |

## Consultas

- `/resumo`: travamentos, reinícios, quedas e uso dos canais na semana até agora.
- `/saturacao`: momentos em que um canal passou de 80% de uso nos últimos 7 dias. Ajuda a explicar lentidão. "Deste AP" é o tráfego dos aparelhos dele; "de fora" vem de outras redes ou APs.

## Dúvidas comuns

- **Os comandos `/` não aparecem.** Seu acesso ao app pode não estar liberado. Fale com a TI.
- **O app não respondeu.** Espere um minuto e tente de novo. Se continuar, avise a TI.
- **O WiFi está ruim e não chegou alerta.** Avise a TI com o local, o horário e o nome do aparelho. O problema pode ser do aparelho, da internet ou de excesso de uso.
- **Posso testar o `/reiniciar`?** Sim, até a tela dos botões. Clique em **Cancelar** e nada acontece.
