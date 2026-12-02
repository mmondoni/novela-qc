from __future__ import annotations

import json
import math
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from dataclasses import dataclass
from typing import Callable, List, Optional, Tuple

import numpy as np
from PIL import Image, ImageDraw, ImageFont

from ai_auditor import GeminiAIAuditor, ScriptParser
from models import (
    CancelController,
    ColorIssue,
    EpisodeQCResult,
    FlashIssue,
    QCOptions,
    RawSubtitle,
    SubtitleTypoIssue,
    TimeIntervalIssue,
    format_tc,
)

# ---------------------------------------------------------------------------
# Bundled FFmpeg / FFprobe resolution
# ---------------------------------------------------------------------------

def _app_base_dir() -> str:
    if getattr(sys, "frozen", False):
        return os.path.dirname(sys.executable)
    return os.path.dirname(os.path.abspath(__file__))


def find_binary(name: str) -> str:
    exe = f"{name}.exe" if os.name == "nt" else name
    meipass = getattr(sys, "_MEIPASS", None)
    base = _app_base_dir()
    candidates = []
    if meipass:
        candidates.extend([
            os.path.join(meipass, "bin", exe),
            os.path.join(meipass, exe),
        ])
    candidates.extend([
        os.path.join(base, "bin", exe),
        os.path.join(base, "_internal", "bin", exe),
        os.path.join(base, exe),
    ])
    for c in candidates:
        if os.path.isfile(c):
            return c
    found = shutil.which(name)
    return found or exe


def _popen_hidden(cmd: List[str], **kwargs) -> subprocess.Popen:
    if os.name == "nt":
        si = subprocess.STARTUPINFO()
        si.dwFlags |= subprocess.STARTF_USESHOWWINDOW
        kwargs["startupinfo"] = si
        kwargs["creationflags"] = subprocess.CREATE_NO_WINDOW
    return subprocess.Popen(cmd, **kwargs)


# ---------------------------------------------------------------------------
# Lazy singleton RapidOCR engine (thread-safe)
# ---------------------------------------------------------------------------

_ocr_lock = threading.Lock()
_ocr_engine = None


def _get_ocr():
    global _ocr_engine
    if _ocr_engine is not None:
        return _ocr_engine
    with _ocr_lock:
        if _ocr_engine is None:
            try:
                from rapidocr_onnxruntime import RapidOCR

                _ocr_engine = RapidOCR()
            except Exception:
                _ocr_engine = False
    return _ocr_engine


# ---------------------------------------------------------------------------
# Helpers & Data structures
# ---------------------------------------------------------------------------

@dataclass
class _FrameStats:
    index: int
    pts: float
    mean_y: float
    y02: float
    y95: float
    y98: float
    dark_ratio: float
    yellow_green_ratio: float
    red_offline_ratio: float
    horiz_smoothness: float
    mean_sat: float
    diff_prev: float


@dataclass
class _AudioWindow:
    start: float
    end: float
    rms_db: float
    voice_db: float


@dataclass
class _SubtitleEntry:
    start: float
    end: float
    text: str


def _normalize_text(s: str) -> str:
    return "".join(c for c in s.lower() if c.isalnum())


def _is_media_pending_boilerplate(line: str) -> bool:
    low = line.lower()
    patterns = [
        "media pending", "medios pendientes", "midia pendente", "mídia pendente",
        "supporto in attesa", "ausstehende medien", "tehende medien",
        "média en attente", "media en attente", "ожидание", "оидание",
        "медиаданных", "media offline", "mídia offline", "midia offline",
        "medios sin conexión", "待定媒体", "メディアを処理", "미디어 보류",
    ]
    if any(p in low for p in patterns):
        return True
    for ch in line:
        v = ord(ch)
        if (
            (0x0400 <= v <= 0x04FF)
            or (0x3040 <= v <= 0x30FF)
            or (0x4E00 <= v <= 0x9FFF)
            or (0xAC00 <= v <= 0xD7AF)
        ):
            return True
    return False


def _scan_subtitle_typos(subs: List[_SubtitleEntry], fps: float) -> List[SubtitleTypoIssue]:
    rules = [
        (r"\bbem vind[oa]s?\b", "falta hífen: bem-vindo(a/s)", re.IGNORECASE),
        (r"\bpor favor t[aá]\b", "falta vírgula: por favor, tá", re.IGNORECASE),
        (r"\bvoce\b", 'conferir acento em "você"', 0),
        (r"\bnao\b", 'conferir til em "não"', 0),
        (r"\bta\b", 'conferir acento em "tá"', 0),
        (r"\bja\b", 'conferir acento em "já"', 0),
        (r"\bso\b", 'conferir acento em "só"', 0),
        (r"\bconcerteza\b|\bcomcerteza\b", 'corrigir para "com certeza"', re.IGNORECASE),
        (r"(?<!\.)\.\.(?!\.)", "dois pontos seguidos (..)", 0),
        (r",,", "vírgula duplicada", 0),
        (r"[a-zà-ú]{2}[A-ZÀ-Ú]", "maiúscula no meio da palavra", 0),
    ]
    compiled = [(re.compile(p, fl), note) for p, note, fl in rules]
    out: List[SubtitleTypoIssue] = []
    seen = set()
    for sub in subs:
        for rx, note in compiled:
            if rx.search(sub.text):
                key = f"{_normalize_text(sub.text)}|{note}"
                if key not in seen:
                    seen.add(key)
                    out.append(SubtitleTypoIssue(tc=format_tc(sub.start, fps), text=sub.text, note=note))
                break
    return out


# ---------------------------------------------------------------------------
# Biquad Bandpass (300Hz - 3000Hz) matching Mac QCEngine
# ---------------------------------------------------------------------------

def _biquad_coeffs(kind: str, freq: float, sr: float, q: float = 0.707):
    w0 = 2.0 * math.pi * freq / sr
    cosw = math.cos(w0)
    alpha = math.sin(w0) / (2.0 * q)
    a0 = 1.0 + alpha
    if kind == "highpass":
        b0 = ((1.0 + cosw) / 2.0) / a0
        b1 = (-(1.0 + cosw)) / a0
        b2 = ((1.0 + cosw) / 2.0) / a0
    else:
        b0 = ((1.0 - cosw) / 2.0) / a0
        b1 = (1.0 - cosw) / a0
        b2 = ((1.0 - cosw) / 2.0) / a0
    a1 = (-2.0 * cosw) / a0
    a2 = (1.0 - alpha) / a0
    return b0, b1, b2, a1, a2


def _apply_bandpass_fft(samples: np.ndarray, sr: float = 16000.0) -> np.ndarray:
    """Fast FFT bandpass 300-3000 Hz (equivalent voice energy window to biquad)."""
    if samples.size == 0:
        return samples
    spec = np.fft.rfft(samples)
    freqs = np.fft.rfftfreq(samples.size, d=1.0 / sr)
    mask = (freqs >= 300.0) & (freqs <= 3000.0)
    spec[~mask] = 0
    return np.fft.irfft(spec, n=samples.size)


# ---------------------------------------------------------------------------
# Probe metadata via ffprobe
# ---------------------------------------------------------------------------

def probe_video(path: str) -> Tuple[int, int, float, float]:
    ffprobe = find_binary("ffprobe")
    cmd = [
        ffprobe, "-v", "error",
        "-select_streams", "v:0",
        "-show_entries", "stream=width,height,r_frame_rate,avg_frame_rate,duration:format=duration",
        "-of", "json",
        path,
    ]
    proc = _popen_hidden(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    out, _ = proc.communicate()
    data = json.loads(out.decode("utf-8", errors="replace") or "{}")
    streams = data.get("streams", [])
    if not streams:
        raise RuntimeError(f"Sem faixa de vídeo em {os.path.basename(path)}")
    st = streams[0]
    w = int(st.get("width", 1080))
    h = int(st.get("height", 1920))
    fps_str = st.get("avg_frame_rate") or st.get("r_frame_rate") or "30/1"
    try:
        num, den = fps_str.split("/")
        fps = float(num) / max(1.0, float(den))
    except Exception:
        fps = 29.97
    if fps <= 0 or fps > 240:
        fps = 29.97
    dur_raw = st.get("duration") or data.get("format", {}).get("duration") or "0"
    duration = float(dur_raw)
    return w, h, fps, duration


def extract_thumbnail(video_path: str, out_jpg: str, at_sec: float = 1.0) -> bool:
    ffmpeg = find_binary("ffmpeg")
    cmd = [
        ffmpeg, "-y", "-v", "error",
        "-ss", f"{max(0.0, at_sec):.2f}",
        "-i", video_path,
        "-frames:v", "1",
        "-vf", "scale=120:-2",
        "-q:v", "4",
        out_jpg,
    ]
    proc = _popen_hidden(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    proc.wait()
    return os.path.isfile(out_jpg)


# ---------------------------------------------------------------------------
# Core QC Engine
# ---------------------------------------------------------------------------

class QCEngine:
    @staticmethod
    def analyze_episode(
        video_path: str,
        output_dir: str,
        options: QCOptions,
        cancel_controller: Optional[CancelController] = None,
        progress_cb: Optional[Callable[[str, float], None]] = None,
    ) -> EpisodeQCResult:
        if cancel_controller and cancel_controller.is_cancelled:
            raise InterruptedError("Cancelado")

        def _emit(stage: str, frac: float) -> None:
            if progress_cb is not None:
                try:
                    progress_cb(stage, max(0.0, min(1.0, frac)))
                except Exception:
                    pass

        t0 = time.time()
        os.makedirs(output_dir, exist_ok=True)
        _emit("Lendo metadados...", 0.03)
        orig_w, orig_h, fps, duration = probe_video(video_path)
        est_frames = max(1, int(round(duration * fps)))

        # 1. Frame-by-frame video analysis
        _emit("Analisando vídeo frame a frame (0%)...", 0.06)
        frames = QCEngine._analyze_video_frames(
            video_path, orig_w, orig_h, fps, cancel_controller,
            est_frames=est_frames,
            on_frame=lambda idx: _emit(
                f"Analisando vídeo ({min(99, int(idx * 100 / est_frames))}%)...",
                0.06 + 0.44 * min(1.0, idx / est_frames),
            ),
        )
        if cancel_controller and cancel_controller.is_cancelled:
            raise InterruptedError("Cancelado")

        # 2. Sequential OCR for subtitles + Media Pending text confirmation
        _emit("Extraindo legendas (OCR)...", 0.52)
        est_samples = max(1, int(duration / 0.65))
        subs, mp_ocr_times = QCEngine._run_sequential_ocr(
            video_path, orig_w, orig_h, 0.65, cancel_controller,
            on_sample=lambda s_idx: _emit(
                f"OCR de legendas ({min(99, int(s_idx * 100 / est_samples))}%)...",
                0.52 + 0.22 * min(1.0, s_idx / est_samples),
            ),
        )
        if cancel_controller and cancel_controller.is_cancelled:
            raise InterruptedError("Cancelado")

        # 3. Audio analysis
        _emit("Analisando áudio e silêncios...", 0.76)
        audio_windows = QCEngine._analyze_audio(video_path, cancel_controller)
        if cancel_controller and cancel_controller.is_cancelled:
            raise InterruptedError("Cancelado")

        # 4. Media Pending / Media Offline
        mp_intervals: List[TimeIntervalIssue] = []
        cur_mp_start: Optional[int] = None
        cur_mp_kind = ""
        for f in frames:
            near_ocr = any(abs(t - f.pts) <= 1.0 for t in mp_ocr_times)
            is_yellow = f.yellow_green_ratio > 0.72 and (near_ocr or f.horiz_smoothness < 4.5)
            is_red = f.red_offline_ratio > 0.80 and f.horiz_smoothness < 4.0
            kind = "Media Pending" if is_yellow else ("Media Offline" if is_red else "")
            if kind:
                if cur_mp_start is None:
                    cur_mp_start = f.index
                    cur_mp_kind = kind
            elif cur_mp_start is not None:
                n_f = f.index - cur_mp_start
                if n_f >= 2:
                    mp_intervals.append(
                        TimeIntervalIssue(
                            kind=cur_mp_kind,
                            start=format_tc(frames[cur_mp_start].pts, fps),
                            end=format_tc(frames[f.index - 1].pts, fps),
                            seconds=n_f / fps,
                            detail=f"{cur_mp_kind} no vídeo ({n_f} frames)",
                        )
                    )
                cur_mp_start = None
        if cur_mp_start is not None and frames:
            n_f = frames[-1].index - cur_mp_start + 1
            if n_f >= 2:
                mp_intervals.append(
                    TimeIntervalIssue(
                        kind=cur_mp_kind,
                        start=format_tc(frames[cur_mp_start].pts, fps),
                        end=format_tc(frames[-1].pts, fps),
                        seconds=n_f / fps,
                        detail=f"{cur_mp_kind} no vídeo ({n_f} frames)",
                    )
                )

        # 5. Black frames
        black_intervals: List[TimeIntervalIssue] = []
        cur_blk: Optional[int] = None
        for f in frames:
            is_black = f.y95 < 16.0 and f.mean_y < 6.0 and f.dark_ratio > 0.985
            if is_black:
                if cur_blk is None:
                    cur_blk = f.index
            elif cur_blk is not None:
                n_f = f.index - cur_blk
                black_intervals.append(
                    TimeIntervalIssue(
                        kind="Black",
                        start=format_tc(frames[cur_blk].pts, fps),
                        end=format_tc(frames[f.index - 1].pts, fps),
                        seconds=n_f / fps,
                        detail=f"Black no export ({n_f} frames)",
                    )
                )
                cur_blk = None
        if cur_blk is not None and frames:
            n_f = frames[-1].index - cur_blk + 1
            black_intervals.append(
                TimeIntervalIssue(
                    kind="Black",
                    start=format_tc(frames[cur_blk].pts, fps),
                    end=format_tc(frames[-1].pts, fps),
                    seconds=n_f / fps,
                    detail=f"Black no export ({n_f} frames)",
                )
            )

        # 6. Scene cuts & Flash frames
        cuts: List[int] = [0]
        for i in range(1, len(frames)):
            d = frames[i].diff_prev
            lo = max(1, i - 5)
            hi = min(len(frames) - 1, i + 5)
            neighbors = sorted(frames[j].diff_prev for j in range(lo, hi + 1) if j != i)
            med = neighbors[len(neighbors) // 2] if neighbors else 0.0
            if d > 22.0 and d > max(med * 3.4, med + 13.0):
                cuts.append(i)

        flash_suspects: List[FlashIssue] = []
        for k in range(1, len(cuts)):
            gap = cuts[k] - cuts[k - 1]
            if 1 <= gap <= 3:
                f_idx = cuts[k - 1]
                lo = max(0, f_idx - 2)
                hi = min(len(frames) - 1, f_idx + gap + 2)
                max_local_y = max((frames[j].mean_y for j in range(lo, hi + 1)), default=0.0)
                if max_local_y > 205.0:
                    continue
                flash_suspects.append(
                    FlashIssue(
                        tc=format_tc(frames[f_idx].pts, fps),
                        frame=f_idx,
                        reason=f"flash frame ({gap}f)",
                    )
                )

        # 7. Shots & Color / Log analysis
        shots = []
        for k, s_f in enumerate(cuts):
            e_f = (cuts[k + 1] - 1) if k + 1 < len(cuts) else (len(frames) - 1)
            if e_f < s_f or not frames:
                continue
            sl = frames[s_f : e_f + 1]
            n = float(len(sl))
            m_y = sum(x.mean_y for x in sl) / n
            m_y02 = sum(x.y02 for x in sl) / n
            m_y98 = sum(x.y98 for x in sl) / n
            m_sat = sum(x.mean_sat for x in sl) / n
            mp_r = sum(max(x.yellow_green_ratio, x.red_offline_ratio) for x in sl) / n
            shots.append(
                {
                    "id": len(shots) + 1,
                    "sF": s_f,
                    "eF": e_f,
                    "startPts": frames[s_f].pts,
                    "endPts": frames[e_f].pts,
                    "midPts": frames[(s_f + e_f) // 2].pts,
                    "meanY": m_y,
                    "y02": m_y02,
                    "contrast": m_y98 - m_y02,
                    "meanSat": m_sat,
                    "isBlack": m_y < 8.0,
                    "isMP": mp_r > 0.68,
                }
            )

        real_shots = [sh for sh in shots if not sh["isBlack"] and not sh["isMP"] and sh["meanY"] < 200.0 and (sh["eF"] - sh["sF"]) >= 10]
        sorted_c = sorted(sh["contrast"] for sh in real_shots)
        sorted_s = sorted(sh["meanSat"] for sh in real_shots)
        med_c = sorted_c[len(sorted_c) // 2] if sorted_c else 180.0
        med_s = sorted_s[len(sorted_s) // 2] if sorted_s else 0.30

        color_suspects: List[ColorIssue] = []
        for sh in real_shots:
            is_flat_log = sh["y02"] > 30.0 and sh["contrast"] < 135.0 and sh["meanSat"] < 0.16
            is_strong_outlier = sh["contrast"] < med_c * 0.58 and sh["y02"] > 28.0 and sh["meanSat"] < med_s * 0.65
            if is_flat_log or is_strong_outlier:
                color_suspects.append(
                    ColorIssue(
                        shot=sh["id"],
                        start=format_tc(sh["startPts"], fps),
                        end=format_tc(sh["endPts"], fps),
                        y02=sh["y02"],
                        contrast=sh["contrast"],
                        sat=sh["meanSat"],
                    )
                )

        # 8. Silences
        silences: List[TimeIntervalIssue] = []
        cur_sil_start: Optional[float] = None
        sil_db_sum = 0.0
        sil_cnt = 0
        for w in audio_windows:
            if w.rms_db < -52.0:
                if cur_sil_start is None:
                    cur_sil_start = w.start
                    sil_db_sum = 0.0
                    sil_cnt = 0
                sil_db_sum += w.rms_db
                sil_cnt += 1
            elif cur_sil_start is not None:
                dur_s = w.start - cur_sil_start
                is_end_tail = (duration - w.start) < 1.0
                if (not is_end_tail and dur_s >= 0.5 and cur_sil_start > 0.2) or (is_end_tail and dur_s >= 1.0):
                    avg_db = sil_db_sum / max(1, sil_cnt)
                    silences.append(
                        TimeIntervalIssue(
                            kind="Silêncio final" if is_end_tail else "Sem som",
                            start=format_tc(cur_sil_start, fps),
                            end=format_tc(w.start, fps),
                            seconds=dur_s,
                            detail=f"{dur_s:.1f}s de silêncio ({avg_db:.1f} dB)",
                        )
                    )
                cur_sil_start = None
        if cur_sil_start is not None and audio_windows:
            dur_s = audio_windows[-1].end - cur_sil_start
            if dur_s >= 1.0:
                avg_db = sil_db_sum / max(1, sil_cnt)
                silences.append(
                    TimeIntervalIssue(
                        kind="Silêncio final",
                        start=format_tc(cur_sil_start, fps),
                        end=format_tc(audio_windows[-1].end, fps),
                        seconds=dur_s,
                        detail=f"{dur_s:.1f}s de silêncio no final ({avg_db:.1f} dB)",
                    )
                )

        # 9. Missing dialogue
        missing_dialogue: List[TimeIntervalIssue] = []
        for sub in subs:
            dur_s = sub.end - sub.start
            if dur_s < 1.0:
                continue
            wins = [w for w in audio_windows if w.end > sub.start and w.start < sub.end]
            if not wins:
                continue
            max_v = max(w.voice_db for w in wins)
            if max_v < -45.0:
                missing_dialogue.append(
                    TimeIntervalIssue(
                        kind="Sem diálogo",
                        start=format_tc(sub.start, fps),
                        end=format_tc(sub.end, fps),
                        seconds=dur_s,
                        detail=f'Possível falta de diálogo (voz {max_v:.0f} dB): "{sub.text}"',
                    )
                )

        # 10. Subtitle typos
        subtitle_typos = _scan_subtitle_typos(subs, fps)

        # 11. Contact sheets
        shots_color_path: Optional[str] = None
        suspects_path: Optional[str] = None
        if options.export_contact_sheets:
            _emit("Gerando contact sheets...", 0.82)
            shot_items = []
            for sh in [s for s in shots if not s["isBlack"] and (s["eF"] - s["sF"]) >= 5][:60]:
                tag = "MP" if sh["isMP"] else f"S{sh['id']:02d}"
                shot_items.append((sh["midPts"], f"{tag} {format_tc(sh['startPts'], fps)} c{sh['contrast']:.0f}"))
            if shot_items:
                out_u = os.path.join(output_dir, "shots_color.jpg")
                if QCEngine._build_contact_sheet(video_path, shot_items, out_u, 160, 284, 6, cancel_controller):
                    shots_color_path = out_u

            susp_items = []
            for mp in mp_intervals[:6]:
                f_hit = next((f for f in frames if format_tc(f.pts, fps) == mp.start), None)
                if f_hit:
                    susp_items.append((f_hit.pts, f"MP {mp.start}"))
            for fl in flash_suspects[:6]:
                for off in (-1, 0, 1):
                    idx = min(len(frames) - 1, max(0, fl.frame + off))
                    susp_items.append((frames[idx].pts, f"FLSH f{idx} {format_tc(frames[idx].pts, fps)}"))
            for cs in color_suspects[:6]:
                sh_hit = next((s for s in shots if s["id"] == cs.shot), None)
                if sh_hit:
                    susp_items.append((sh_hit["midPts"], f"COR S{cs.shot} {cs.start}"))
            if susp_items:
                out_u = os.path.join(output_dir, "suspects.jpg")
                if QCEngine._build_contact_sheet(video_path, susp_items, out_u, 180, 320, 6, cancel_controller):
                    suspects_path = out_u

        # 12. Export audio.m4a
        audio_out_path: Optional[str] = None
        needs_ai = bool(options.gemini_api_key.strip())
        if options.export_audio or needs_ai:
            _emit("Exportando áudio...", 0.88)
            aud_u = os.path.join(output_dir, "audio.m4a")
            if QCEngine._export_audio_m4a(video_path, aud_u, cancel_controller):
                audio_out_path = aud_u

        # 13. Raw subtitles + AI / Script Audit
        raw_subs = [
            RawSubtitle(
                start=f"{int(s.start) // 60:02d}:{int(s.start) % 60:02d}",
                end=f"{int(s.end) // 60:02d}:{int(s.end) % 60:02d}",
                text=s.text,
            )
            for s in subs
        ]

        ep_script: Optional[str] = None
        if options.script_by_episode:
            ep_num = ScriptParser.extract_episode_number(os.path.basename(video_path))
            if ep_num is not None and ep_num in options.script_by_episode:
                ep_script = options.script_by_episode[ep_num]
            elif 0 in options.script_by_episode:
                ep_script = options.script_by_episode[0]

        if needs_ai:
            _emit("Auditando áudio + legendas com Gemini AI...", 0.92)
        ai_out = GeminiAIAuditor.audit_episode(
            ep_file_name=os.path.basename(video_path),
            audio_path=audio_out_path,
            subtitles=raw_subs,
            episode_script=ep_script,
            api_key=options.gemini_api_key,
            model=options.gemini_model,
            director_name=options.director_name,
            cancel_controller=cancel_controller,
        )
        if cancel_controller and cancel_controller.is_cancelled:
            raise InterruptedError("Cancelado")

        if not options.export_audio and audio_out_path:
            try:
                os.remove(audio_out_path)
            except Exception:
                pass
            audio_out_path = None

        res = EpisodeQCResult(
            file_name=os.path.basename(video_path),
            file_path=video_path,
            width=orig_w,
            height=orig_h,
            fps=fps,
            duration=duration,
            total_frames=len(frames),
            elapsed=time.time() - t0,
            media_pending=mp_intervals,
            black_frames=black_intervals,
            flash_frames=flash_suspects,
            silences=silences,
            color_suspects=color_suspects,
            missing_dialogue=missing_dialogue,
            subtitle_typos=subtitle_typos,
            raw_subtitles=raw_subs,
            ai_audio_issues=ai_out.audio_issues,
            ai_subtitle_issues=ai_out.subtitle_issues,
            ai_note=ai_out.note,
            suspects_image_path=suspects_path,
            shots_color_image_path=shots_color_path,
            audio_path=audio_out_path,
        )

        try:
            with open(os.path.join(output_dir, "report.json"), "w", encoding="utf-8") as jf:
                json.dump(res.to_dict(), jf, ensure_ascii=False, indent=2)
        except Exception:
            pass

        return res

    # -----------------------------------------------------------------------
    # Internal Passes
    # -----------------------------------------------------------------------

    @staticmethod
    def _analyze_video_frames(
        video_path: str,
        orig_w: int,
        orig_h: int,
        fps: float,
        cancel_controller: Optional[CancelController],
        est_frames: int = 1,
        on_frame: Optional[Callable[[int], None]] = None,
    ) -> List[_FrameStats]:
        scale = 180.0 / max(1, min(orig_w, orig_h))
        dst_w = max(16, (int(round(orig_w * scale)) // 2) * 2)
        dst_h = max(16, (int(round(orig_h * scale)) // 2) * 2)
        frame_bytes = dst_w * dst_h * 3

        ffmpeg = find_binary("ffmpeg")
        cmd = [
            ffmpeg, "-v", "error",
            "-i", video_path,
            "-vf", f"scale={dst_w}:{dst_h}",
            "-f", "rawvideo", "-pix_fmt", "rgb24",
            "pipe:1",
        ]
        proc = _popen_hidden(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if cancel_controller:
            cancel_controller.register_proc(proc)

        frames: List[_FrameStats] = []
        prev_y: Optional[np.ndarray] = None
        idx = 0
        try:
            assert proc.stdout is not None
            while True:
                if cancel_controller and cancel_controller.is_cancelled:
                    proc.terminate()
                    break
                buf = proc.stdout.read(frame_bytes)
                if len(buf) < frame_bytes:
                    break
                arr = np.frombuffer(buf, dtype=np.uint8).reshape((dst_h, dst_w, 3)).astype(np.float32)
                r, g, b = arr[:, :, 0], arr[:, :, 1], arr[:, :, 2]
                y = 0.299 * r + 0.587 * g + 0.114 * b

                mean_y = float(y.mean())
                y02, y95, y98 = [float(v) for v in np.percentile(y, [2, 95, 98])]
                dark_ratio = float((y < 16.0).mean())

                # Premiere Media Pending (yellow/olive) & Media Offline (red)
                yg_mask = (r > 130) & (g > 115) & (b < 85) & (np.abs(r - g) < 55)
                red_mask = (r > 130) & (g < 60) & (b < 60)
                yg_ratio = float(yg_mask.mean())
                red_ratio = float(red_mask.mean())

                # Horizontal smoothness (low on flat Media Pending/Offline slates)
                h_smooth = float(np.abs(y[:, 1:] - y[:, :-1]).mean())

                # Saturation
                mx = np.maximum(np.maximum(r, g), b)
                mn = np.minimum(np.minimum(r, g), b)
                sat = np.where(mx > 1.0, (mx - mn) / mx, 0.0)
                mean_sat = float(sat.mean())

                if prev_y is not None:
                    diff_prev = float(np.abs(y - prev_y).mean())
                else:
                    diff_prev = 0.0
                prev_y = y

                frames.append(
                    _FrameStats(
                        index=idx,
                        pts=idx / fps,
                        mean_y=mean_y,
                        y02=y02,
                        y95=y95,
                        y98=y98,
                        dark_ratio=dark_ratio,
                        yellow_green_ratio=yg_ratio,
                        red_offline_ratio=red_ratio,
                        horiz_smoothness=h_smooth,
                        mean_sat=mean_sat,
                        diff_prev=diff_prev,
                    )
                )
                idx += 1
                if on_frame is not None and idx % 30 == 0:
                    on_frame(idx)
        finally:
            if cancel_controller:
                cancel_controller.unregister_proc(proc)
            try:
                proc.wait(timeout=5)
            except Exception:
                proc.kill()
        return frames

    @staticmethod
    def _run_sequential_ocr(
        video_path: str,
        orig_w: int,
        orig_h: int,
        interval: float,
        cancel_controller: Optional[CancelController],
        on_sample: Optional[Callable[[int], None]] = None,
    ) -> Tuple[List[_SubtitleEntry], List[float]]:
        ocr = _get_ocr()
        if not ocr:
            return [], []

        # Crop bottom subtitle region (y: 52%..95%) at ~720px width for fast accurate OCR
        crop_y = int(orig_h * 0.52)
        crop_h = max(32, int(orig_h * 0.43))
        out_w = min(orig_w, 720)
        out_h = max(32, (int(round(crop_h * (out_w / max(1, orig_w)))) // 2) * 2)
        frame_bytes = out_w * out_h * 3

        ffmpeg = find_binary("ffmpeg")
        cmd = [
            ffmpeg, "-v", "error",
            "-i", video_path,
            "-vf", f"fps=1/{interval:.3f},crop={orig_w}:{crop_h}:0:{crop_y},scale={out_w}:{out_h}",
            "-f", "rawvideo", "-pix_fmt", "rgb24",
            "pipe:1",
        ]
        proc = _popen_hidden(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if cancel_controller:
            cancel_controller.register_proc(proc)

        entries: List[_SubtitleEntry] = []
        mp_ocr_times: List[float] = []
        sample_idx = 0

        try:
            assert proc.stdout is not None
            while True:
                if cancel_controller and cancel_controller.is_cancelled:
                    proc.terminate()
                    break
                buf = proc.stdout.read(frame_bytes)
                if len(buf) < frame_bytes:
                    break
                t = sample_idx * interval
                sample_idx += 1
                if on_sample is not None and sample_idx % 4 == 0:
                    on_sample(sample_idx)
                img = np.frombuffer(buf, dtype=np.uint8).reshape((out_h, out_w, 3))
                result, _ = ocr(img)
                if not result:
                    continue
                lines: List[str] = []
                for item in result:
                    if len(item) >= 3:
                        txt = str(item[1]).strip()
                        conf = float(item[2])
                        if conf < 0.55 or len(txt) < 2:
                            continue
                        if _is_media_pending_boilerplate(txt):
                            mp_ocr_times.append(t)
                            continue
                        lines.append(txt)
                joined = " ".join(lines).strip()
                if not joined:
                    continue
                norm = _normalize_text(joined)
                if entries and _normalize_text(entries[-1].text) == norm and (t - entries[-1].end) <= interval * 2.2:
                    entries[-1].end = t + interval
                else:
                    entries.append(_SubtitleEntry(start=t, end=t + interval, text=joined))
        finally:
            if cancel_controller:
                cancel_controller.unregister_proc(proc)
            try:
                proc.wait(timeout=5)
            except Exception:
                proc.kill()
        return entries, mp_ocr_times

    @staticmethod
    def _analyze_audio(video_path: str, cancel_controller: Optional[CancelController]) -> List[_AudioWindow]:
        sr = 16000
        ffmpeg = find_binary("ffmpeg")
        cmd = [
            ffmpeg, "-v", "error",
            "-i", video_path,
            "-vn", "-ac", "1", "-ar", str(sr),
            "-f", "f32le", "pipe:1",
        ]
        proc = _popen_hidden(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if cancel_controller:
            cancel_controller.register_proc(proc)
        try:
            raw, _ = proc.communicate()
        finally:
            if cancel_controller:
                cancel_controller.unregister_proc(proc)
        if not raw:
            return []

        samples = np.frombuffer(raw, dtype=np.float32).astype(np.float64)
        voice = _apply_bandpass_fft(samples, sr)

        win_len = sr // 2  # 0.5s windows
        windows: List[_AudioWindow] = []
        for i in range(0, len(samples), win_len):
            seg = samples[i : i + win_len]
            vseg = voice[i : i + win_len]
            if seg.size < win_len // 4:
                break
            rms = float(np.sqrt(np.mean(seg * seg)))
            vrms = float(np.sqrt(np.mean(vseg * vseg)))
            rms_db = 20.0 * math.log10(rms) if rms > 1e-6 else -120.0
            voice_db = 20.0 * math.log10(vrms) if vrms > 1e-6 else -120.0
            windows.append(
                _AudioWindow(
                    start=i / sr,
                    end=(i + seg.size) / sr,
                    rms_db=rms_db,
                    voice_db=voice_db,
                )
            )
        return windows

    @staticmethod
    def _export_audio_m4a(video_path: str, out_m4a: str, cancel_controller: Optional[CancelController]) -> bool:
        ffmpeg = find_binary("ffmpeg")
        cmd = [
            ffmpeg, "-y", "-v", "error",
            "-i", video_path,
            "-vn", "-c:a", "aac", "-b:a", "64k", "-ac", "1",
            out_m4a,
        ]
        proc = _popen_hidden(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if cancel_controller:
            cancel_controller.register_proc(proc)
        try:
            proc.wait()
        finally:
            if cancel_controller:
                cancel_controller.unregister_proc(proc)
        return os.path.isfile(out_m4a)

    @staticmethod
    def _build_contact_sheet(
        video_path: str,
        items: List[Tuple[float, str]],
        out_jpg: str,
        thumb_w: int,
        thumb_h: int,
        cols: int,
        cancel_controller: Optional[CancelController],
    ) -> bool:
        if not items:
            return False
        ffmpeg = find_binary("ffmpeg")
        pad = 4
        label_h = 18
        cell_h = thumb_h + label_h
        rows = (len(items) + cols - 1) // cols
        canvas = Image.new("RGB", (cols * (thumb_w + pad) + pad, rows * (cell_h + pad) + pad), (24, 24, 28))
        draw = ImageDraw.Draw(canvas)
        font = ImageFont.load_default()

        for idx, (pts, label) in enumerate(items):
            if cancel_controller and cancel_controller.is_cancelled:
                return False
            cmd = [
                ffmpeg, "-v", "error",
                "-ss", f"{max(0.0, pts):.3f}",
                "-i", video_path,
                "-frames:v", "1",
                "-vf", f"scale={thumb_w}:{thumb_h}:force_original_aspect_ratio=decrease,pad={thumb_w}:{thumb_h}:(ow-iw)/2:(oh-ih)/2",
                "-f", "rawvideo", "-pix_fmt", "rgb24",
                "pipe:1",
            ]
            proc = _popen_hidden(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            raw, _ = proc.communicate()
            r = idx // cols
            c = idx % cols
            x = pad + c * (thumb_w + pad)
            y = pad + r * (cell_h + pad)
            if len(raw) >= thumb_w * thumb_h * 3:
                im = Image.frombytes("RGB", (thumb_w, thumb_h), raw[: thumb_w * thumb_h * 3])
                canvas.paste(im, (x, y))
            draw.rectangle([x, y + thumb_h, x + thumb_w, y + cell_h], fill=(16, 16, 20))
            draw.text((x + 4, y + thumb_h + 3), label[:26], fill=(235, 235, 240), font=font)

        canvas.save(out_jpg, "JPEG", quality=80)
        return os.path.isfile(out_jpg)
