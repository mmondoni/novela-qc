from __future__ import annotations

import base64
import json
import os
import re
import unicodedata
from typing import Dict, List, Optional

import requests

from models import (
    AIAudioIssue,
    AIAuditOutput,
    AISubtitleIssue,
    CancelController,
    RawSubtitle,
)


def _fold(s: str) -> str:
    nfkd = unicodedata.normalize("NFKD", s)
    return "".join(c for c in nfkd if not unicodedata.combining(c)).lower()


class ScriptParser:
    @staticmethod
    def load_script_by_episode(path: str) -> Dict[int, str]:
        full_text = ""
        ext = os.path.splitext(path)[1].lower()
        if ext == ".pdf":
            try:
                from pypdf import PdfReader

                reader = PdfReader(path)
                parts = []
                for page in reader.pages:
                    t = page.extract_text() or ""
                    parts.append(t)
                full_text = "\n".join(parts)
            except Exception:
                full_text = ""
        else:
            try:
                with open(path, "r", encoding="utf-8-sig", errors="replace") as f:
                    full_text = f.read()
            except Exception:
                full_text = ""

        if not full_text.strip():
            return {}

        rx = re.compile(r"(?im)^\s*EPIS[ÓO]DIO\s+0*(\d+)\b")
        matches = list(rx.finditer(full_text))
        if not matches:
            return {0: full_text}

        ep_map: Dict[int, str] = {}
        for i, m in enumerate(matches):
            ep_num = int(m.group(1))
            start = m.start()
            end = matches[i + 1].start() if i + 1 < len(matches) else len(full_text)
            chunk = full_text[start:end]
            if ep_num in ep_map:
                ep_map[ep_num] = ep_map[ep_num] + "\n" + chunk
            else:
                ep_map[ep_num] = chunk
        return ep_map

    @staticmethod
    def extract_episode_number(file_name: str) -> Optional[int]:
        m = re.search(r"(?i)(?:EP|E)0*(\d+)", file_name)
        return int(m.group(1)) if m else None


class OfflineScriptChecker:
    @staticmethod
    def compare(subtitles: List[RawSubtitle], episode_script: str) -> List[AISubtitleIssue]:
        low_script = _fold(episode_script)
        suspect_pairs = [
            ("bruna", "bruno"),
            ("junior", "julia"),
            ("julho", "julia"),
            ("tago", "tiago"),
            ("olavo", "vo"),
            ("luz", "luis"),
        ]
        issues: List[AISubtitleIssue] = []
        seen = set()
        for sub in subtitles:
            folded = _fold(sub.text)
            tokens = set(re.findall(r"[a-z0-9]+", folded))
            for wrong, expected in suspect_pairs:
                if wrong in tokens and wrong not in low_script and expected in low_script:
                    key = f"{sub.start}|{wrong}"
                    if key not in seen:
                        seen.add(key)
                        issues.append(
                            AISubtitleIssue(
                                tc=sub.start,
                                detail=f'"{sub.text}" — possível nome trocado ("{wrong}" não consta no roteiro; conferir se era "{expected}")',
                            )
                        )
        return issues


class GeminiAIAuditor:
    @staticmethod
    def fetch_available_models(api_key: str) -> List[str]:
        trimmed = api_key.strip()
        if not trimmed:
            return []
        url = f"https://generativelanguage.googleapis.com/v1beta/models?key={trimmed}"
        try:
            resp = requests.get(url, timeout=15)
            if resp.status_code != 200:
                return []
            data = resp.json()
            out: List[str] = []
            for m in data.get("models", []):
                name = m.get("name", "")
                methods = m.get("supportedGenerationMethods", [])
                if "generateContent" not in methods:
                    continue
                short = name.replace("models/", "")
                if (
                    short.startswith("gemini-")
                    and "embedding" not in short
                    and "image" not in short
                    and "tts" not in short
                ):
                    out.append(short)
            return out
        except Exception:
            return []

    @staticmethod
    def audit_episode(
        ep_file_name: str,
        audio_path: Optional[str],
        subtitles: List[RawSubtitle],
        episode_script: Optional[str],
        api_key: str,
        model: str,
        director_name: str,
        cancel_controller: Optional[CancelController] = None,
    ) -> AIAuditOutput:
        if cancel_controller and cancel_controller.is_cancelled:
            return AIAuditOutput(note="Cancelado")

        trimmed_key = api_key.strip()
        if not trimmed_key:
            if episode_script and episode_script.strip():
                offline_subs = OfflineScriptChecker.compare(subtitles, episode_script)
                return AIAuditOutput(
                    subtitle_issues=offline_subs,
                    note="Revisão offline (sem API Key)",
                )
            return AIAuditOutput()

        dir_label = director_name.strip() or "Diretor"
        subs_text = (
            "(nenhuma legenda extraída por OCR)"
            if not subtitles
            else "\n".join(f"[{s.start}-{s.end}] {s.text}" for s in subtitles)
        )

        prompt = (
            "Você é um revisor técnico sênior (QC) de novelas verticais em português (Brasil).\n"
            f"Episódio: {ep_file_name}\n\n"
            "Você está recebendo:\n"
            "1. O ÁUDIO completo deste episódio (se anexado).\n"
            "2. As LEGENDAS QUEIMADAS extraídas por OCR com timecode [MM:SS-MM:SS].\n"
        )
        if episode_script and episode_script.strip():
            clipped = episode_script[:12000]
            prompt += (
                "\n3. O ROTEIRO OFICIAL deste episódio:\n"
                f"--- ROTEIRO ---\n{clipped}\n--- FIM ROTEIRO ---\n"
            )

        prompt += f"""
--- LEGENDAS EXTRAÍDAS DO VÍDEO (OCR) ---
{subs_text}
--- FIM LEGENDAS ---

FAÇA UM PENTE-FINO RIGOROSO PROCURANDO APENAS ERROS REAIS:
1. **Voz do {dir_label} (diretor) / equipe vazando no áudio (CRÍTICO):**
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
{{
  "audioIssues": [
    {{"tc": "MM:SS", "severity": "CRÍTICO", "detail": "Voz do {dir_label} vazando falando \\"...\\""}}
  ],
  "subtitleIssues": [
    {{"tc": "MM:SS", "detail": "diz \\"X\\" / legenda: \\"Y\\""}}
  ]
}}
Se não houver erros em uma categoria, retorne array vazio [].
"""

        parts: list = [{"text": prompt}]
        if audio_path and os.path.isfile(audio_path):
            try:
                if os.path.getsize(audio_path) < 18_000_000:
                    with open(audio_path, "rb") as af:
                        b64 = base64.b64encode(af.read()).decode("ascii")
                    parts.append(
                        {
                            "inline_data": {
                                "mime_type": "audio/mp4",
                                "data": b64,
                            }
                        }
                    )
            except Exception:
                pass

        payload = {
            "contents": [{"parts": parts}],
            "generationConfig": {
                "temperature": 0.1,
                "responseMimeType": "application/json",
            },
        }
        endpoint = f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key={trimmed_key}"

        try:
            resp = requests.post(endpoint, json=payload, timeout=90)
        except Exception as exc:
            return AIAuditOutput(note=f"Erro IA: {exc}")

        if cancel_controller and cancel_controller.is_cancelled:
            return AIAuditOutput(note="Cancelado")

        if resp.status_code != 200:
            return AIAuditOutput(
                note=f"Erro API Gemini (HTTP {resp.status_code}): {resp.text[:140]}"
            )

        try:
            root = resp.json()
            raw_text = root["candidates"][0]["content"]["parts"][0]["text"]
            cleaned = raw_text.replace("```json", "").replace("```", "").strip()
            parsed = json.loads(cleaned)
        except Exception:
            return AIAuditOutput(note="Falha ao ler JSON da IA")

        audio_out: List[AIAudioIssue] = []
        for item in parsed.get("audioIssues", []) or []:
            det = str(item.get("detail", "")).strip()
            if det:
                audio_out.append(
                    AIAudioIssue(
                        tc=str(item.get("tc", "00:00")),
                        severity=str(item.get("severity", "CRÍTICO")),
                        detail=det,
                    )
                )

        sub_out: List[AISubtitleIssue] = []
        for item in parsed.get("subtitleIssues", []) or []:
            det = str(item.get("detail", "")).strip()
            if det:
                sub_out.append(
                    AISubtitleIssue(
                        tc=str(item.get("tc", "00:00")),
                        detail=det,
                    )
                )

        return AIAuditOutput(audio_issues=audio_out, subtitle_issues=sub_out, note=None)
