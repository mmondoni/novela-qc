# Changelog

Todas as mudanças notáveis deste projeto serão documentadas neste arquivo.

O formato é baseado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/), e este projeto segue [Versionamento Semântico](https://semver.org/lang/pt-BR/).

## [1.1.0] - 2026-11-26

### Adicionado
- Aplicativo nativo macOS Universal (`arm64` + `x86_64`, macOS 13.0+) em SwiftUI (`NovelaQCApp.swift`).
- Motor de QC de vídeo e legendas (`QCEngine.swift`) com detecção e análise automatizada de episódios.
- Auditor de IA (`AIAuditor.swift`) para cruzamento de legendas com roteiro via chave Gemini opcional.
- Gerador de relatórios de revisão (`ReportGenerator.swift`).
- Pipeline completo de empacotamento macOS (`build_universal.sh`, `make_dmg.sh`, `make_icon.swift`, `make_dmg_bg.swift`) gerando `NovelaQC-v1.1-Universal.dmg`.
- Utilitários CLI de suporte (`qc_video.swift`, `dump_subs.swift`, `verify_critical.swift`, `extract_audio.swift`, `txt_to_pdf.swift` e scripts Python de lote).
