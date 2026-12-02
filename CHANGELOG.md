# Changelog

Todas as mudanças notáveis deste projeto serão documentadas neste arquivo.

O formato é baseado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/), e este projeto segue [Versionamento Semântico](https://semver.org/lang/pt-BR/).

## [1.3.1] - 2026-12-02

### Adicionado
- **Executável Portátil 100% Standalone (`NovelaQC-v1.3.1-Windows-Portable.exe`):** arquivo único (sem pasta `_internal` ao lado), com `ffmpeg.exe`, `ffprobe.exe` e modelos RapidOCR embutidos + splash screen nativa ao abrir.
- **Instalador Windows (`NovelaQC-v1.3.1-Windows-Setup.exe`):** instalador oficial via Inno Setup em português com atalho no Menu Iniciar, opção de ícone na Área de Trabalho e desinstalador limpo.
- **Splash Screen / Tela de Boas-Vindas no Windows (igual ao macOS):** explica o modo offline, o passo a passo da Gemini API Key com link direto para o Google AI Studio, opção *"Não mostrar ao abrir"* e crédito em destaque para **Marcos Mondoni**.
- **Progresso ao vivo por episódio + indicador giratório (spinner):** barra de progresso contínua (`0–100%`) e status em tempo real por etapa (*Analisando vídeo frame a frame*, *OCR de legendas*, *Áudio/silêncios*, *Contact sheets*, *Gemini AI*) para eliminar qualquer sensação de travamento.

## [1.3.0] - 2026-12-02

### Adicionado
- **Versão Windows Portátil (`NovelaQC-v1.3.0-Windows-Portable.zip`):** aplicativo desktop completo em PySide6 (Qt6) com 100% de paridade com o macOS v1.2.1, incluindo `NovelaQC.exe`, `ffmpeg.exe`, `ffprobe.exe` e modelos offline do RapidOCR ONNX embutidos (sem necessidade de instalar dependências no Windows).
- **Motor técnico multiplataforma (`windows/qc_engine.py`):** análise frame a frame de Media Pending/Offline, Black no export, Flash Frames (filtrando fades brancos de flashback), planos sem cor/Log, silêncios, falta de diálogo, OCR de legendas em português e geração de contact sheets (`shots_color.jpg` e `suspects.jpg`).
- **Auditoria IA + Relatórios no Windows (`windows/ai_auditor.py`, `windows/report_generator.py`):** integração com Gemini (`gemini-flash-latest`), parser de roteiro PDF/TXT, relatório PDF A4 com evidências visuais e texto pronto para WhatsApp.
- **CI automático no GitHub Actions (`.github/workflows/build-windows.yml`):** compila automaticamente o pacote portátil Windows em `windows-latest` a cada atualização em `windows/` ou nova tag.

## [1.2.1] - 2026-11-26

### Adicionado
- Botão **"Listar da minha chave"** nas Configurações de IA para consultar dinamicamente os modelos Gemini habilitados na API Key do usuário.

### Corrigido
- **Botão Cancelar:** agora interrompe imediatamente todo o lote em execução (fila de episódios, leituras de vídeo/OCR/áudio e requisições HTTP da API Gemini), sem continuar para o próximo episódio.
- **Compatibilidade com a API do Gemini:** atualizado o modelo padrão para `gemini-flash-latest` (com migração automática de chaves salvas com `gemini-2.5-*`), corrigindo o erro `gemini-2.5 is not available to new users`.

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
