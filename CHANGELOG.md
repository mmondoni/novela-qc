# Changelog

Todas as mudanças notáveis deste projeto serão documentadas neste arquivo.

O formato é baseado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/), e este projeto segue [Versionamento Semântico](https://semver.org/lang/pt-BR/).

## [1.2.0] - 2026-11-26

### Adicionado
- **Cards de resumo clicáveis com filtro:** clicar em **Críticos**, **Atenção** ou **Legendas** filtra a lista abaixo para exibir apenas os episódios com aquele tipo de erro, com timecodes detalhados e botão **Abrir Vídeo** em cada card.
- **Thumbnails dos vídeos na área de arrastar:** faixa horizontal com miniatura vertical 9:16 e nome de cada episódio carregado.
- **Arrastar e soltar para o Roteiro:** a barra de Roteiro oficial (`.pdf`/`.txt`) agora aceita drag-and-drop direto com destaque visual.

### Alterado
- **Regra de ouro para comparação com o roteiro (IA e offline):** o áudio falado em cena passa a ser a verdade absoluta — adaptações naturais de atuação (ex.: *"comprar pão"* → *"comprar bolo"*) não são mais sinalizadas como erro quando a legenda acompanha corretamente o áudio; o roteiro atua apenas como guia de contexto, sentido e grafia de nomes próprios.
- Atualização de versão para `v1.2` Universal (`NovelaQC-v1.2-Universal.dmg`).

## [1.1.0] - 2026-11-26

### Adicionado
- Aplicativo nativo macOS Universal (`arm64` + `x86_64`, macOS 13.0+) em SwiftUI (`NovelaQCApp.swift`).
- Motor de QC de vídeo e legendas (`QCEngine.swift`) com detecção e análise automatizada de episódios.
- Auditor de IA (`AIAuditor.swift`) para cruzamento de legendas com roteiro via chave Gemini opcional.
- Gerador de relatórios de revisão (`ReportGenerator.swift`).
- Pipeline completo de empacotamento macOS (`build_universal.sh`, `make_dmg.sh`, `make_icon.swift`, `make_dmg_bg.swift`) gerando `NovelaQC-v1.1-Universal.dmg`.
- Utilitários CLI de suporte (`qc_video.swift`, `dump_subs.swift`, `verify_critical.swift`, `extract_audio.swift`, `txt_to_pdf.swift` e scripts Python de lote).
