# Novela QC

Aplicativo nativo para macOS (Universal: Apple Silicon + Intel, macOS 13.0+) para revisão técnica e controle de qualidade (QC) de episódios de novela vertical.

## Recursos

- **Análise técnica de vídeo e legendas** (`QCEngine.swift`): detecção automática de problemas de legendas, quadros críticos e conformidade de episódios em lote.
- **Auditoria com IA** (`AIAuditor.swift`): comparação inteligente entre legendas extraídas e o roteiro do episódio (suporte opcional à chave da API Gemini).
- **Relatórios prontos para revisão** (`ReportGenerator.swift`): geração de relatórios claros com timestamps e apontamentos por episódio.
- **App macOS Universal** (`NovelaQCApp.swift`): interface nativa em SwiftUI, distribuída em `.dmg` pronto para instalar em `/Applications`.
- **Utilitários CLI auxiliares**: scripts em Swift e Python para extração de áudio, dump de legendas, verificação crítica e geração de PDF.

## Download

Baixe o instalador `.dmg` mais recente na aba **[Releases](../../releases)** deste repositório.

## Build local (macOS)

Requer Xcode Command Line Tools (`swiftc`, `lipo`, `hdiutil`).

```bash
./build_universal.sh
./make_dmg.sh
```

Isso gera `NovelaQC.app` (binário Universal `arm64` + `x86_64`) e o instalador `NovelaQC-vX.Y-Universal.dmg`.

## Histórico de versões

Veja todas as alterações em [CHANGELOG.md](./CHANGELOG.md).
