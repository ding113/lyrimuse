<!-- Gerado por scripts/gen-feature-list.py a partir de shared/feature-list.json e shared/settings-catalog.json; para mudar a lista, edite esses arquivos. -->

# Lista de recursos do Lyrimuse

[English](feature-list.md) · [简体中文](feature-list.zh-CN.md) · [繁體中文](feature-list.zh-Hant.md) · [日本語](feature-list.ja.md) · [한국어](feature-list.ko.md) · [Español](feature-list.es.md) · [Français](feature-list.fr.md) · [Deutsch](feature-list.de.md) · [Italiano](feature-list.it.md) · Português (Brasil) · [Tiếng Việt](feature-list.vi.md) · [Русский](feature-list.ru.md) · [Українська](feature-list.uk.md) · [ไทย](feature-list.th.md) · [Türkçe](feature-list.tr.md) · [हिन्दी](feature-list.hi.md)

O Lyrimuse é um app para Mac de código aberto (GPL-3.0) de letras sincronizadas palavra por palavra, para macOS 14 ou posterior em Apple Silicon e Intel. Ele mostra a letra do Apple Music, Spotify, QQ Music, NetEase Cloud Music, Kugou, Kuwo, Soda Music, KKBOX, Amazon Music, LX Music, Kaset, Pear Desktop, reAMP, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, MyGo Music, Audirvana e do YouTube Music ou Spotify Web tocando em um navegador: flutuando sobre a mesa, ao lado do notch, na barra de menus, na Touch Bar ou em uma janela da letra completa, com tradução e pronúncia (pinyin, jyutping do cantonês, romaji do japonês, romanização do coreano). Faz scrobble no Last.fm e no ListenBrainz e pode mostrar no Discord o que você está ouvindo. A interface está disponível em inglês, chinês simplificado, chinês tradicional, japonês, coreano, espanhol, francês, alemão, italiano, português do Brasil, vietnamita, russo, ucraniano, tailandês e turco.

Esta lista reúne todos os recursos do Lyrimuse: o que cada um faz, onde fica nos ajustes e se vem ativado ou não depois da instalação; no final estão todos os ajustes da janela Ajustes. Ela é mantida junto com o código e atualizada a cada mudança.

## Índice

- [Desativados até você ativar](#section-off-by-default)
- [Busca de letras](#section-lyrics)
- [Tradução, pronúncia e tratamento das linhas](#section-text)
- [Onde a letra aparece e como ela fica](#section-display)
- [Players e reprodução](#section-players)
- [Scrobble, Last.fm e compartilhamento](#section-listening)
- [No dia a dia](#section-general)
- [Todos os ajustes](#section-all-settings)

<a id="section-off-by-default"></a>

## Desativados até você ativar

Estes recursos vêm desativados depois da instalação. Ative-os antes nos ajustes (alguns também pedem uma conta ou uma autorização):

| Recurso | Onde ativar |
|---|---|
| [As letras do próprio Apple Music](#feature-apple-music-lyrics) | Ajustes › Letra › Origem › Fontes de letras |
| [Usar a letra que o seu player já salvou](#feature-player-local-lyrics) | Ajustes › Player › Permissões e serviços › Acesso Total ao Disco |
| [Preferir a letra do arquivo da música](#feature-prefer-local-file-lyrics) | Ajustes › Letra › Origem › Preferir a letra do arquivo da música |
| [Gravar a letra nos arquivos das músicas](#feature-lyrics-writeback) | Ajustes › Labs › Gravar automaticamente nos arquivos das músicas |
| [Bloquear letra escolhida à mão](#feature-lock-hand-picked) | Ajustes › Letra › Origem › Bloquear letra escolhida à mão |
| [Traduzir quando não houver tradução](#feature-machine-translation) | Ajustes › Letra › Idioma › Traduzir quando não houver tradução |
| [Dividir linhas longas, juntar as curtas](#feature-split-join-lines) | Ajustes › Letra › Tempo e divisão › Dividir linhas longas |
| [Tempo por palavra da música inteira a partir do áudio](#feature-audio-alignment-word-timing) | Ajustes › Letra › Tempo e divisão › Calcular o tempo completo por palavra |
| [Letra no notch](#feature-notch-lyrics) | Ajustes › Exibição da letra › Notch › Letra no notch |
| [Letra na barra de menus](#feature-menu-bar-lyrics) | Ajustes › Exibição da letra › Barra de menus › Letra na barra de menus |
| [Letra na Touch Bar](#feature-touch-bar-lyrics) | Ajustes › Exibição da letra › Touch Bar › Letra na Touch Bar |
| [A Touch Bar abre espaço ao digitar](#feature-touch-bar-collapse-while-typing) | Ajustes › Exibição da letra › Touch Bar › Comportamento › Recolher ao digitar |
| [Fundo da janela da letra que pulsa com a música](#feature-lyrics-window-music-pulse) | Ajustes › Exibição da letra › Janela da letra › Fundo › Pulsar com a música |
| [Transição de linha](#feature-line-transition) | Ajustes › Exibição da letra › Letra flutuante › Estilo da saída OBS › Transição de linha |
| [Bloquear posição](#feature-lock-position) | Ajustes › Exibição da letra › Letra flutuante › Posição › Bloquear posição |
| [Controles ao passar o ponteiro](#feature-hover-controls) | Ajustes › Exibição da letra › Barra de menus › Comportamento › Mostrar controles ao passar o ponteiro |
| [Oculta em capturas e no compartilhamento de tela](#feature-hide-in-screenshots) | Ajustes › Exibição da letra › Letra flutuante › Ocultar automaticamente › Ocultar em capturas de tela |
| [Ocultar ou encolher na pausa](#feature-hide-when-paused) | Ajustes › Exibição da letra › Letra flutuante › Ocultar automaticamente › Ocultar na pausa |
| [Ocultar em instrumentais e músicas sem letra](#feature-hide-when-no-lyrics) | Ajustes › Exibição da letra › Letra flutuante › Ocultar automaticamente › Ocultar se não houver letra |
| [Sair de cena durante anúncios](#feature-hide-during-ads) | Ajustes › Exibição da letra › Letra flutuante › Ocultar automaticamente › Ocultar durante anúncios |
| [Notch na Tela Bloqueada](#feature-notch-show-on-lock-screen) | Ajustes › Exibição da letra › Notch › Comportamento › Mostrar na Tela Bloqueada |
| [Letra flutuante sai de cena em tela cheia](#feature-overlay-hide-in-full-screen) | Ajustes › Exibição da letra › Letra flutuante › Ocultar automaticamente › Ocultar em tela cheia |
| [Esmaecer a linha da letra do notch ao passar o ponteiro](#feature-notch-lyric-row-fade) | Ajustes › Exibição da letra › Notch › Linha da letra › Esmaecer ao passar o ponteiro |
| [Onda sonora que acompanha a música](#feature-notch-wave-follows-music) | Ajustes › Exibição da letra › Notch › Ouvido esquerdo › Acompanhar a música |
| [Letra na web: um celular ou tablet como segunda tela, ou uma fonte de navegador no OBS](#feature-web-lyrics) | Ajustes › Exibição da letra › Janela da letra › Letra na web |
| [YouTube Music e Spotify Web no navegador](#feature-web-players) | Ajustes › Player › Web |
| [Pular anúncios do YouTube Music automaticamente](#feature-skip-youtube-ads) | Ajustes › Player › Web › Pular anúncios do YouTube Music |
| [Abrir e encerrar junto com o player](#feature-player-linkage) | Ajustes › Player › Abrir e encerrar › Abrir players ao iniciar |
| [Scrobble no Last.fm e perfil de audição](#feature-lastfm) | Ajustes › Last.fm › Regras › Regras de scrobble |
| [Scrobble também no ListenBrainz](#feature-listenbrainz) | Ajustes › Labs › ListenBrainz › Dados da conta |
| [Mostrar no Discord o que você está ouvindo](#feature-discord) | Ajustes › Discord › Mostrar no Discord |
| [Uma página web do que está tocando, para compartilhar](#feature-now-playing-page) | Ajustes › Labs › Push web › Dados da conexão |
| [Resumos de audição diários, semanais, mensais e anuais](#feature-digests) | Ajustes › Alertas push › Canais |
| [Início silencioso](#feature-silent-launch) | Ajustes › Geral › Inicialização e notificações › Início silencioso |
| [Notificar ao trocar de música](#feature-song-notifications) | Ajustes › Geral › Inicialização e notificações › Notificar ao trocar de música |
| [Atualizações automáticas e versões beta](#feature-updates) | Ajustes › Atualização de software › Ajustes de atualização › Verificar automaticamente |

<a id="section-lyrics"></a>

## Busca de letras

<a id="feature-lyric-sources"></a>

### 18 fontes de letras, consultadas automaticamente

NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, LRCLIB, LyricFind, Deezer, AMLL, Soda Music, VIBE, Genie, PetitLyrics, Zing MP3, Megalobiz e Apple Music. Cada fonte pode ser desativada, reordenada ou testada para ver se está acessível agora.

- Ativado por padrão
- Ajustes: Letra › Origem › Fontes de letras

<a id="feature-network-proxy"></a>

### Fontes de letras do exterior tentam de novo por proxy

Quando uma fonte de letras do exterior não pode ser acessada diretamente, o Lyrimuse tenta de novo pelo proxy do sistema ou por um proxy local como o Clash. Você também pode informar um servidor proxy ou desativar a opção. As fontes de letras da China continental sempre se conectam diretamente.

- Ativado por padrão
- Ajustes: Geral › Rede › Proxy

<a id="feature-apple-music-lyrics"></a>

### As letras do próprio Apple Music

Conecte sua conta do Apple Music em “Fontes de letras” para usar as letras do próprio Apple Music, muitas delas sincronizadas palavra por palavra. Requer uma assinatura do Apple Music.

- Desativado por padrão
- Ajustes: Letra › Origem › Fontes de letras

<a id="feature-matching"></a>

### Agregação em ordem fixa

Todas as fontes são consultadas ao mesmo tempo. Resultados que não combinam com a música (duração, versão ou texto) são descartados e o resto é alinhado em uma única linha do tempo; texto, sincronização por linha e por palavra, tradução e pronúncia vêm, cada um, da fonte mais bem classificada que concorda com as demais: Apple Music, Musixmatch, AMLL, NetEase Cloud Music, QQ Music, Soda Music, Kugou Music e depois as outras.

- Ajustes: Letra › Origem › Todas as fontes são consultadas ao mesmo tempo e combinadas em uma ordem fixa

<a id="feature-auto-upgrade"></a>

### Escolher a letra de novo quando a busca melhorar

Quando uma nova versão melhora a busca ou a pontuação, as letras que você já tem são verificadas de novo em segundo plano e substituídas se aparecer uma versão melhor. Desative para manter a letra depois de escolhida.

- Ativado por padrão
- Ajustes: Letra › Origem › Escolher de novo após atualizar o algoritmo

<a id="feature-prefetch"></a>

### Letra pronta antes da próxima música

Lê a fila do seu player e busca com antecedência a letra das próximas músicas; quando não há fila para ler, segue pelo resto do álbum. Para isso, QQ Music, NetEase Cloud Music, Kugou, Kuwo, Soda Music e VOX precisam de “Acesso Total ao Disco”.

- Ativado por padrão
- Ajustes: Letra › Origem › Pré-carregar próximas músicas
- Ajustes: Player › Permissões e serviços › Acesso Total ao Disco

<a id="feature-player-local-lyrics"></a>

### Usar a letra que o seu player já salvou

As letras que o Apple Music, o Spotify, o Kugou, o Kuwo, o KKBOX, o Amazon Music e o LX Music já salvaram neste Mac podem ser usadas diretamente: a mesma versão que o player mostra, e mais rápido (no Apple Music e no Spotify, só as músicas cuja letra o player já mostrou). No QQ Music e no NetEase Cloud Music, a música é reconhecida pela biblioteca local do player, então exatamente essa versão é obtida sem busca. No reAMP, VOX, Pine Player, foobar2000, Cog, Swinsian, MyGo Music e Audirvana, e no Apple Music ou no LX Music quando tocam um arquivo local da sua biblioteca ou lista local, é usada a letra dentro do arquivo em reprodução ou um arquivo .lrc com o mesmo nome. QQ Music, Kuwo, NetEase Cloud Music e Kugou precisam de “Acesso Total ao Disco” para o Lyrimuse nos Ajustes do Sistema; sem isso, a letra continua sendo buscada on-line.

- Desativado por padrão
- Ajustes: Player › Permissões e serviços › Acesso Total ao Disco

<a id="feature-prefer-local-file-lyrics"></a>

### Preferir a letra do arquivo da música

Quando a música que está tocando é um arquivo neste Mac, o .lrc com o mesmo nome ou a letra incorporada são usados primeiro, em vez de comparados com as letras encontradas on-line. Funciona com qualquer player que toque arquivos locais. Se essa letra não combinar com esta versão (por exemplo, se a duração não bater), a letra é buscada on-line normalmente.

- Desativado por padrão
- Ajustes: Letra › Origem › Preferir a letra do arquivo da música

<a id="feature-lyrics-writeback"></a>

### Gravar a letra nos arquivos das músicas

Enquanto um arquivo local MP3, M4A, FLAC, OGG, Opus, WAV ou AIFF toca, o menu ⋯ do Gerenciador de letras pode gravar a letra da música no arquivo, para que outros players também a mostrem. O arquivo só é substituído depois que uma cópia é gravada e verificada, sem atrapalhar o player que o está lendo. Em faixas do Apple Music, só o texto é gravado, sem marcações de tempo. Com a opção do Laboratório ativada, a letra é gravada automaticamente assim que é definida. A que outros apps gravaram fica como está, a menos que você também ative a sobrescrita, que faz uma cópia antes.

- Desativado por padrão
- Ajustes: Labs › Gravar automaticamente nos arquivos das músicas
- Ajustes: Labs › Sobrescrever a letra gravada por outros apps

<a id="feature-lock-hand-picked"></a>

### Bloquear letra escolhida à mão

Quando ativado, as letras que você escolhe à mão nos resultados da busca ficam bloqueadas, e nem a busca automática nem as novas buscas posteriores as substituem.

- Desativado por padrão
- Ajustes: Letra › Origem › Bloquear letra escolhida à mão

<a id="feature-lyrics-manager"></a>

### Gerenciador de letras

Navegue, edite, apague ou busque de novo a letra de qualquer música, apague em lote e limpe as entradas vazias que anúncios e podcasts deixam para trás. Dê a uma música o próprio deslocamento de tempo. Tente de novo, de uma vez, todas as músicas que ainda não têm letra, ou busque de novo a biblioteca inteira pelas regras atuais, com uma pausa ajustável entre as músicas; tudo o que você editou à mão fica intacto.

- Ajustes: Letra › Biblioteca de letras › Biblioteca de letras
- Ajustes: Letra › Biblioteca de letras › Buscar letras que faltam
- Ajustes: Letra › Biblioteca de letras › Buscar de novo em toda a biblioteca
- Ajustes: Atalhos de teclado › Abrir gerenciador de letras
- Ajustes: Letra › Biblioteca de letras › Intervalo de varredura

<a id="feature-song-entries"></a>

### Entradas da mesma música

A mesma música tocada em players diferentes ou de lançamentos diferentes é reconhecida como uma só: suas entradas compartilham a mesma letra, as edições à mão e os ajustes de tempo valem para todas, e as reproduções são somadas. No Gerenciador de letras, “Entradas desta música” compara linha por linha a letra de cada entrada, e uma entrada associada por engano pode ser separada e juntada de novo depois. Desative o compartilhamento para que cada entrada busque a letra por conta própria.

- Ativado por padrão
- Ajustes: Letra › Origem › Compartilhar letra entre entradas da música

<a id="feature-fix-lyrics"></a>

### Trocar ou corrigir a letra na hora

Clique com o botão direito na janela da letra para buscar outras letras, rodar a busca de novo ou editar a letra no seu próprio editor de texto. Editar uma letra palavra por palavra muda só as palavras, nunca o tempo delas.

- Ajustes: Atalhos de teclado › Buscar letra

<a id="feature-import-lyrics"></a>

### Importar seus próprios arquivos de letra

Importe letras em LRC, LRC aprimorado, TTML, QRC, KRC, YRC ou texto simples para uma música, ou uma pasta inteira de uma vez: os arquivos são associados às músicas da sua biblioteca e mostrados em uma prévia antes de qualquer gravação. Escolha se as letras importadas substituem as atuais, substituem e ficam bloqueadas, ou só preenchem músicas sem letra. Os arquivos de músicas que você ainda não tocou são guardados e usados quando elas tocarem pela primeira vez. Uma pasta monitorada importa arquivos novos automaticamente.

- Ajustes: Letra › Biblioteca de letras › Importar pasta de letras
- Ajustes: Letra › Biblioteca de letras › Importação de pasta
- Ajustes: Letra › Biblioteca de letras › Pasta monitorada
- Ajustes: Letra › Biblioteca de letras › Biblioteca de importação

<a id="feature-offline"></a>

### Funciona off-line; as letras são arquivos .lrc comuns

Toda letra encontrada fica em cache no seu Mac e aparece sem conexão. Cada música tem um arquivo .lrc, mais .tr.lrc e .roma.lrc para tradução e pronúncia. O tempo por palavra é salvo como TTML por padrão, ou como .yrc, LRC aprimorado, QRC ou KRC. Os arquivos ficam em ~/Library/Application Support/me.yudaotor.lyrimuse/lyrics/ por padrão, e a pasta pode ser movida.

- Ajustes: Letra › Biblioteca de letras › Pasta de letras
- Ajustes: Letra › Biblioteca de letras › Formato de letra palavra por palavra

<a id="section-text"></a>

## Tradução, pronúncia e tratamento das linhas

<a id="feature-translation"></a>

### Tradução

As traduções que vêm com a letra aparecem abaixo de cada linha. NetEase Cloud Music, QQ Music e Kugou traduzem para o chinês; a tradução automática segue o idioma da tradução que você escolher, entre 17. A letra flutuante, a janela da letra, o notch, a barra de menus e a Touch Bar decidem cada um se mostram a tradução. Aparece por padrão quando os idiomas do seu Mac incluem o chinês.

- Ajustes: Letra › Idioma › Idioma da tradução
- Ajustes: Exibição da letra › Letra flutuante › Conteúdo › Tradução
- Ajustes: Atalhos de teclado › Mostrar/ocultar tradução

<a id="feature-machine-translation"></a>

### Traduzir quando não houver tradução

Quando nenhuma fonte tem tradução, a letra é traduzida automaticamente. No macOS 15 ou posterior, com o idioma baixado, a tradução integrada da Apple faz isso no seu Mac e a letra não sai dele; caso contrário, as linhas a traduzir são enviadas ao Google Tradutor e depois ao MyMemory. Os idiomas de tradução são baixados no mesmo cartão.

- Desativado por padrão
- Ajustes: Letra › Idioma › Traduzir quando não houver tradução
- Ajustes: Letra › Idioma › Idiomas de tradução

<a id="feature-romanization"></a>

### Pronúncia

Romaji do japonês, romanização do coreano, pinyin do mandarim e jyutping do cantonês, palavra por palavra acima da letra, além de mais dezoito idiomas, como russo, tailandês, grego e hindi, pelo sistema oficial de cada idioma ou por uma norma ISO. O idioma é avaliado linha por linha, então numa música em chinês só a linha em japonês é marcada. Escolha aqui quais idiomas marcar; com a interface em chinês, o pinyin começa desativado. Cada exibição decide se mostra a pronúncia.

- Ativado por padrão
- Ajustes: Letra › Idioma › Idiomas de pronúncia
- Ajustes: Letra › Idioma › Pronúncia do japonês
- Ajustes: Exibição da letra › Letra flutuante › Conteúdo › Pronúncia
- Ajustes: Atalhos de teclado › Mostrar/ocultar pronúncia

<a id="feature-chinese-script"></a>

### Chinês simplificado ou tradicional

Mostra toda letra em chinês com caracteres simplificados ou tradicionais, seja qual for o idioma do próprio app.

- Ajustes: Letra › Idioma › Escrita chinesa

<a id="feature-split-join-lines"></a>

### Dividir linhas longas, juntar as curtas

A letra flutuante, o notch, a barra de menus e a Touch Bar dividem as linhas longas demais para a sua largura e juntam as que passam rápido demais, cada um conforme a própria largura. A janela da letra mantém uma linha por linha. São duas opções separadas.

- Desativado por padrão
- Ajustes: Letra › Tempo e divisão › Dividir linhas longas
- Ajustes: Letra › Tempo e divisão › Juntar linhas curtas

<a id="feature-timing-offset"></a>

### Deslocamento de tempo

Adiante ou atrase toda a letra, se quiser só para um player. Cada música pode ter o próprio deslocamento no Gerenciador de letras, e atalhos podem adiantar, atrasar ou redefinir o deslocamento na hora.

- Ajustes: Letra › Tempo e divisão › Deslocamento do tempo
- Ajustes: Atalhos de teclado › Adiantar letra
- Ajustes: Atalhos de teclado › Atrasar letra
- Ajustes: Atalhos de teclado › Zerar deslocamento

<a id="feature-audio-alignment"></a>

### Sincronização da letra corrigida pelo áudio

Corrige a sincronização da letra com o som que o player está tocando (requer macOS 14.2 ou posterior, a permissão de Gravação de áudio do sistema e os modelos de alinhamento). Quando a música começa, a voz das primeiras linhas mostra quanto a letra está adiantada ou atrasada, e a música inteira é ajustada quando essas linhas concordam. A diferença medida é lembrada por música e aplicada logo na próxima reprodução, enquanto é medida de novo em segundo plano e só é corrigida se o resultado mudar. O áudio é analisado só neste Mac, nunca é salvo nem enviado. Suporta chinês, cantonês, japonês, coreano e inglês.

- Ativado por padrão
- Ajustes: Letra › Tempo e divisão › Alinhamento de áudio
- Ajustes: Letra › Tempo e divisão › Corrigir a sincronização pelo áudio
- Ajustes: Letra › Tempo e divisão › Correção pelas primeiras linhas
- Ajustes: Letra › Tempo e divisão › Modelos de alinhamento
- Ajustes: Player › Permissões e serviços › Gravação de áudio do sistema

<a id="feature-audio-alignment-word-timing"></a>

### Tempo por palavra da música inteira a partir do áudio

Com “Calcular o tempo completo por palavra” ativado, ao fim de cada música o tempo por palavra é calculado a partir do áudio em segundo plano e comparado com as fontes de texto antes de atualizar a letra salva. Pausar ou pular um trecho não tem problema: o que foi ouvido é guardado (só os tempos) e o resto é completado na próxima vez que esses trechos tocarem; aí tudo é entregue de uma vez. Por padrão só é calculado na tomada, porque a voz da música inteira é separada enquanto toca, o que usa um pouco de CPU.

- Desativado por padrão
- Ajustes: Letra › Tempo e divisão › Calcular o tempo completo por palavra
- Ajustes: Letra › Tempo e divisão › Calcular o tempo por palavra também na bateria

<a id="section-display"></a>

## Onde a letra aparece e como ela fica

<a id="feature-floating-lyrics"></a>

### Letra flutuante sobre a mesa

A letra flutua acima de todas as janelas, sempre na frente, acendendo palavra por palavra sobre um halo escuro suave que a mantém legível em fundos claros, escuros e fotos. Ela começa centralizada perto da parte de baixo da tela; segure e arraste para movê-la, e ela se alinha à linha central ao passar por ela. Cada tela lembra a própria posição, ou a letra pode acompanhar a tela da janela que você está usando. Linhas longas primeiro quebram e depois diminuem por inteiro, nunca cortadas; em duetos, os dois cantores ficam à esquerda e à direita ou ganham cores diferentes. A pronúncia, a tradução e a próxima linha podem aparecer junto, e o atalho global ⇧⌘F mostra ou oculta a letra a qualquer momento.

- Ativado por padrão
- Ajustes: Exibição da letra › Letra flutuante › Letra flutuante
- Ajustes: Exibição da letra › Letra flutuante › Mostrar/ocultar letra flutuante
- Ajustes: Exibição da letra › Letra flutuante › Posição › Encaixar no centro da tela
- Ajustes: Exibição da letra › Letra flutuante › Posição › Janela ativa
- Ajustes: Exibição da letra › Letra flutuante › Posição › Restaurar local padrão
- Ajustes: Exibição da letra › Letra flutuante › Layout › Máx. linhas por verso
- Ajustes: Exibição da letra › Letra flutuante › Layout › Duetos
- Ajustes: Exibição da letra › Letra flutuante › Texto › Sombra
- Ajustes: Exibição da letra › Letra flutuante › Conteúdo › Próxima linha
- Ajustes: Atalhos de teclado › Mostrar/ocultar letra flutuante

<a id="feature-floating-lyrics-adaptive-shadow"></a>

### Sombra da letra flutuante que se adapta ao fundo

A sombra da letra flutuante acompanha em tempo real o que está atrás dela: mais leve em fundos escuros e lisos para o texto ficar mais limpo, mais forte em fundos claros ou carregados para continuar legível sobre documentos brancos e fotos. Sua escolha Suave / Padrão / Forte continua valendo por cima. Precisa da permissão de Gravação de Tela: só a pequena área atrás da letra flutuante é lida, reduzida a algumas dezenas de pixels e medida na memória, sem ser salva nem enviada; o macOS pode mostrar o indicador de gravação enquanto funciona. Sem permissão, a sombra fica com intensidade fixa, e o Lyrimuse nunca pede a permissão por conta própria.

- Ativado por padrão
- Ajustes: Exibição da letra › Letra flutuante › Texto › Adaptar ao fundo
- Ajustes: Player › Permissões e serviços › Gravação de tela

<a id="feature-notch-lyrics"></a>

### Letra no notch

Uma cápsula no estilo Dynamic Island ao lado do notch, no topo da tela; Macs sem notch e telas externas também ganham uma. Cada lado pode mostrar o título, o artista, o álbum, a capa, os controles de reprodução ou o tempo decorrido ou restante, junto de uma onda de áudio animada. Passe o ponteiro sobre ela para expandi-la e ver controles, uma barra de progresso em que dá para mudar a posição, o ajuste de tempo da letra e botões rápidos como favoritar e buscar letra. Durante anúncios, mostra a contagem regressiva do tempo restante.

- Desativado por padrão
- Ajustes: Exibição da letra › Notch › Letra no notch
- Ajustes: Exibição da letra › Notch › Estilo
- Ajustes: Exibição da letra › Notch › Tela
- Ajustes: Exibição da letra › Notch › Ouvido esquerdo
- Ajustes: Atalhos de teclado › Mostrar/ocultar letra no notch
- Ajustes: Atalhos de teclado › Espiar a letra no notch
- Ajustes: Exibição da letra › Notch › Expandido › Ações rápidas

<a id="feature-menu-bar-lyrics"></a>

### Letra na barra de menus

A linha atual direto na barra de menus, rolando quando é longa demais em vez de ser cortada. Adicione uma segunda linha para a próxima linha, a tradução ou a pronúncia. Ela também pode ficar no meio da barra de menus, logo ao lado do notch nas telas que têm um, ou mostrar só o título, com ou sem o artista.

- Desativado por padrão
- Ajustes: Exibição da letra › Barra de menus › Letra na barra de menus
- Ajustes: Exibição da letra › Barra de menus › Layout › Posição
- Ajustes: Exibição da letra › Barra de menus › Conteúdo › O que é mostrado
- Ajustes: Exibição da letra › Barra de menus › Conteúdo › Segunda linha
- Ajustes: Atalhos de teclado › Alternar letra na barra de menus

<a id="feature-touch-bar-lyrics"></a>

### Letra na Touch Bar

Num MacBook Pro com Touch Bar, a linha atual rola enquanto é cantada, com capa e controles de reprodução opcionais. A letra pode ser branca, seguir a capa, usar uma cor sua ou fluir como um arco-íris, com brilho ajustável na parte ainda não cantada. Ela pode se expandir quando a reprodução começa e se recolher na pausa, e um botão “Mais” traz ajuste de tempo, favoritar, aleatório e repetir, volume e um controle deslizante de progresso.

- Desativado por padrão
- Ajustes: Exibição da letra › Touch Bar › Letra na Touch Bar
- Ajustes: Atalhos de teclado › Expandir/recolher letra da Touch Bar
- Ajustes: Exibição da letra › Touch Bar › Cor › Cor do texto
- Ajustes: Exibição da letra › Touch Bar › Comportamento › Expandir ao iniciar a reprodução
- Ajustes: Exibição da letra › Touch Bar › Layout › Mostrar botão “Mais”

<a id="feature-touch-bar-collapse-while-typing"></a>

### A Touch Bar abre espaço ao digitar

Enquanto o cursor está em um campo de texto, a letra na Touch Bar pode se recolher para mostrar os candidatos do método de entrada e as sugestões de digitação, e expandir de novo ao sair dele. Requer a permissão de “Acessibilidade”.

- Desativado por padrão
- Ajustes: Exibição da letra › Touch Bar › Comportamento › Recolher ao digitar

<a id="feature-lyrics-window"></a>

### Janela da letra

Letra em página inteira inspirada na visualização de letras do Apple Music: a capa do álbum, o título, a barra de progresso e os controles de reprodução à esquerda, e à direita a música inteira rolando até a linha atual sobre um fundo que flui devagar, criado a partir da capa, com as demais linhas desfocando conforme a distância. A letra sincronizada palavra por palavra acende conforme é cantada, notas longas crescem e brilham, os vocais de fundo se abrem sob a linha atual e, com alinhamento à esquerda, os dois cantores de um dueto ficam em lados opostos. Clique em qualquer linha para ir até ela; role para ver outras linhas e, pouco depois, a visualização volta à linha atual. A capa e os controles de reprodução podem ser ocultados separadamente, os controles podem sumir quando você fica ocioso e, com a janela estreita, só a letra aparece. Fonte, peso, tamanho, entrelinhas, alinhamento e brilho do fundo podem ser alterados; clique com o botão direito na janela para mantê-la na frente ou usar a tela cheia. Abra-a pelo ícone da barra de menus ou por um atalho.

- Ajustes: Exibição da letra › Janela da letra › Janela da letra
- Ajustes: Atalhos de teclado › Abrir janela da letra
- Ajustes: Exibição da letra › Janela da letra › Fundo › Fundo dinâmico
- Ajustes: Exibição da letra › Janela da letra › Layout › Desfoque de profundidade
- Ajustes: Exibição da letra › Janela da letra › Layout › Alinhamento
- Ajustes: Exibição da letra › Janela da letra › Texto › Tamanho
- Ajustes: Exibição da letra › Janela da letra › Layout › Mostrar capa
- Ajustes: Exibição da letra › Janela da letra › Layout › Mostrar controles
- Ajustes: Exibição da letra › Janela da letra › Layout › Ocultar quando ocioso

<a id="feature-lyrics-window-music-pulse"></a>

### Fundo da janela da letra que pulsa com a música

O fundo dinâmico da janela da letra se expande e volta suavemente com a bateria e o baixo que o player está tocando de fato, no ritmo da batida (requer macOS 14.2 ou posterior e a permissão de Gravação de áudio do sistema). O som só é lido enquanto a janela está visível, o fundo dinâmico está ativado e há música tocando, pela mesma leitura da onda de áudio do notch; ele para suavemente ao pausar, quando a janela fica coberta ou com “Reduzir movimento” ativado. O áudio é analisado apenas neste Mac — nunca é gravado, salvo ou enviado. O que não toca neste Mac, como a reprodução em um iPhone, não pulsa. A pré-visualização nos ajustes mostra o efeito com uma batida sintética.

- Desativado por padrão
- Ajustes: Exibição da letra › Janela da letra › Fundo › Pulsar com a música
- Ajustes: Player › Permissões e serviços › Gravação de áudio do sistema

<a id="feature-animated-artwork"></a>

### Capa animada

Álbuns com capa animada no Apple Music, QQ Music ou NetEase Cloud Music também se movem na Letra na web, assim como álbuns cuja capa animada o Kugou Music salvou quando você os tocou nele. A animação pausa no Modo Pouca Energia ou com “Reduzir Movimento” ativado. Você pode ver quanto espaço as animações baixadas ocupam e limpá-las. Você pode escolher mais de uma fonte: Apple Music e outras plataformas.

- Ativado por padrão
- Ajustes: Exibição da letra › Janela da letra › Letra na web › Capa animada
- Ajustes: Exibição da letra › Janela da letra › Letra na web › Origem
- Ajustes: Exibição da letra › Janela da letra › Letra na web › Cache de capas animadas

<a id="feature-idle-overview"></a>

### A última música quando nada está tocando

Quando nada está tocando, o painel da barra de menus e o notch expandido mostram a última música que você ouviu, com uma linha da letra e um botão para retomar.

<a id="feature-look"></a>

### Aparência

Fonte (a do sistema ou uma sua em .ttf / .otf), tamanho, peso, cores do texto e do fundo, contorno e vidro fosco. A saída para OBS vem com temas de cores e pode salvar os seus; a cor do texto pode seguir a capa do álbum, e a saída para OBS, o notch, a barra de menus e a Touch Bar também podem fluir como um arco-íris. Atalhos também aumentam ou diminuem a letra flutuante na hora.

- Ajustes: Exibição da letra › Letra flutuante › Estilo da saída OBS › Tema
- Ajustes: Exibição da letra › Letra flutuante › Estilo da saída OBS › Meus temas
- Ajustes: Exibição da letra › Notch › Linha da letra › Cor da letra
- Ajustes: Exibição da letra › Barra de menus › Cor › Arco-íris
- Ajustes: Exibição da letra › Letra flutuante › Estilo da saída OBS › Fonte
- Ajustes: Exibição da letra › Letra flutuante › Estilo da saída OBS › Fundo de vidro fosco
- Ajustes: Exibição da letra › Letra flutuante › Estilo da saída OBS › Espessura do contorno
- Ajustes: Atalhos de teclado › Aumentar tamanho da letra flutuante
- Ajustes: Atalhos de teclado › Diminuir tamanho da letra flutuante

<a id="feature-karaoke"></a>

### Preenchimento karaokê palavra por palavra

Cada palavra acende ao ser cantada. A letra flutuante e a janela da letra sempre acendem palavra por palavra; a saída para OBS, o notch, a barra de menus e a Touch Bar têm cada um a própria opção e, desativado, a linha inteira acende de uma vez.

- Ativado por padrão
- Ajustes: Exibição da letra › Letra flutuante › Estilo da saída OBS › Efeito karaokê
- Ajustes: Exibição da letra › Notch › Linha da letra › Efeito karaokê
- Ajustes: Exibição da letra › Barra de menus › Cor › Efeito karaokê
- Ajustes: Exibição da letra › Touch Bar › Cor › Efeito karaokê

<a id="feature-line-transition"></a>

### Transição de linha

Quando a saída para OBS passa para a próxima linha, a anterior desliza para cima e a nova vem em seguida, em vez de trocar no lugar.

- Desativado por padrão
- Ajustes: Exibição da letra › Letra flutuante › Estilo da saída OBS › Transição de linha

<a id="feature-lock-position"></a>

### Bloquear posição

Bloqueie a letra flutuante no lugar para que os cliques passem direto para as janelas abaixo; desbloqueada, segure e arraste a letra para movê-la.

- Desativado por padrão
- Ajustes: Exibição da letra › Letra flutuante › Posição › Bloquear posição
- Ajustes: Atalhos de teclado › (Des)bloquear posição

<a id="feature-hover-controls"></a>

### Controles ao passar o ponteiro

Passar o ponteiro sobre a letra na barra de menus mostra os controles de reprodução.

- Desativado por padrão
- Ajustes: Exibição da letra › Barra de menus › Comportamento › Mostrar controles ao passar o ponteiro

<a id="feature-hide-in-screenshots"></a>

### Oculta em capturas e no compartilhamento de tela

Capturas de tela, gravações e telas compartilhadas deixam a letra de fora, mas você continua vendo. A letra flutuante e o notch têm cada um a própria opção.

- Desativado por padrão
- Ajustes: Exibição da letra › Letra flutuante › Ocultar automaticamente › Ocultar em capturas de tela
- Ajustes: Exibição da letra › Notch › Comportamento › Ocultar em capturas de tela

<a id="feature-hide-when-paused"></a>

### Ocultar ou encolher na pausa

A letra flutuante e o notch somem na pausa ou sem reprodução; em vez disso, o notch pode encolher de volta ao tamanho do próprio notch.

- Desativado por padrão
- Ajustes: Exibição da letra › Letra flutuante › Ocultar automaticamente › Ocultar na pausa
- Ajustes: Exibição da letra › Notch › Comportamento › Ocultar na pausa
- Ajustes: Exibição da letra › Notch › Comportamento › Recolher na pausa

<a id="feature-hide-when-no-lyrics"></a>

### Ocultar em instrumentais e músicas sem letra

Quando a música é instrumental, ou a busca terminou sem encontrar letra, a letra flutuante pode sumir, e o notch e a Touch Bar podem recolher a linha da letra. Nada some enquanto a busca ainda está em andamento. Cada um tem a própria opção.

- Desativado por padrão
- Ajustes: Exibição da letra › Letra flutuante › Ocultar automaticamente › Ocultar se não houver letra
- Ajustes: Exibição da letra › Notch › Comportamento › Recolher linha se não houver letra
- Ajustes: Exibição da letra › Touch Bar › Comportamento › Recolher em instrumentais e sem letra

<a id="feature-title-when-no-lyrics"></a>

### Título da música quando não há letra

Quando não há letra ou a busca ainda está em andamento, a barra de menus mostra o título da música. Ativado por padrão.

- Ativado por padrão
- Ajustes: Exibição da letra › Barra de menus › Comportamento › Mostrar título se não houver letra

<a id="feature-hide-during-ads"></a>

### Sair de cena durante anúncios

Enquanto o player toca um anúncio, a letra flutuante pode sumir e o notch pode encolher até a faixa superior; passar o ponteiro sobre o notch ainda o expande. Cada um tem a própria opção.

- Desativado por padrão
- Ajustes: Exibição da letra › Letra flutuante › Ocultar automaticamente › Ocultar durante anúncios
- Ajustes: Exibição da letra › Notch › Comportamento › Recolher durante anúncios

<a id="feature-hide-in-full-screen"></a>

### Notch sai de cena em tela cheia

A letra no notch se recolhe enquanto um vídeo, um jogo ou qualquer app está em tela cheia.

- Ativado por padrão
- Ajustes: Exibição da letra › Notch › Comportamento › Ocultar em tela cheia

<a id="feature-notch-show-on-lock-screen"></a>

### Notch na Tela Bloqueada

O notch continua mostrando a música que está tocando e a letra na Tela Bloqueada.

- Desativado por padrão
- Ajustes: Exibição da letra › Notch › Comportamento › Mostrar na Tela Bloqueada

<a id="feature-overlay-hide-in-full-screen"></a>

### Letra flutuante sai de cena em tela cheia

Normalmente a letra flutuante fica na frente dos apps em tela cheia. Ative esta opção para que ela se oculte enquanto um vídeo, um jogo ou qualquer app está em tela cheia e volte quando você sair.

- Desativado por padrão
- Ajustes: Exibição da letra › Letra flutuante › Ocultar automaticamente › Ocultar em tela cheia

<a id="feature-title-on-change"></a>

### Título aparece ao trocar de música

O título e o artista de cada nova música deslizam para fora do notch por um instante e depois voltam para dentro.

- Ativado por padrão
- Ajustes: Exibição da letra › Notch › Comportamento › Mostrar título ao trocar de música

<a id="feature-listening-milestones"></a>

### Marcos de audição

Quando uma música chega à 100ª, 1.000ª ou 10.000ª reprodução, ou o seu total no Last.fm passa de um marco, o notch se abre para comemorar. Requer o Last.fm conectado.

- Ativado por padrão
- Ajustes: Exibição da letra › Notch › Comportamento › Marcos de audição

<a id="feature-notch-gestures"></a>

### Gestos do trackpad no notch

Com o ponteiro sobre o notch, deslize dois dedos para a esquerda ou para a direita para trocar de música, ou para cima e para baixo para ajustar o volume do sistema.

- Ativado por padrão
- Ajustes: Exibição da letra › Notch › Comportamento › Gestos do trackpad
- Ajustes: Exibição da letra › Notch › Comportamento › Mostrar com teclas de volume

<a id="feature-notch-lyric-row-fade"></a>

### Esmaecer a linha da letra do notch ao passar o ponteiro

Com o ponteiro na linha da letra do notch, a linha esmaece em vez de expandir e os cliques passam para a janela de baixo; o notch só se expande pelo próprio notch ou pelas laterais.

- Desativado por padrão
- Ajustes: Exibição da letra › Notch › Linha da letra › Esmaecer ao passar o ponteiro

<a id="feature-notch-multiline-lyrics"></a>

### Letra em várias linhas no notch expandido

Quando o notch se expande sob o ponteiro, a área da letra vira uma lista de 3, 5 ou 7 linhas, com a linha atual acendendo palavra por palavra e a lista subindo a cada nova linha; clique em uma linha para ir até ela. Se a linha da letra estiver desativada, o notch fica como uma faixa de status fina e só mostra a letra quando expandido.

- Ativado por padrão
- Ajustes: Exibição da letra › Notch › Expandido › Letra em várias linhas
- Ajustes: Exibição da letra › Notch › Expandido › Linhas

<a id="feature-notch-wave-follows-music"></a>

### Onda sonora que acompanha a música

A onda sonora do notch acompanha o som que o player está tocando de fato, dividida em cinco faixas dos graves aos agudos (macOS 14.2 ou posterior). O Lyrimuse só lê o volume e não salva áudio; o macOS pede uma vez permissão para gravar o áudio do sistema. O que não toca neste Mac, como a reprodução em um iPhone, mantém a onda no ritmo da letra.

- Desativado por padrão
- Ajustes: Exibição da letra › Notch › Ouvido esquerdo › Acompanhar a música
- Ajustes: Player › Permissões e serviços › Gravação de áudio do sistema

<a id="feature-web-lyrics"></a>

### Letra na web: um celular ou tablet como segunda tela, ou uma fonte de navegador no OBS

A letra em um navegador. “Letra na web” mostra em página inteira a capa, as informações da música e a letra rolando; “Saída para OBS” tem fundo transparente e fontes e cores próprias (em “Estilo da saída OBS”), mais um cartão de título (título, artista e capa) no canto superior esquerdo, que pode aparecer sempre, ao trocar de música ou nunca. Cada um tem a própria porta e o próprio ajuste de rede local. Os dois ficam disponíveis só neste Mac até você ativar “Permitir acesso pela rede local”; aí, dispositivos na mesma rede podem escanear um código QR para se conectar, usando um link com uma chave de acesso. Com “Permitir controle remoto” ativado, a página também pode controlar a reprodução e pular para uma linha.

- Desativado por padrão
- Ajustes: Exibição da letra › Janela da letra › Letra na web
- Ajustes: Exibição da letra › Janela da letra › Letra na web › Permitir acesso pela rede local
- Ajustes: Exibição da letra › Letra flutuante › OBS › Saída para OBS
- Ajustes: Exibição da letra › Letra flutuante › OBS › Cartão de título
- Ajustes: Exibição da letra › Janela da letra › Letra na web › Permitir controle remoto

<a id="section-players"></a>

## Players e reprodução

<a id="feature-players"></a>

### Vinte e dois players: escolha vários ou detecte automaticamente

Apple Music, Spotify, QQ Music, NetEase Cloud Music, Kugou, Kuwo, Soda Music, LX Music, KKBOX, Amazon Music, o reAMP no estilo Winamp, o VOX, player local sem perdas e de alta resolução, o Pine Player, player local gratuito que toca quase todos os formatos, o clássico player local foobar2000, trazido do Windows, o Cog, player local de código aberto que também toca formatos chiptune e tracker, o player local Swinsian, feito para bibliotecas grandes, o Plexamp, player de música da Plex para o seu próprio servidor, o MyGo Music, player de código aberto que toca arquivos locais e adiciona outras fontes por plugins, o Audirvana, player de alta resolução para audiófilos, o Kaset, app do YouTube Music, o Pear Desktop, app de desktop de código aberto para o YouTube Music, e o WeRead para audiolivros. Escolha vários de uma vez ou deixe no automático para seguir o que o macOS mostra em Reproduzindo. O rádio do Apple Music também funciona, mostrando o nome e o logotipo da estação enquanto o apresentador fala.

- Ajustes: Player › Apps de música

<a id="feature-web-players"></a>

### YouTube Music e Spotify Web no navegador

Pareie seu navegador uma vez e a música que toca nele também ganha letra, seguindo o progresso da própria página. Uma verificação com um clique informa antes se esse navegador pode ser controlado. Durante anúncios, o notch mostra o tempo restante e qual anúncio está tocando.

- Desativado por padrão
- Ajustes: Player › Web

<a id="feature-skip-youtube-ads"></a>

### Pular anúncios do YouTube Music automaticamente

No YouTube Music do navegador ou no Pear Desktop, os anúncios são pulados assim que o botão “Pular” aparece. Com a opção desativada, você ainda pode pular pelo notch. Requer a permissão de “Acessibilidade”.

- Desativado por padrão
- Ajustes: Player › Web › Pular anúncios do YouTube Music
- Ajustes: Player › Permissões e serviços › Acessibilidade

<a id="feature-other-players"></a>

### Adicionar outros players

Players que não estão na lista podem ser adicionados aos seus players confiáveis a partir da pasta Aplicativos, e o Lyrimuse pergunta quando nota um player desconhecido tocando música.

- Ajustes: Player › Outros apps
- Ajustes: Player › Adicionar app…
- Ajustes: Player › Alertas de novos players

<a id="feature-permissions"></a>

### Permissões, só onde necessário

Apple Music, Spotify, Kaset, VOX, Swinsian e Audirvana precisam da permissão de “Automação” para ler o que está tocando. QQ Music, Kuwo, NetEase Cloud Music e Kugou precisam de “Acesso Total ao Disco” para as letras salvas e as filas, e Soda Music, VOX e Cog, para as filas; o Kuwo também o usa para os favoritos e as capas locais. A calibração do progresso no Amazon Music, no Pine Player e no Cog, a playlist do Pine Player, os botões de aleatório, repetir e favoritar do QQ Music, Kuwo Music, NetEase Cloud Music, Kugou Music, Soda Music, Amazon Music, reAMP, Pine Player, foobar2000 e Cog, o volume do foobar2000 e do Cog e os botões de reprodução do QQ Music, Kuwo Music, NetEase Cloud Music, Soda Music, Pine Player, foobar2000, Cog e MyGo Music enquanto outro app ocupa o Reproduzindo precisam de “Acessibilidade”. Os players na web precisam de “Automação” para o navegador e da opção “Permitir JavaScript de Eventos Apple” dele. Os outros players não precisam de nada. Os Ajustes mostram o estado atual de cada um.

- Ajustes: Player › Permissões e serviços › Permissão de automação
- Ajustes: Player › Permissões e serviços › Acesso Total ao Disco
- Ajustes: Player › Permissões e serviços › Acessibilidade

<a id="feature-controls"></a>

### Controles de reprodução e posição

Reproduza, pause, pule e arraste a barra de progresso no notch expandido, no painel da barra de menus ou no lado esquerdo da janela da letra. Na janela da letra, você também pode pressionar Espaço para reproduzir ou pausar, as setas para a esquerda e para a direita para pular, e clicar em qualquer linha para ir até ela. Aleatório, repetir, favoritar e volume dependem do player: Apple Music, Spotify, Kaset, QQ Music, Kuwo Music, Amazon Music, reAMP, VOX, Pine Player, foobar2000, Cog, Swinsian, Plexamp, Pear Desktop e YouTube Music no navegador têm alguns ou todos eles, e NetEase Cloud Music, Kugou Music, Soda Music, LX Music e MyGo Music têm favoritar, com volume também no LX Music depois que a Open API é ativada nos ajustes dele. Reproduzir, pausar, pular e favoritar podem ter atalhos globais. Enquanto algo como um vídeo no navegador ocupa o Reproduzindo, reproduzir, pausar e pular no QQ Music, Kuwo Music, NetEase Cloud Music, Soda Music, Pine Player, foobar2000, Cog e MyGo Music passam pelos próprios menus ou pela barra de reprodução deles, e não é possível mudar a posição.

- Ajustes: Exibição da letra › Notch › Expandido › Mostrar controles
- Ajustes: Atalhos de teclado › Reproduzir/Pausar
- Ajustes: Atalhos de teclado › Faixa seguinte
- Ajustes: Atalhos de teclado › Faixa anterior
- Ajustes: Atalhos de teclado › Adicionar/remover dos favoritos
- Ajustes: Player › Permissões e serviços › Open API do LX Music

<a id="feature-song-pages"></a>

### Abrir a página da música com um clique

Um clique no menu ⋯ abre a música, o álbum ou o artista na plataforma em que você está ouvindo. Apple Music e KKBOX abrem nos próprios apps, e o Spotify vai direto para a música no app; o resto abre na web: álbuns e artistas do Spotify, QQ Music, Soda Music, Amazon Music e YouTube Music. Kuwo, NetEase Cloud Music e Kugou têm só a página da música.

<a id="feature-about-panels"></a>

### Notas da música, do álbum e do artista

Clique no título, no artista ou no álbum no notch expandido, ou use o menu ⋯ da Letra na web, para ler sobre eles. As notas do álbum e do artista vêm primeiro do Apple Music; se não houver, do Soda Music, Kugou Music e NetEase Cloud Music (só com a interface em chinês), depois da Wikipédia via YouTube Music e por fim do Last.fm. As notas da música vêm do QQ Music (só com a interface em chinês) ou do Last.fm. O Last.fm requer sua conta conectada.

<a id="feature-player-linkage"></a>

### Abrir e encerrar junto com o player

Por player: abrir o player quando o Lyrimuse abre, abrir o Lyrimuse quando o player abre, ou encerrar o Lyrimuse quando todos os players que ele acompanha forem encerrados.

- Desativado por padrão
- Ajustes: Player › Abrir e encerrar › Abrir players ao iniciar
- Ajustes: Player › Abrir e encerrar › Abrir com o player
- Ajustes: Player › Abrir e encerrar › Encerrar com o player

<a id="section-listening"></a>

## Scrobble, Last.fm e compartilhamento

<a id="feature-lastfm"></a>

### Scrobble no Last.fm e perfil de audição

Conecte o Last.fm com um clique, sem token para copiar. Veja as reproduções de hoje, desta semana e de sempre, as Paradas de artistas, álbuns e músicas com a variação de posição, e a “Pegada”: um mapa de calor do ano em que clicar em um dia lista as músicas mais tocadas, as horas de audição, de onde vêm seus artistas e “Neste dia”. Curta qualquer música recente com um clique.

- Desativado por padrão
- Ajustes: Last.fm › Regras › Regras de scrobble

<a id="feature-scrobble-rules"></a>

### Regras de scrobble personalizadas

Conte uma reprodução aos 50%, 75%, 90% ou só no fim; decida o que fazer com músicas de menos de 30 segundos; por padrão, artistas convidados, variantes de escrita do chinês e sufixos como “- Single” são associados ao registro do catálogo do Last.fm, ou envie tudo como está; deixe qualquer player totalmente fora do Last.fm.

- Ajustes: Last.fm › Regras › Momento do scrobble
- Ajustes: Last.fm › Regras › Scrobble de músicas com menos de 30 segundos
- Ajustes: Last.fm › Regras › Modo de correspondência
- Ajustes: Last.fm › Regras › Players com scrobble

<a id="feature-local-log"></a>

### Toda reprodução é registrada primeiro no Mac

As reproduções feitas enquanto o Last.fm não está conectado ficam registradas no seu Mac; depois de conectar, clique em “Enviar pendentes” em “Scrobbles pendentes” na página do Last.fm. Uma reprodução que talvez não tenha chegado ao Last.fm enquanto conectado é conferida com o Last.fm e reenviada automaticamente. O Last.fm só aceita reproduções das últimas duas semanas, aproximadamente.

<a id="feature-listenbrainz"></a>

### Scrobble também no ListenBrainz

Cada reprodução vai para o Last.fm e para o ListenBrainz a partir da mesma leitura, então os dois batem. As reproduções que seu iPhone envia ao Last.fm também podem ser copiadas para o ListenBrainz. Em “Labs”, na barra lateral.

- Desativado por padrão
- Ajustes: Labs › ListenBrainz › Dados da conta

<a id="feature-discord"></a>

### Mostrar no Discord o que você está ouvindo

Seu perfil e sua lista de amigos mostram o player, o título, o artista, a capa e uma barra de progresso; clicar no título ou no artista abre a página web do player. A linha do álbum pode mostrar a linha que está sendo cantada, e é possível adicionar até dois botões. Escolha como o texto é organizado, quais players contam, se continua aparecendo na pausa e qual selo fica sobre a capa, mostre só o player sem dizer a música ou oculte por um tempo.

- Desativado por padrão
- Ajustes: Discord › Mostrar no Discord
- Ajustes: Discord › Players mostrados
- Ajustes: Discord › Ao pausar
- Ajustes: Discord › Ocultar por um tempo
- Ajustes: Discord › O que é mostrado
- Ajustes: Discord › Botões
- Ajustes: Discord › Ocultar detalhes da música

<a id="feature-now-playing-page"></a>

### Uma página web do que está tocando, para compartilhar

Uma página pública com o que você está ouvindo e seu histórico, com livro de visitas, reações, contador de visitantes, os 10 artistas mais ouvidos e visual de vinil, todos opcionais. Só o ListenBrainz já dá a reprodução ao vivo e o histórico; para o resto, implante um Cloudflare Worker seguindo o guia. Em “Labs”.

- Desativado por padrão
- Ajustes: Labs › Push web › Dados da conexão

<a id="feature-digests"></a>

### Resumos de audição diários, semanais, mensais e anuais

Enviados para os canais que você configurar, quantos quiser: Bark, ntfy, ServerChan, Feishu, DingTalk, WeCom, Telegram, Discord, Slack ou um webhook genérico. Cada canal pode mostrar uma prévia de como o envio vai ficar e mandar um teste, e o histórico de entregas mostra se cada envio chegou, com a opção de reenviar os que não chegaram. Os relatórios comparam com o período anterior, citam os artistas que você ouviu pela primeira vez e estimam quanto tempo você ouviu, formatados para cada plataforma com a capa do álbum e um link para o ranking completo. Cada um dos quatro tem a própria opção e, com vários canais, a própria escolha de canais; você escolhe o horário do envio (no fuso horário atual do Mac) e quantos itens cada lista mostra, e cada canal pode usar o relatório completo, breve ou resumido, ou seu próprio título e corpo com marcadores.

- Desativado por padrão
- Ajustes: Alertas push › Canais
- Ajustes: Alertas push › Horário de envio
- Ajustes: Alertas push › Relatórios de audição
- Ajustes: Alertas push › Origem dos dados
- Ajustes: Alertas push › Itens por lista
- Ajustes: Alertas push › Relatório diário de audição
- Ajustes: Alertas push › Resumo semanal de audição
- Ajustes: Alertas push › Resumo de audição mensal
- Ajustes: Alertas push › Resumo de audição anual
- Ajustes: Alertas push › Histórico de envios

<a id="section-general"></a>

## No dia a dia

<a id="feature-onboarding"></a>

### Configuração na primeira abertura

Na primeira vez que você abre o Lyrimuse, ele guia você na escolha dos players, no pareamento de um navegador e na escolha de onde a letra aparece, e verifica cada permissão necessária para você resolver o que faltar na hora.

<a id="feature-language"></a>

### Inglês, chinês simplificado e tradicional, japonês, coreano, espanhol, francês, alemão, italiano, português do Brasil, vietnamita, russo, ucraniano, tailandês e turco

Segue o sistema por padrão, e usa o inglês quando o idioma do sistema não é um desses; a troca vale na hora, sem reiniciar.

- Ajustes: Geral › Aparência e idioma › Idioma

<a id="feature-appearance"></a>

### Claro, escuro ou automático

Os Ajustes, o Gerenciador de letras e o painel da barra de menus podem ficar claros ou escuros; por padrão, seguem o sistema. A letra flutuante é sempre texto branco sobre um halo escuro suave, e a janela da letra e o notch são sempre escuros.

- Ajustes: Geral › Aparência e idioma › Aparência

<a id="feature-shortcuts"></a>

### Atalhos de teclado globais

Mostrar ou ocultar cada tipo de letra (ou todos de uma vez, para reuniões e compartilhamento de tela), abrir a janela da letra e o Gerenciador de letras, buscar, ajustar o tempo, reprodução, favoritar e alternar para o player podem ter atalhos. Nenhum vem definido por padrão.

- Ajustes: Atalhos de teclado › Abrir ajustes
- Ajustes: Atalhos de teclado › Ocultar/restaurar todas as letras
- Ajustes: Atalhos de teclado › Ir para o player
- Ajustes: Atalhos de teclado › Abrir/fechar painel da barra de menus

<a id="feature-deep-links"></a>

### Deep links (lyrimuse://)

Os links lyrimuse:// abrem qualquer página dos Ajustes, a janela da letra ou o Gerenciador de letras e executam toda ação que pode ter atalho, como reprodução, favoritar ou ocultar todas as letras, a partir do app Atalhos, do Raycast, do Alfred e de ferramentas parecidas. Aberto com x-callback-url pelo app Atalhos, um link também pode devolver o título, o artista, o álbum e a linha atual. O cartão “Deep links” na página “Atalhos de teclado” lista todos os links, prontos para copiar.

- Ajustes: Atalhos de teclado › Deep links

<a id="feature-settings-search"></a>

### Busca nos ajustes

Digite no topo da barra lateral dos Ajustes para ir direto a um ajuste, destacado, mesmo dentro de seções recolhidas. Busque em inglês ou em chinês.

<a id="feature-menu-bar-panel"></a>

### Painel da barra de menus

Clique no ícone da barra de menus para abrir um painel inspirado na Central de Controle do macOS: um cartão do que está tocando com capa, letra, progresso e controles, e blocos que ativam ou desativam cada tipo de letra e janela. Mantenha pressionado ou clique com o botão direito em um bloco para virá-lo e ver os ajustes mais usados. Organize do seu jeito: arraste os blocos para movê-los, arraste um canto para mudar o tamanho e adicione ou remova blocos e botões da barra inferior. A barra de espaço e as setas controlam a reprodução e ajustam o tempo da letra, e um atalho pode abrir o painel.

- Ativado por padrão
- Ajustes: Atalhos de teclado › Abrir/fechar painel da barra de menus

<a id="feature-menu-bar-icon"></a>

### Ícone da barra de menus

Doze ícones em três tamanhos, que se movem com a música durante a reprodução, ou a capa do álbum do que está tocando. As ações do dia a dia ficam no menu dele.

- Ativado por padrão
- Ajustes: Geral › Barra de menus e Dock › Ícone da barra de menus
- Ajustes: Geral › Barra de menus e Dock › Capa do álbum
- Ajustes: Geral › Barra de menus e Dock › Tamanho do ícone
- Ajustes: Geral › Barra de menus e Dock › Animar ícone

<a id="feature-dock-icon"></a>

### Mostrar no Dock

Desative para manter só o ícone da barra de menus.

- Ativado por padrão
- Ajustes: Geral › Barra de menus e Dock › Mostrar no Dock

<a id="feature-launch-at-login"></a>

### Abrir ao iniciar sessão

Abre o Lyrimuse quando você inicia sessão no Mac.

- Ativado por padrão
- Ajustes: Geral › Inicialização e notificações › Abrir ao iniciar sessão

<a id="feature-silent-launch"></a>

### Início silencioso

Inicia sem abrir nenhuma janela, só com o ícone da barra de menus.

- Desativado por padrão
- Ajustes: Geral › Inicialização e notificações › Início silencioso

<a id="feature-song-notifications"></a>

### Notificar ao trocar de música

Uma notificação do sistema a cada nova música.

- Desativado por padrão
- Ajustes: Geral › Inicialização e notificações › Notificar ao trocar de música

<a id="feature-backup"></a>

### Backup dos ajustes, migração para um Mac novo

Exporte todos os seus ajustes para um único arquivo, salvo no iCloud Drive por padrão ou numa pasta que você escolher; quando um Mac novo abre o Lyrimuse pela primeira vez e o encontra no iCloud, ele oferece importá-lo.

- Ajustes: Geral › Backup e migração › Backup do iCloud
- Ajustes: Geral › Backup e migração › Arquivo de ajustes

<a id="feature-updates"></a>

### Atualizações automáticas e versões beta

Procura novas versões sozinho; leia as notas e instale pela página “Atualização de software”. Ative “Atualizações beta” para experimentar as novidades antes.

- Desativado por padrão
- Ajustes: Atualização de software › Ajustes de atualização › Verificar automaticamente
- Ajustes: Atualização de software › Ajustes de atualização › Baixar e instalar automaticamente
- Ajustes: Atualização de software › Ajustes de atualização › Atualizações beta

<a id="feature-diagnostics"></a>

### Diagnóstico e relato de bugs com um clique

Reúne logs, relatórios de falhas e o estado do app em um único arquivo, sem credenciais e sem seu nome de usuário. “Comunicar problema” abre uma issue no GitHub com sua versão, macOS e player já preenchidos.

- Ajustes: Sobre › Diagnóstico e dados › Exportar diagnóstico
- Ajustes: Sobre › Atualizações e ajuda › Comunicar problema

<a id="feature-telemetry"></a>

### Dados de uso anônimos, que você pode desativar

No máximo uma vez por dia, envia a versão, o macOS, quais recursos estão ativados e resumos de falhas para o servidor do próprio autor, para decidir o que corrigir primeiro. Nunca títulos de músicas, artistas, caminhos locais ou contas. Ativado por padrão; desative nos Ajustes ou na tela de boas-vindas.

- Ajustes: Sobre › Diagnóstico e dados › Compartilhar dados de uso anônimos

<a id="section-all-settings"></a>

## Todos os ajustes

Todos os ajustes da janela Ajustes, por local: 320 no total. Digite um nome no campo de busca no topo da barra lateral dos Ajustes para ir direto até ele.

### Letra › Origem

- **Fontes de letras**
- **Todas as fontes são consultadas ao mesmo tempo e combinadas em uma ordem fixa**: Texto, sincronização por linha e por palavra, tradução e pronúncia vêm, cada um, da fonte mais bem classificada que concorda com as demais; depois são alinhados em uma única linha do tempo e combinados
- **Preferir a letra do arquivo da música**: Ao tocar um arquivo local, usar primeiro o .lrc de mesmo nome ou a letra incorporada
- **Escolher de novo após atualizar o algoritmo**: Reavaliada em segundo plano; pode mudar para uma versão melhor
- **Compartilhar letra entre entradas da música**: Uma cópia por gravação em todos os players e versões de álbum; edições também são sincronizadas
- **Bloquear letra escolhida à mão**: A letra escolhida manualmente nunca é substituída pela busca automática
- **Pré-carregar próximas músicas**: Obtém com antecedência a letra das próximas músicas

### Letra › Idioma

- **Idioma da tradução**
- **Traduzir quando não houver tradução**: Traduz primeiro neste Mac e, quando não é possível, online
- **Idiomas de tradução**: Idiomas do sistema usados na tradução no dispositivo
- **Escrita chinesa**
- **Idiomas de pronúncia**
- **Pronúncia do japonês**: Romaji, ou hiragana só nos kanji

### Letra › Tempo e divisão

- **Dividir linhas longas**: Linhas longas demais são divididas e mostradas em partes
- **Juntar linhas curtas**: Linhas curtas vizinhas são unidas quando cabem em uma linha
- **Alinhamento de áudio**: Corrige a sincronização da letra com o som que o player está tocando
- **Corrigir a sincronização pelo áudio**: As primeiras linhas corrigem a sincronização da música inteira, e a próxima reprodução a reaproveita
- **Correção pelas primeiras linhas**: A diferença de tempo medida pelas primeiras linhas da música atual, reaproveitada na próxima reprodução
- **Calcular o tempo completo por palavra**: Ao terminar uma música, o tempo por palavra é gerado em segundo plano e o motor de letras o confere e salva
- **Calcular o tempo por palavra também na bateria**: Por padrão, só é calculado na tomada
- **Modelos de alinhamento**
- **Deslocamento do tempo**: Valores positivos adiantam a letra e negativos a atrasam

### Letra › Biblioteca de letras

- **Biblioteca de letras**
- **Buscar letras que faltam**: Só músicas sem letra ou com letra em texto simples
- **Buscar de novo em toda a biblioteca**: Inclui músicas que já têm letra, exceto as editadas, calibradas e instrumentais
- **Intervalo de varredura**: Segundos entre músicas; recomenda-se pelo menos 2 segundos para evitar limites de solicitações
- **Pasta de letras**: Os arquivos existentes não são movidos quando você muda o local
- **Formato de letra palavra por palavra**
- **Importar pasta de letras**: Associa os arquivos de letra de uma pasta às músicas da sua biblioteca, com prévia antes de importar
- **Importação de pasta**
- **Pasta monitorada**: Arquivos de letra novos ou alterados na pasta são importados automaticamente: músicas sem letra a recebem na hora e as que já têm não mudam
- **Biblioteca de importação**: Ver e apagar letras importadas

### Player

- **Apps de música**
- **Web**: A letra também funciona com música tocando no navegador. Clique em + para parear o navegador que você usa; a posição é lida direto da página, então a letra sincroniza logo após a troca de música
- **Outros apps**: Apps não listados acima também podem ser usados como players: depois de adicionados, as músicas deles mostram a letra e contam para o seu histórico de reprodução
- **Adicionar app…**: Escolha um em Aplicativos, sem esperar que comece a tocar
- **Alertas de novos players**

### Player › Web

- **Pular anúncios do YouTube Music**: Anúncios puláveis são pulados assim que aparecem

### Player › Permissões e serviços

- **Permissão de automação**
- **Acesso Total ao Disco**
- **Acessibilidade**
- **Gravação de áudio do sistema**
- **Gravação de tela**
- **Open API do LX Music**: O Lyrimuse lê a posição de reprodução do LX Music e ajusta o volume dele por esta API
- **API do Pear Desktop**: O Lyrimuse lê do Pear Desktop o ID e o tipo da música atual e a fila de reprodução por esta API
- **Motor de letras**: Lê o status de reprodução e obtém a letra e a capa

### Player › Abrir e encerrar

- **Abrir e encerrar**: Só aparecem os players que você selecionou. Com “Detecção automática” ativada, os players instalados neste Mac também aparecem
- **Abrir players ao iniciar**
- **Abrir com o player**
- **Encerrar com o player**

### Exibição da letra › Letra flutuante

- **Letra flutuante**
- **Mostrar/ocultar letra flutuante**: Atalho global, ⇧⌘F por padrão
- **OBS**

### Exibição da letra › Letra flutuante › Texto

- **Tamanho**
- **Espaçamento**
- **Opacidade não cantada**: O brilho das palavras ainda não cantadas no karaokê
- **Sombra**: Um halo escuro e suave fica sob o texto. Quase não aparece no preto e mantém o texto legível no branco ou em fundos carregados; escolha Forte se ainda estiver difícil de ler
- **Adaptar ao fundo**: Ajusta a sombra em tempo real conforme o quanto a imagem atrás da letra flutuante é clara e carregada: mais leve em fundos escuros e lisos, mais forte em fundos claros ou carregados. O que você escolheu em Sombra continua valendo por cima. Precisa da permissão de Gravação de Tela: só a pequena área atrás da letra flutuante é lida, e o brilho é calculado na memória, sem ser salvo nem enviado. Enquanto estiver ativado, o macOS pode mostrar o indicador de gravação de tela

### Exibição da letra › Letra flutuante › Layout

- **Largura máxima**
- **Máx. linhas por verso**: Acima disso, a linha inteira encolhe até caber; nada é cortado
- **Alinhamento**
- **Duetos**: Esquerda e direita põe os dois cantores em lados opostos. Por cor segue o alinhamento e dá outra cor ao segundo cantor

### Exibição da letra › Letra flutuante › Conteúdo

- **Pronúncia**
- **Tradução**
- **Próxima linha**

### Exibição da letra › Letra flutuante › Posição

- **Bloquear posição**: Bloqueada, os cliques atravessam a letra flutuante; desbloqueada, segure a letra para arrastá-la
- **Encaixar no centro da tela**: Ao ser arrastado perto da linha central vertical da tela ou da altura padrão, alinha-se sozinho e mostra uma guia
- **Janela ativa**: Vai para a tela da janela que você está usando; cada tela lembra a própria posição
- **Restaurar local padrão**: Centralizado na horizontal, perto da parte inferior da tela

### Exibição da letra › Letra flutuante › Ocultar automaticamente

- **Ocultar em capturas de tela**
- **Ocultar na pausa**
- **Ocultar se não houver letra**
- **Ocultar durante anúncios**
- **Ocultar em tela cheia**

### Exibição da letra › Letra flutuante › OBS

- **Saída para OBS**: Sobreponha a letra à sua transmissão como fonte de navegador. Defina a largura e a altura com o tamanho da tela do OBS
- **URL da fonte de navegador**
- **Cartão de título**: Mostra título, artista e capa no canto superior esquerdo
- **Permitir acesso pela rede local**: Dispositivos na mesma rede podem se conectar com um link que inclui uma chave de acesso
- **Link de acesso**
- **Link alternativo (endereço IP)**
- **Redefinir chave de acesso**: Os links que você já compartilhou vão parar de funcionar
- **Porta**: Depois de mudar, atualize a URL no OBS
- **Estilo da saída OBS**

### Exibição da letra › Letra flutuante › Estilo da saída OBS

- **Tema**
- **Meus temas**
- **Fonte**
- **Peso**
- **Corpo da pronúncia**
- **Corpo da tradução**
- **Corpo da próxima**
- **Efeito karaokê**
- **Cor do texto**
- **Contorno do texto**
- **Cor do contorno**
- **Espessura do contorno**
- **Cor não cantada**
- **Cor de fundo**
- **Fundo de vidro fosco**
- **Densidade do vidro**
- **Linhas longas**: Quebrar (padrão): linhas longas continuam na linha seguinte e a janela fica mais alta Rolar: cada linha ocupa uma só linha e o excesso rola na horizontal, acompanhando o canto se a linha tiver tempos por palavra
- **Transição de linha**: Ao mudar de linha, a próxima sobe para a posição atual. Quando desativado, as linhas mudam na hora
- **Pronúncia**
- **Tradução**
- **Próxima linha**
- **Largura**

### Exibição da letra › Notch

- **Letra no notch**
- **Estilo**
- **Tela**
- **Ouvido esquerdo**
- **Ouvido direito**
- **Largura**
- **Largura expandida**
- **Restaurar padrões**: A largura e a opção “Letra no notch” ficam como estão

### Exibição da letra › Notch › Estilo

- **Fundo expandido**
- **Cantos**
- **Cantos expandidos**
- **Linha de progresso**: Mostra o progresso da reprodução quando não está expandido

### Exibição da letra › Notch › Ouvido esquerdo

- **Onda sonora**: Aparece em um lado por vez
- **Acompanhar a música**: Acompanha o som do player e precisa de permissão para gravar o áudio do sistema; só o volume é lido e nenhum áudio é salvo

### Exibição da letra › Notch › Linha da letra

- **Letra no modo recolhido**: Quando desativado, só fica a faixa da altura do notch até você passar o ponteiro para expandir
- **Alinhamento**
- **Cor da letra**
- **Segunda linha**
- **Sem tradução**
- **Sem pronúncia**
- **Prévia da próxima linha ao expandir**
- **Altura**: Altura da linha da letra, igual em repouso e expandida. Por padrão, cabe exatamente o texto (mais alta com a segunda linha ativada); você pode aumentá-la
- **Efeito karaokê**
- **Mostrar capa**
- **Posição da capa**
- **Esmaecer ao passar o ponteiro**

### Exibição da letra › Notch › Fonte

- **Fonte**
- **Peso**
- **Tamanho**

### Exibição da letra › Notch › Expandido

- **Letra em várias linhas**: Mostra várias linhas da letra quando expandido, com a linha atual acendendo palavra por palavra
- **Linhas**
- **Mostrar controles**
- **Mostrar deslocamento**
- **Ações rápidas**
- **Informações da música**

### Exibição da letra › Notch › Comportamento

- **Recolher na pausa**
- **Ocultar em capturas de tela**
- **Ocultar na pausa**
- **Recolher linha se não houver letra**
- **Recolher durante anúncios**
- **Ocultar em tela cheia**
- **Mostrar na Tela Bloqueada**
- **Marcos de audição**
- **Mostrar título ao trocar de música**
- **Mostrar com teclas de volume**
- **Gestos do trackpad**

### Exibição da letra › Barra de menus

- **Letra na barra de menus**
- **Restaurar padrões**: A largura e a opção “Letra na barra de menus” não mudam

### Exibição da letra › Barra de menus › Conteúdo

- **O que é mostrado**
- **Segunda linha**
- **Sem tradução**
- **Sem pronúncia**
- **Ícone ao lado da letra**: O ícone se preenche de baixo para cima para mostrar o progresso, com as cores definidas em “Cor”

### Exibição da letra › Barra de menus › Layout

- **Posição**: Centro: a letra aparece no meio da barra de menus, sem cobrir os menus de apps, os ícones à direita nem o notch
- **Mostrar em**
- **Modo de largura**: Fixo: todas as músicas usam a largura definida Adaptável: cada música recebe a largura da sua letra, até a largura definida
- **Alinhamento**

### Exibição da letra › Barra de menus › Cor

- **Efeito karaokê**
- **Arco-íris**: A letra flui da esquerda para a direita nas cores do arco-íris, mais escura em uma barra de menus clara; as cores do sistema voltam enquanto o menu está aberto
- **Cor do texto**
- **Cor cantada**: A cor da parte cantada e da parte preenchida do ícone de progresso ao lado da letra. Por padrão segue a cor de destaque do sistema (mais clara numa barra de menus escura); uma cor personalizada é usada como está, sem clarear

### Exibição da letra › Barra de menus › Fonte

- **Fonte**
- **Peso**
- **Tamanho**

### Exibição da letra › Barra de menus › Largura

- **Largura máxima**

### Exibição da letra › Barra de menus › Comportamento

- **Mostrar controles ao passar o ponteiro**: Mostra Anterior, Reproduzir/Pausar e Seguinte ao passar o ponteiro sobre a letra
- **Mostrar título se não houver letra**: Mostra o título da música no lugar da letra quando não há letra ou ela ainda está sendo buscada
- **Manter letra na pausa**: Na pausa, fica na linha atual em vez de recolher para o ícone

### Exibição da letra › Touch Bar

- **Letra na Touch Bar**
- **Restaurar padrões**: O ajuste “Letra na Touch Bar” não muda

### Exibição da letra › Touch Bar › Conteúdo

- **Segunda linha**
- **Sem tradução**
- **Sem pronúncia**
- **Tamanho**

### Exibição da letra › Touch Bar › Layout

- **Alinhamento**
- **Mostrar capa**
- **Posição da capa**
- **Mostrar controles**: Anterior, Reproduzir/Pausar e Seguinte, mais um botão de ajustes
- **Posição dos controles**
- **Mostrar botão “Mais”**: Toque nele para alternar para posição de reprodução, calibração da letra, favorito, aleatório/repetir e volume. Itens que o player atual não suporta ficam ocultos
- **Ocultar Control Strip ao expandir**: A letra ocupa a Touch Bar inteira. Para acessar brilho, volume e outros botões do sistema, toque primeiro em ✕ à esquerda para recolher a letra
- **Control Strip**: Adicione, remova ou reordene os botões de brilho, volume e outros do sistema à direita da Touch Bar em Ajustes do Sistema › Teclado › Ajustes da Touch Bar…

### Exibição da letra › Touch Bar › Cor

- **Efeito karaokê**
- **Cor do texto**: Branco, cor da capa, cor personalizada ou arco-íris
- **Brilho do texto esmaecido**: Brilho das palavras não cantadas e da segunda linha

### Exibição da letra › Touch Bar › Comportamento

- **Expandir ao iniciar a reprodução**: Mostra a letra quando a reprodução é retomada após uma pausa. Trocar de música durante a reprodução não a expande, e a letra que você recolheu continua recolhida
- **Recolher na pausa**: Recolhe-se no botão da Control Strip após 10 segundos em pausa e expande de novo quando a reprodução é retomada
- **Recolher em instrumentais e sem letra**: Só recolhe depois de confirmar que não há letra e expande de novo quando ela é encontrada. Continua visível durante a busca
- **Recolher ao digitar**: Recolhe enquanto o cursor está em um campo de texto para mostrar os candidatos do método de entrada e as sugestões de digitação, e expande ao sair dele. Requer a permissão de “Acessibilidade”

### Exibição da letra › Janela da letra

- **Janela da letra**
- **Letra na web**: Mostrar a janela da letra em um navegador
- **Restaurar padrões**

### Exibição da letra › Janela da letra › Texto

- **Fonte**: Fonte da letra na janela da letra (texto, tradução e pronúncia)
- **Peso**
- **Tamanho**: Ajusta-se automaticamente à largura da janela; aqui você aumenta ou diminui a partir disso

### Exibição da letra › Janela da letra › Layout

- **Mostrar capa**: A capa do álbum e o título da música à esquerda da letra; com a janela estreita, só a letra aparece
- **Mostrar controles**: Barra de progresso, botões de reprodução e volume (conforme o player)
- **Ocultar quando ocioso**: Some quando o ponteiro fica parado por 3 segundos ou sai da janela; mova o ponteiro para que volte
- **Alinhamento**: Com alinhamento à esquerda, os dois cantores de um dueto ficam à esquerda e à direita
- **Espaçamento**
- **Desfoque de profundidade**: As linhas além da atual ficam mais desfocadas quanto mais distantes estão

### Exibição da letra › Janela da letra › Conteúdo

- **Tradução**
- **Pronúncia**

### Exibição da letra › Janela da letra › Fundo

- **Fundo dinâmico**: Um fundo que flui lentamente, criado a partir da capa do álbum; desativado, um fundo escuro de cor sólida
- **Brilho do fundo**
- **Pulsar com a música**: O fundo pulsa suavemente com a bateria e o baixo que o player está tocando. Requer a permissão de Gravação de áudio do sistema; o áudio é analisado apenas neste Mac e nunca é gravado, salvo ou enviado

### Exibição da letra › Janela da letra › Letra na web

- **Endereço local**
- **Permitir acesso pela rede local**: Dispositivos na mesma rede podem se conectar com um link que inclui uma chave de acesso
- **Permitir controle remoto**: Controle a reprodução e pule para a letra em outros dispositivos
- **Link de acesso**
- **Link alternativo (endereço IP)**
- **Redefinir chave de acesso**: Os links que você já compartilhou vão parar de funcionar
- **Porta**: Depois de mudar, escaneie o código QR de novo para reconectar
- **Capa animada**: Só em alguns álbuns; pausa no Modo Pouca Energia ou com “Reduzir movimento” ativado
- **Origem**
- **Cache de capas animadas**: Espaço em disco usado pelas capas animadas baixadas; o que for limpo será baixado de novo na próxima exibição

### Atalhos de teclado

- **Deep links**: Abra-os pelo app Atalhos, Raycast, Alfred e ferramentas parecidas. Passe o cursor sobre um atalho acima para copiar o link dessa ação
- **Mostrar/ocultar letra flutuante**
- **Mostrar/ocultar letra no notch**
- **Espiar a letra no notch**
- **Alternar letra na barra de menus**
- **Expandir/recolher letra da Touch Bar**
- **Ocultar/restaurar todas as letras**
- **(Des)bloquear posição**
- **Mostrar/ocultar tradução**
- **Mostrar/ocultar pronúncia**
- **Aumentar tamanho da letra flutuante**
- **Diminuir tamanho da letra flutuante**
- **Abrir gerenciador de letras**
- **Abrir janela da letra**
- **Buscar letra**
- **Abrir ajustes**
- **Ir para o player**
- **Abrir/fechar painel da barra de menus**
- **Adiantar letra**
- **Atrasar letra**
- **Zerar deslocamento**
- **Incremento**: Quanto muda a cada vez que você pressiona o atalho
- **Reproduzir/Pausar**
- **Faixa seguinte**
- **Faixa anterior**
- **Adicionar/remover dos favoritos**

### Geral › Barra de menus e Dock

- **Ícone da barra de menus**
- **Capa do álbum**
- **Tamanho do ícone**
- **Animar ícone**
- **Mostrar no Dock**

### Geral › Aparência e idioma

- **Aparência**: Cores dos Ajustes, do Gerenciador de letras e do painel da barra de menus
- **Idioma**

### Geral › Inicialização e notificações

- **Abrir ao iniciar sessão**
- **Início silencioso**
- **Notificar ao trocar de música**

### Geral › Rede

- **Proxy**

### Geral › Backup e migração

- **Backup do iCloud**
- **Arquivo de ajustes**: Inclui credenciais em texto simples. Exporta os ajustes e a biblioteca de letras em dois arquivos; importar substitui todos os ajustes
- **Apagar todos os ajustes**: Apaga só os ajustes deste Mac; backups e arquivos exportados são mantidos. Não pode ser desfeito

### Labs

- **Gravar automaticamente nos arquivos das músicas**: Ao tocar uma música local, grava a letra escolhida no arquivo
- **Sobrescrever a letra gravada por outros apps**: A letra existente é copiada antes de ser substituída

### Atualização de software

- **Atualização de software**

### Atualização de software › Ajustes de atualização

- **Verificar automaticamente**: Busca uma nova versão uma vez por dia
- **Baixar e instalar automaticamente**: Baixa em segundo plano e instala quando você encerra o Lyrimuse
- **Atualizações beta**: Versões de pré-lançamento; podem ser instáveis

### Sobre › Atualizações e ajuda

- **Comunicar problema**: Abre uma nova issue no GitHub já com sua versão, macOS e player preenchidos
- **Obter ajuda**: Pergunte na categoria Q&A do GitHub Discussions
- **Lista de recursos**: Todos os recursos, onde encontrá-los nos Ajustes e o estado padrão de cada um

### Sobre

- **Site**
- **Comunidade no Discord**: Converse com outros usuários, tire dúvidas ou sugira recursos
- **Grupo no Telegram**: Converse com outros usuários, tire dúvidas ou sugira recursos
- **Grupo do QQ**: Converse com outros usuários, tire dúvidas ou sugira recursos
- **Aviso de direitos autorais**
- **Licenças de terceiros**: Componentes e dicionários de código aberto
- **Licença de código aberto**: GPL-3.0

### Sobre › Diagnóstico e dados

- **Exportar diagnóstico**: Registros, relatórios de falhas e estado do app em um só arquivo, sem credenciais de contas. Nomes de músicas e caminhos locais continuam nele, então revise antes de publicar
- **Registro de atividade**: O registro bruto do motor de letras, para você mesmo investigar problemas
- **Pasta de dados**: Texto simples. Credenciais de contas, aparência e atalhos não são incluídos; para migrar tudo, use “Backup e migração”
- **Compartilhar dados de uso anônimos**: Ajuda a melhorar o Lyrimuse: versão, sistema, recursos usados e relatórios de falhas. Nunca títulos de músicas ou contas
- **Cache**: Capas e consultas que podem ser obtidas de novo

### Labs › ListenBrainz

- **Dados da conta**

### Last.fm › Regras

- **Regras de scrobble**
- **Modo de correspondência**: O artista e o título enviados ao Last.fm Inteligente: usa a grafia mais ouvida no Last.fm, ou envia como está quando não há correspondência. Álbuns perdem “ - Single” / “ - EP” Personalizado: defina título e artista separadamente Bruto: envia exatamente o que o player informa
- **Título**: Correspondência: usa a grafia do Last.fm, ex.: 那个女孩 → 那個女孩, ou envia como está quando não há registro. Álbuns também perdem “ - Single” / “ - EP” Bruto: envia exatamente o que o player informa
- **Artista**: Correspondência: usa a grafia do Last.fm, ex.: Wang Leehom → 王力宏, ou envia como está quando não há registro Só o primeiro: envia só o primeiro artista creditado, ex.: 陶喆, 卢广仲 → 陶喆. Não corta quando Título está em Correspondência e o Last.fm tem a música Bruto: envia exatamente o que o player informa
- **Momento do scrobble**
- **Scrobble de músicas com menos de 30 segundos**: Quando ativado, essas músicas fazem scrobble ao chegar à metade. As regras oficiais do Last.fm as ignoram
- **Players com scrobble**

### Labs › Push web

- **Dados da conexão**

### Alertas push

- **Canais**: Os relatórios de audição vão para todos os canais ativados. Com vários canais, escolha os de cada relatório em “Relatórios de audição” abaixo. Clique em uma linha para editar ou enviar um teste; clique com o botão direito para apagar
- **Horário de envio**
- **Relatórios de audição**
- **Origem dos dados**
- **Itens por lista**: Quantos artistas, álbuns e músicas principais listar
- **Resumo semanal de audição**
- **Relatório diário de audição**
- **Resumo de audição mensal**
- **Resumo de audição anual**
- **Histórico de envios**

### Discord

- **Mostrar no Discord**: Quando ativado, a música que você está ouvindo aparece no seu perfil do Discord e na lista de amigos. Se seus amigos não a virem, vá em Configurações de usuário › Privacidade de atividade no Discord e ative o compartilhamento de atividade
- **O que é mostrado**
- **Depois de “Ouvindo”**: O “××” de “Ouvindo ××” no seu perfil. O Discord no iOS e na web ignora isso e continua mostrando o player Com “Título” ou “Artista” aqui, “Abaixo do seu nome” não pode mostrar o player
- **Abaixo do seu nome**: O Discord só pode mostrar abaixo do seu nome a primeira linha, a segunda ou o que vem depois de “Ouvindo”. Se nem o título nem o artista estiverem em um desses lugares, essa opção fica indisponível
- **Selo na capa**
- **Ao pausar**
- **Informações da música**
- **Texto de status**
- **Capa e progresso**
- **Rotular artista e álbum**: Adiciona “de” antes do artista e “em” antes do álbum. Não é adicionado quando o título e o artista estão na mesma linha
- **Botões**
- **Botão personalizado**
- **“Ouvir no player”**: Abre a página desta música no site do player atual, igual a clicar no título. Fica oculto quando não há página
- **“Obter Lyrimuse”**
- **Privacidade**
- **Ocultar por um tempo**
- **Ocultar detalhes da música**: Mostra só o player que você usa e o progresso. O título, o artista, o álbum, a letra, os links e o botão “Ouvir no player” não são enviados
- **Mostrar barra de progresso**: Quando desativado, não há barra de progresso; o Discord mostra o tempo decorrido, que não pode ser desativado
- **Players mostrados**
