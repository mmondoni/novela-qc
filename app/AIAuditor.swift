import Foundation
import PDFKit

// MARK: - Thread-safe Cancellation Controller

final class CancelController: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCancelled = false
    private var activeTasks: [URLSessionTask] = []

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCancelled
    }

    func reset() {
        lock.lock()
        _isCancelled = false
        activeTasks.removeAll()
        lock.unlock()
    }

    func registerTask(_ task: URLSessionTask) {
        lock.lock()
        let already = _isCancelled
        if !already {
            activeTasks.append(task)
        }
        lock.unlock()
        if already {
            task.cancel()
        }
    }

    func unregisterTask(_ task: URLSessionTask) {
        lock.lock()
        activeTasks.removeAll { $0 === task }
        lock.unlock()
    }

    func cancelAll() {
        lock.lock()
        _isCancelled = true
        let tasks = activeTasks
        activeTasks.removeAll()
        lock.unlock()
        for t in tasks { t.cancel() }
    }
}

// MARK: - AI Audit Data Models

struct AIAudioIssue: Codable, Identifiable {
    let id = UUID()
    let tc: String
    let severity: String // "CRÍTICO" or "ATENÇÃO"
    let detail: String
    enum CodingKeys: String, CodingKey { case tc, severity, detail }
}

struct AISubtitleIssue: Codable, Identifiable {
    let id = UUID()
    let tc: String
    let detail: String
    enum CodingKeys: String, CodingKey { case tc, detail }
}

struct AIAuditOutput {
    let audioIssues: [AIAudioIssue]
    let subtitleIssues: [AISubtitleIssue]
    let note: String?
}

// MARK: - Script Parser (PDF or TXT split by Episode)

final class ScriptParser {
    static func loadScriptByEpisode(url: URL) -> [Int: String] {
        var fullText = ""
        if url.pathExtension.lowercased() == "pdf" {
            if let doc = PDFDocument(url: url), let str = doc.string {
                fullText = str
            }
        } else {
            fullText = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        guard !fullText.isEmpty else { return [:] }

        // Split by "EPISÓDIO XX" / "EPISODIO XX"
        let pattern = #"(?im)^\s*EPIS[ÓO]DIO\s+0*(\d+)\b"#
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return [0: fullText] }
        let ns = fullText as NSString
        let matches = rx.matches(in: fullText, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [0: fullText] }

        var map: [Int: String] = [:]
        for i in 0..<matches.count {
            let numStr = ns.substring(with: matches[i].range(at: 1))
            guard let epNum = Int(numStr) else { continue }
            let startLoc = matches[i].range.location
            let endLoc = (i + 1 < matches.count) ? matches[i + 1].range.location : ns.length
            let chunk = ns.substring(with: NSRange(location: startLoc, length: endLoc - startLoc))
            if let existing = map[epNum] {
                map[epNum] = existing + "\n" + chunk
            } else {
                map[epNum] = chunk
            }
        }
        return map
    }

    static func extractEpisodeNumber(from fileName: String) -> Int? {
        let pattern = #"(?i)(?:EP|E)0*(\d+)"#
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = fileName as NSString
        if let m = rx.firstMatch(in: fileName, range: NSRange(location: 0, length: ns.length)) {
            return Int(ns.substring(with: m.range(at: 1)))
        }
        return nil
    }
}

// MARK: - Offline Script x Subtitle Cross-Check (Contexto / Nomes, nunca ipsis literis)

final class OfflineScriptChecker {
    static func compare(subtitles: [RawSubtitle], episodeScript: String) -> [AISubtitleIssue] {
        // Sem áudio (modo offline), NÃO comparamos frase ipsis literis contra o roteiro,
        // pois atores adaptam falas em cena ("comprar pão" -> "comprar bolo").
        // Checamos apenas possíveis erros óbvios de nomes próprios/termos que não existem no roteiro.
        let lowScript = episodeScript.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
        let suspectPairs: [(wrong: String, expected: String)] = [
            ("bruna", "bruno"),
            ("junior", "julia"),
            ("júnior", "julia"),
            ("julho", "julia"),
            ("tago", "tiago"),
            ("olavo", "vo"),
            ("luz", "luis"),
            ("natalia", "natalia")
        ]

        var issues: [AISubtitleIssue] = []
        var seen = Set<String>()
        for sub in subtitles {
            let folded = sub.text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
            let tokens = Set(folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
            for pair in suspectPairs where pair.wrong != pair.expected {
                if tokens.contains(pair.wrong) && !lowScript.contains(pair.wrong) && lowScript.contains(pair.expected) {
                    let key = "\(sub.start)|\(pair.wrong)"
                    if !seen.contains(key) {
                        seen.insert(key)
                        issues.append(AISubtitleIssue(
                            tc: sub.start,
                            detail: "\"\(sub.text)\" — possível nome trocado (\"\(pair.wrong)\" não consta no roteiro; conferir se era \"\(pair.expected)\")"
                        ))
                    }
                }
            }
        }
        return issues
    }
}

// MARK: - Gemini REST API Auditor (Audio + Subtitles + Script)

final class GeminiAIAuditor {
    static func fetchAvailableModels(apiKey: String) -> [String] {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?key=\(trimmed)") else {
            return []
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        let sem = DispatchSemaphore(value: 0)
        var out: [String] = []
        URLSession.shared.dataTask(with: req) { data, _, _ in
            defer { sem.signal() }
            guard let data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = root["models"] as? [[String: Any]] else { return }
            for m in models {
                guard let name = m["name"] as? String,
                      let methods = m["supportedGenerationMethods"] as? [String],
                      methods.contains("generateContent") else { continue }
                let short = name.replacingOccurrences(of: "models/", with: "")
                if short.hasPrefix("gemini-") && !short.contains("embedding") && !short.contains("image") && !short.contains("tts") {
                    out.append(short)
                }
            }
        }.resume()
        sem.wait()
        return out
    }

    static func auditEpisode(
        epFileName: String,
        audioURL: URL?,
        subtitles: [RawSubtitle],
        episodeScript: String?,
        apiKey: String,
        model: String,
        directorName: String,
        cancelController: CancelController? = nil
    ) -> AIAuditOutput {
        if cancelController?.isCancelled == true {
            return AIAuditOutput(audioIssues: [], subtitleIssues: [], note: "Cancelado")
        }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            // Fallback to offline script comparison if script is available
            if let script = episodeScript, !script.isEmpty {
                let offlineSubs = OfflineScriptChecker.compare(subtitles: subtitles, episodeScript: script)
                return AIAuditOutput(audioIssues: [], subtitleIssues: offlineSubs, note: "Revisão offline (sem API Key)")
            }
            return AIAuditOutput(audioIssues: [], subtitleIssues: [], note: nil)
        }

        let dirLabel = directorName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Diretor" : directorName

        let subsText = subtitles.isEmpty
            ? "(nenhuma legenda extraída por OCR)"
            : subtitles.map { "[\($0.start)-\($0.end)] \($0.text)" }.joined(separator: "\n")

        var prompt = """
        Você é um revisor técnico sênior (QC) de novelas verticais em português (Brasil).
        Episódio: \(epFileName)

        Você está recebendo:
        1. O ÁUDIO completo deste episódio (se anexado).
        2. As LEGENDAS QUEIMADAS extraídas por OCR com timecode [MM:SS-MM:SS].
        """
        if let script = episodeScript, !script.isEmpty {
            let clipped = String(script.prefix(12000))
            prompt += "\n3. O ROTEIRO OFICIAL deste episódio:\n--- ROTEIRO ---\n\(clipped)\n--- FIM ROTEIRO ---\n"
        }

        prompt += """

        --- LEGENDAS EXTRAÍDAS DO VÍDEO (OCR) ---
        \(subsText)
        --- FIM LEGENDAS ---

        FAÇA UM PENTE-FINO RIGOROSO PROCURANDO APENAS ERROS REAIS:
        1. **Voz do \(dirLabel) (diretor) / equipe vazando no áudio (CRÍTICO):**
           - Comandos ou deixas de set ("ação", "corta", "vai", "boa", "ok", "celular", "pode ir", contagem, cochichos soprando fala).
           - Efeitos sonoros feitos com a boca pelo diretor (ex.: imitando toque de celular "turururu", "trim", "bzzz", batida na porta).
           - Voz-guia / deixa lida no set por baixo de ligação telefônica ou voice-over, ou voz masculina no lugar de personagem feminina.
           - **REGRA IMPORTANTE:** NÃO sinalize grunhidos, suspiros, respirações, choro, risadas ou reações vocais naturais dos atores em cena! Só sinalize quando for claramente voz de direção/equipe fora de cena ou voz-guia.
        2. **Legendas queimadas que NÃO batem com o ÁUDIO:**
           - **REGRA DE OURO (CRUCIAL):** A referência absoluta é SEMPRE o **ÁUDIO (o que o ator realmente falou em cena)**, NUNCA o roteiro *ipsis literis*!
           - Se o roteiro diz "vou comprar pão", mas em cena o ator falou "vou comprar bolo" e a legenda queimada diz "vou comprar bolo", **ESTÁ 100% CORRETO — NÃO SINALIZE COMO ERRO!**
           - Use o roteiro APENAS como guia de **contexto, sentido da cena e grafia correta dos nomes próprios** (ex.: Bruno, Natália, Júlia, Marina, José, Tiago, Marta, Teresa, Luís, Felipe, Paulo) para te ajudar a entender o que está sendo dito no áudio.
           - Só sinalize erro de legenda quando a legenda **NÃO bate com o que foi falado no áudio** (erro de transcrição automática, palavra sem sentido, sentido invertido como "Não te amo" quando falou "Também te amo", nome errado como "Bruna" quando falou "Bruno", fala audível importante sem legenda, ou legenda fantasma sem fala no áudio).
           - Ignore meros artefatos leves de OCR de 1 acento/letra quando a palavra obviamente está certa.

        Responda EXCLUSIVAMENTE em JSON válido neste formato exato (sem markdown):
        {
          "audioIssues": [
            {"tc": "MM:SS", "severity": "CRÍTICO", "detail": "Voz do \(dirLabel) vazando falando \\"...\\""}
          ],
          "subtitleIssues": [
            {"tc": "MM:SS", "detail": "diz \\"X\\" / legenda: \\"Y\\""}
          ]
        }
        Se não houver erros em uma categoria, retorne array vazio [].
        """

        var parts: [[String: Any]] = [["text": prompt]]

        if let aURL = audioURL, let audioData = try? Data(contentsOf: aURL), audioData.count < 18_000_000 {
            parts.append([
                "inline_data": [
                    "mime_type": "audio/mp4",
                    "data": audioData.base64EncodedString()
                ]
            ])
        }

        let payload: [String: Any] = [
            "contents": [["parts": parts]],
            "generationConfig": [
                "temperature": 0.1,
                "responseMimeType": "application/json"
            ]
        ]

        let endpoint = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(trimmedKey)"
        guard let url = URL(string: endpoint),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return AIAuditOutput(audioIssues: [], subtitleIssues: [], note: "Erro ao montar requisição IA")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        req.timeoutInterval = 90

        let sem = DispatchSemaphore(value: 0)
        var respData: Data?
        var respErr: Error?
        var statusCode = 0

        let task = URLSession.shared.dataTask(with: req) { data, resp, err in
            respData = data
            respErr = err
            statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }
        cancelController?.registerTask(task)
        task.resume()
        sem.wait()
        cancelController?.unregisterTask(task)

        if cancelController?.isCancelled == true {
            return AIAuditOutput(audioIssues: [], subtitleIssues: [], note: "Cancelado")
        }

        if let err = respErr {
            return AIAuditOutput(audioIssues: [], subtitleIssues: [], note: "Erro IA: \(err.localizedDescription)")
        }
        guard statusCode == 200, let data = respData else {
            let errBody = respData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return AIAuditOutput(audioIssues: [], subtitleIssues: [], note: "Erro API Gemini (HTTP \(statusCode)): \(errBody.prefix(140))")
        }

        // Extract text from candidates[0].content.parts[0].text
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let rParts = content["parts"] as? [[String: Any]],
              let rawText = rParts.first?["text"] as? String else {
            return AIAuditOutput(audioIssues: [], subtitleIssues: [], note: "Resposta inesperada da API Gemini")
        }

        // Clean possible markdown code fences
        let cleaned = rawText
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let jsonData = cleaned.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return AIAuditOutput(audioIssues: [], subtitleIssues: [], note: "Falha ao ler JSON da IA")
        }

        var audioOut: [AIAudioIssue] = []
        if let arr = parsed["audioIssues"] as? [[String: Any]] {
            for item in arr {
                let tc = (item["tc"] as? String) ?? "00:00"
                let sev = (item["severity"] as? String) ?? "CRÍTICO"
                let det = (item["detail"] as? String) ?? ""
                if !det.isEmpty { audioOut.append(AIAudioIssue(tc: tc, severity: sev, detail: det)) }
            }
        }

        var subOut: [AISubtitleIssue] = []
        if let arr = parsed["subtitleIssues"] as? [[String: Any]] {
            for item in arr {
                let tc = (item["tc"] as? String) ?? "00:00"
                let det = (item["detail"] as? String) ?? ""
                if !det.isEmpty { subOut.append(AISubtitleIssue(tc: tc, detail: det)) }
            }
        }

        return AIAuditOutput(audioIssues: audioOut, subtitleIssues: subOut, note: nil)
    }
}
