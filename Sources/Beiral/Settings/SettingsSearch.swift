import Foundation

/// Busca nos Ajustes: o que cada página tem, com as palavras que a pessoa procuraria.
enum SettingsIndex {
    struct Match: Identifiable, Equatable {
        let page: SettingsPage
        /// Opções da página que batem com a busca (vazio: só o título da página bateu).
        let hits: [String]
        var id: SettingsPage { page }
    }

    static func entries(_ page: SettingsPage) -> [String] {
        switch page {
        case .general: ["Abrir no login", "Ícone na barra de menus", "Redefinir todos os ajustes", "Sair do Beiral"]
        case .modules: ["Módulos: ligar e desligar", "Bandeja", "Área de transferência", "Captura e gravação", "Mensagens", "Agentes de IA", "Prancheta, Printou, Ledge e Entalhe"]
        case .appearance: ["Estilo do notch aberto: Classic e Glass", "Nível do vidro", "Estilo do notch fechado: Compacto e Inline",
                           "Velocidade da animação", "Menu de áreas", "Nomes no menu", "Largura do Nook", "Largura e altura do notch aberto",
                           "Tamanho do notch fechado: lados, centro e altura", "Ajustar à resolução da tela", "Botões redondos", "Margem do conteúdo", "Restaurar padrões"]
        case .behavior: ["Abrir ao passar o mouse", "Espera para abrir", "Fica aberto depois de sair", "Resposta tátil",
                         "Gestos com dois dedos", "Área ao abrir", "Resumo ao passar o mouse nas laterais",
                         "Não fechar enquanto escrevo", "Bloquear o notch enquanto escrevo"]
        case .shortcuts: ["API por URL (beiral://)", "⇧⌘3, ⇧⌘4 e ⇧⌘5 do macOS", "Atalhos de teclado", "Atalhos das áreas", "Atalho da área de transferência", "Atalho do Pocket", "Atalhos de captura"]
        case .displays: ["Telas com notch", "Todas as telas", "Tela cheia", "Ilha da câmera", "Alça em telas sem notch", "Monitor externo"]
        case .music: ["Área Música no menu", "Abrir o notch em Música", "Música no notch fechado", "Fonte de mídia: Spotify e Apple Music", "Aleatório, repetir e curtir", "Layout do player", "Letra sincronizada",
                      "Visualização: barras, ondas, círculo, GIF", "Cantos da capa", "Espectro de áudio em tempo real"]
        case .hud: ["Volume, brilho e Caps Lock", "Substituir o HUD do macOS", "Som ao mudar o volume", "Cores na barra de volume"]
        case .activities: ["Live Activities", "Segunda bolha", "Bateria fraca e carregador", "Fones e AirPods Bluetooth", "Downloads", "Timers e cronômetro"]
        case .lock: ["Música e widgets na tela de bloqueio", "Capa em tela cheia e fundo animado", "Letra sincronizada na tela de bloqueio",
                     "Posição dos cartões", "Linha de status: clima, bateria, uso de IA", "Agentes na tela de bloqueio",
                     "Controle de volume e brilho nas bordas", "Manter a tela ativa", "Cartões de vidro e fundos escuros",
                     "Sons de bloqueio e desbloqueio", "Cadeado no notch"]
        case .tray: ["Tray", "Largura do Tray", "Lista ou grade", "Arquivos ao lado do notch", "Converter arquivos: qualidade", "Pocket: sacudir para abrir",
                     "Sensibilidade da sacudida", "Teclado na Bandeja", "⌘C duas vezes", "Toque duplo no atalho", "Apps ignorados no arrasto", "Tecla para não abrir", "PNG ou JPEG ao arrastar", "Compartilhar", "Importar do iPhone", "Menu PDF da impressão", "Abrir com", "Vários Pockets", "Baixar vídeo de link copiado", "Qualidade do vídeo", "Pasta dos vídeos", "Cortar vídeo", "Histórico de vídeos"]
        case .capture: ["Área Captura no menu", "Captura de tela", "Screenshot", "Miniatura de acesso rápido", "Pasta das capturas", "Formato: PNG, JPEG, HEIC", "Nome do arquivo", "Som do obturador", "Fundo e sombra da janela", "Timer", "Congelar a tela", "Fixar imagem na tela", "Histórico de capturas"]
        case .clipboard: ["Histórico da área de transferência", "Som ao copiar", "Prateleira ou notch", "Colar direto no app", "Colar sem formatação", "Pilha", "Abrir o notch na área de transferência", "Salvar o histórico", "Histórico cifrado", "Dados sensíveis: senhas, chaves, cartões, CPF", "Limpar links de rastreio", "Compartilhamento de tela", "Apps ignorados", "Tamanho dos cartões"]
        case .calendar: ["Área Calendário no menu", "Abrir o notch em Calendário", "Contagem até o próximo evento", "Somente reuniões", "Calendários a exibir", "Eventos de dia inteiro"]
        case .widgets: ["Fileira do Nook", "Widgets ligados", "Pomodoro: foco e pausas", "Sons de chuva e de fim", "Terminal: tema e fonte",
                       "Terminal: pasta inicial, cursor, Option como Meta, manter aberto, menu", "Prompter: roteiros, idioma, contagem, atalhos",
                       "Espelho: câmera, formato, ligar ao abrir", "Pulse: GPU, bateria, anéis, lista, intervalo", "Atalhos e scripts: colunas, editar, reordenar",
                       "Clima: localização ou cidade, unidade, qualidade do ar"]
        case .messages: ["Mensagens iMessage", "Cartão ou compacto", "Esconder o texto no aviso", "Acesso total ao disco", "Contatos"]
        case .agents: ["Claude Code, Codex, Cursor, Copilot, Antigravity, Grok", "Hooks", "Aprovar pedidos no notch", "Limites do Claude",
                       "Modo privacidade", "Som quando um agente precisar de você", "Anel do limite restante no notch fechado",
                       "O que a sessão mostra: velocidade, tokens, duração, modelo", "Agente principal: ordem dos agentes",
                       "Cartão de conclusão: 3, 6 ou 10 s", "Ícone de pensamento", "Efeito de tarefa", "Partículas no gráfico"]
        case .permissions: ["Permissões do macOS", "Acessibilidade", "Câmera", "Gravação de tela", "Tour de boas-vindas"]
        case .about: ["Versão", "Novidades", "Atualização", "Privacidade"]
        }
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
    }

    /// Todas as palavras da busca precisam aparecer na mesma opção (ou no título da página).
    static func search(_ query: String) -> [Match] {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return SettingsPage.allCases.map { Match(page: $0, hits: []) } }
        func has(_ text: String) -> Bool {
            let t = fold(text)
            return words.allSatisfy(t.contains)
        }
        return SettingsPage.allCases.compactMap { page in
            let hits = entries(page).filter(has)
            return hits.isEmpty && !has(page.title) ? nil : Match(page: page, hits: hits)
        }
    }
}
