[English](README.md) · [Site](https://lucasruon.github.io/beiral/?lang=pt) · [Baixar](https://github.com/LucasRuon/beiral/releases/latest)

# Beiral

O Beiral é um app de código aberto para Mac que transforma o notch, ou o topo de uma tela sem ele, em um lugar para a
música, os arquivos, o histórico do que você copiou, as capturas de tela e pequenos widgets.

Ele fica na barra de menus. Leve o cursor ao meio da borda de cima da tela para abrir.

![O notch aberto no Início, com música tocando e os widgets ao lado](docs/images/pt/home.png)

## Instalar

Requer macOS 26 (Tahoe) ou posterior em um Mac com Apple Silicon.

### Pelo Terminal (recomendado)

```bash
curl -fsSL --retry 3 https://raw.githubusercontent.com/LucasRuon/beiral/main/scripts/install.sh | bash
```

Rode o mesmo comando para instalar ou atualizar. O script baixa a última versão, confere o SHA-256 da imagem de disco e
se o app está assinado com o certificado das releases do Beiral, copia o app para `/Applications` (ou atualiza a cópia em
`~/Applications`), remove a marca de quarentena e abre. Se a versão instalada for mais nova, ou for a mesma e estiver
assinada com esse certificado, nada muda; uma cópia da mesma versão que não seja a da release é substituída. Para
instalar uma versão específica, troque `| bash` por `| BEIRAL_VERSION=1.0.0 bash`.

### DMG

Baixe `Beiral-<versão>.dmg` na [última versão](https://github.com/LucasRuon/beiral/releases/latest), abra e arraste o
Beiral para **Aplicativos**. A versão também traz um arquivo `.sha256`:
`shasum -a 256 -c Beiral-<versão>.dmg.sha256`.

## Primeira abertura

O app **não é notarizado pela Apple**, então o macOS pode bloquear uma cópia baixada pelo navegador. Depois de conferir
que ela veio deste repositório, escolha um caminho:

- Abra **Ajustes do Sistema › Privacidade e Segurança**, procure o aviso sobre o Beiral e clique em **Abrir Mesmo
  Assim**.
- Ou rode `xattr -dr com.apple.quarantine /Applications/Beiral.app` no Terminal.

Na primeira abertura, um tour apresenta os recursos principais e deixa desligar o que você não vai usar.

## Recursos

- **Início** mostra o que está tocando no Mac, com capa e controles, ao lado dos widgets que você escolher.
- **Bandeja** guarda arquivos, links e texto no notch. O que você solta ali é copiado, e os originais ficam onde estão.
  Envie por AirDrop, converta ou compacte.
- **Cesta**: balance o que está arrastando e uma área de apoio abre perto do cursor.
- **Prateleira** do histórico: tecle ⌃⌘6 para buscar o que você copiou, filtrar, guardar favoritos e pinboards e colar no
  app em que estava.
- **Captura e gravação**: capturas de área, janela, tela inteira e com rolagem, texto e QR code lidos da tela, editor de
  imagem, imagens fixadas, gravação da tela em MP4 ou GIF e editor de vídeo. A área Captura também repete a última área
  (Área anterior), captura a tela inteira depois de uma contagem (Com timer), deixa selecionar uma área e só então
  escolher o que fazer com ela (Tudo em um), traz de volta a última captura (Reabrir última), abre uma imagem que você
  copiou (Imagem copiada), busca nas suas capturas (Histórico de capturas) e esconde os ícones da mesa.
- **Mensagens**: leia e responda as conversas do app Mensagens.
- **Agentes de IA**: acompanhe Claude Code, Codex, Cursor, Copilot CLI, Antigravity e Grok. Onde o agente permite, aprove
  pedidos pelo notch.
- **Widgets**: Calendário, Notas, To-dos, Pomodoro, Timers, Clipboard, Mirror, Pulse, Atalhos, Terminal,
  Prompter, Volume, Uso de IA e Clima.
- **Avisos**: volume, brilho e Caps Lock, bateria e carregador, timers, fones e downloads.
- **Tela de bloqueio** (desligada de fábrica): música e widgets com o Mac bloqueado.
- Download de vídeo a partir de um link copiado, pelo `yt-dlp` que você tiver instalado.
- Ações para o app Atalhos, extensão Compartilhar, itens no menu Serviços e, se você ligar, links `beiral://`.

As áreas que aparecem no menu do notch aberto, e se o menu mostra os nomes delas, você escolhe nos Ajustes. O Início
está sempre lá, e Widgets aparece enquanto um widget ligado não está no Início nem tem área própria.

![A Bandeja com alguns arquivos](docs/images/pt/shelf.png)

![A prateleira com o histórico do que foi copiado](docs/images/pt/clipboard.png)

![O editor de imagem com uma captura anotada](docs/images/pt/capture.png)

![A área Agentes acompanhando uma sessão](docs/images/pt/agents.png)

## Permissões, dados e rede

"Vem ligado" é o ajuste de fábrica. Toda permissão é opcional e libera só o recurso descrito. Cada permissão só é
solicitada quando você usa o recurso que precisa dela, com uma exceção em Música: se o Spotify ou o Apple Music está
aberto e o sistema ainda não informou nenhuma faixa, ou não responde, o Beiral lê o app direto e o macOS pode pedir
Automação por conta própria. "API privada do macOS" é uma interface que a Apple não documenta e que uma atualização do
macOS pode mudar ou remover.

| Recurso | Permissão pedida | O que lê ou grava | Para onde usa a internet | API privada do macOS | Vem ligado |
|---|---|---|---|---|---|
| Música | Nenhuma para ler o que o Mac está tocando. Automação quando o Spotify ou o Apple Music é lido diretamente (escolhido como fonte, ou quando a leitura do sistema não responde ou ainda não informou nenhuma faixa). Gravação de Tela e Áudio do Sistema para o espectro em tempo real, opcional | Título, artista, álbum, capa e posição da faixa | Só a capa do Spotify, pelo endereço que o Spotify informa, quando ele é lido diretamente | Sim: MediaRemote, carregado dentro do `/usr/bin/perl` | Sim (espectro em tempo real desligado) |
| Tela de bloqueio | Calendário, só para o widget de compromisso | Mostra música, bateria, timers e o que você acrescentar (próximo evento, tarefas, agentes) com o Mac bloqueado; os controles funcionam sem a senha | Só o que o Clima e as Letras buscam, se você os ligar | Sim: SkyLight | Não (a animação do cadeado e os sons de bloqueio vêm ligados) |
| Mensagens | Acesso Total ao Disco; Automação na primeira resposta; Contatos para os nomes e Microfone para áudios, ambos opcionais | Lê o banco do app Mensagens, somente leitura; áudios e cópias de anexos vão para `~/Pictures/Beiral` e são apagados depois de um dia | Nenhum próprio; o app Mensagens envia o que você escreve | Não | Sim (só lê com o Acesso Total ao Disco) |
| Agentes de IA | Automação para digitar no terminal de uma sessão | Eventos dos hooks que você instalar, que alteram o arquivo de configuração do agente e guardam uma cópia do original; registros locais das sessões em `~/.claude/projects` e `~/.codex/sessions`, para uso e custo estimado | Nenhum | Não | Sim (hooks só quando você clica em Instalar) |
| Download de vídeo (yt-dlp) | Pasta Downloads | Observa a área de transferência em busca de links de vídeo quando o `yt-dlp` está instalado; salva o vídeo em Downloads ou na pasta que você escolher | O site do vídeo, pelo seu `yt-dlp`, só quando você pede o download | Não | Sim (precisa do `yt-dlp`) |
| Clima (Open-Meteo) | Localização, só se você escolher "onde o Mac está" | Coordenadas arredondadas ou a cidade digitada; guarda a última previsão no Mac | `api.open-meteo.com`, `air-quality-api.open-meteo.com` e `geocoding-api.open-meteo.com` | Não | Não |
| Letras (LRCLIB) | Nenhuma | Envia título, artista, álbum e duração da música | `lrclib.net` | Não | Não |
| Prévia de links | Nenhuma | Os links que você copia, sem os parâmetros de rastreio conhecidos; links sensíveis e da rede local ficam de fora | A página do link e os terceiros que ela carrega, que veem o seu endereço IP; a prévia interativa pergunta uma vez, e a resposta vale para os próximos links | Não | Não |
| Aviso de versão nova | Nenhuma | O número da última versão publicada | `api.github.com`, no máximo uma vez por dia e quando você clica em Verificar agora | Não | Sim |
| Histórico da área de transferência | Acessibilidade, para colar direto no app e para a Pilha ver o ⌘V que você tecla em outros apps | O que você copia, guardado na memória; se você ligar o salvamento, cifrado no disco com a chave nas Chaves. Lê o texto das imagens neste Mac | Nenhum | Não | Sim (salvar no disco desligado) |
| Captura e gravação | Gravação de Tela; Acessibilidade para a rolagem automática; Microfone, Câmera e Monitoramento de Entrada só se você ligar som, câmera ou teclas | Salva capturas e gravações em `~/Pictures/Beiral` ou na pasta que você escolher; capturas não salvas ficam em `~/Library/Caches/Beiral/Capturas`, e as de mais de 3 dias são apagadas quando o app abre ou numa captura seguinte. O estúdio de gravação, ligado de fábrica, também anota o cursor e os cliques para o zoom automático e, se o Monitoramento de Entrada ou a Acessibilidade já estiver liberado, o instante de cada tecla (não qual foi) | Nenhum | Não. Só se você passar ⇧⌘3, ⇧⌘4 e ⇧⌘5 para o Beiral, ele roda um auxiliar de um framework privado para aplicar a troca | Sim (microfone, câmera e teclas desligados) |
| Avisos de volume e brilho | Acessibilidade, só para substituir o aviso do macOS | Volume, brilho, Caps Lock e, com a permissão, as teclas de mídia | Nenhum | Sim: DisplayServices, para o brilho | Sim (substituir o aviso do macOS desligado) |
| Volume por app | Gravação de Áudio do Sistema, no primeiro ajuste | O som do app que você abaixou, para mudar o volume dele; nada é gravado | Nenhum | Sim: TCC, para consultar e pedir a permissão, e `responsibility_get_pid_responsible_for_pid`, para saber de qual app vem cada som | Sim (só age abaixo de 100%) |
| Aviso de fones e Bluetooth | Bluetooth | Nome e bateria do acessório | Nenhum | Sim: uma função não documentada do IOKit para a bateria dos acessórios | Não |
| Progresso de downloads | Pasta Downloads | Nomes e tamanhos dos arquivos temporários dos downloads em andamento | Nenhum | Não | Não |
| Calendário e lembretes | Calendário e Lembretes, quando você clica para permitir | Mostra, cria e apaga eventos; mostra, cria e conclui lembretes | Nenhum próprio; o macOS sincroniza as suas contas | Não | Sim |
| Espelho (Mirror) | Câmera, na primeira vez que você o liga | Mostra a câmera; não grava nada | Nenhum | Não | Sim (câmera desligada até você ligar) |
| Prompter | Microfone e Reconhecimento de Fala, só para seguir a sua voz | Os seus roteiros; a fala é reconhecida no Mac | Nenhum | Não | Sim (rola por velocidade até você escolher a voz) |
| Enviar nota para o app Notas | Automação (Notas) | Cria a nota no app Notas | Nenhum | Não | Sim (só quando você pede) |

## Privacidade

O Beiral não coleta dados de uso, não tem conta nem servidor próprio. O app usa a internet só para os itens da tabela
acima. O que os seus atalhos, scripts e sessões do Terminal fazem é com você.

Os links `beiral://` vêm desligados, porque qualquer app ou página pode abrir um link. Salvar o histórico da área de
transferência em disco também vem desligado, e o que os gerenciadores de senha marcam como oculto nunca é guardado.

## Requisitos

- macOS 26 (Tahoe) ou posterior.
- Apple Silicon (arm64). Macs com Intel não são suportados.
- Opcionais: `yt-dlp` para baixar vídeos; `ffmpeg` para cortar vídeos, para baixar acima de 1080p e para converter
  um vídeo em GIF; `cwebp` e `gif2webp` para converter imagens e GIFs em WebP. O Beiral não os instala.

## Idioma

A interface existe em inglês e em português do Brasil. O Beiral segue o primeiro dos dois na lista de idiomas do Mac e
usa inglês se nenhum estiver lá. Para escolher, abra **Ajustes › Geral › Idioma** e reabra o app.

![Ajustes, página Geral, com o seletor de idioma](docs/images/pt/settings.png)

## Compilar

Requer o Xcode 26 (Swift 6.2).

```bash
git clone https://github.com/LucasRuon/beiral.git
cd beiral
./scripts/build.sh             # cria build/Beiral.app
./scripts/build.sh --install   # também copia para /Applications e abre
swift test
```

Sem um certificado chamado "Beiral" nas suas Chaves, o app é assinado ad hoc e o macOS pede as permissões de novo a cada
compilação. `scripts/make-signing-cert.sh` cria um; leia o cabeçalho do arquivo antes. Veja o
[CONTRIBUTING.md](CONTRIBUTING.md), em inglês, antes de enviar uma mudança.

## Licença

[MIT](LICENSE). As licenças do código de outros projetos estão em [THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md).
