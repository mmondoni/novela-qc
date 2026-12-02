from __future__ import annotations

import math
import threading
from dataclasses import dataclass, field, asdict
from typing import Dict, List, Optional


class CancelController:
    """Thread-safe cancellation controller matching Mac CancelController."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._cancelled = False
        self._procs: List[object] = []

    @property
    def is_cancelled(self) -> bool:
        with self._lock:
            return self._cancelled

    def reset(self) -> None:
        with self._lock:
            self._cancelled = False
            self._procs.clear()

    def register_proc(self, proc: object) -> None:
        with self._lock:
            already = self._cancelled
            if not already:
                self._procs.append(proc)
        if already:
            try:
                proc.terminate()  # type: ignore[attr-defined]
            except Exception:
                pass

    def unregister_proc(self, proc: object) -> None:
        with self._lock:
            self._procs = [p for p in self._procs if p is not proc]

    def cancel_all(self) -> None:
        with self._lock:
            self._cancelled = True
            procs = list(self._procs)
            self._procs.clear()
        for p in procs:
            try:
                p.terminate()  # type: ignore[attr-defined]
            except Exception:
                pass


@dataclass
class TimeIntervalIssue:
    kind: str
    start: str
    end: str
    seconds: float
    detail: str


@dataclass
class FlashIssue:
    tc: str
    frame: int
    reason: str


@dataclass
class ColorIssue:
    shot: int
    start: str
    end: str
    y02: float
    contrast: float
    sat: float


@dataclass
class SubtitleTypoIssue:
    tc: str
    text: str
    note: str


@dataclass
class RawSubtitle:
    start: str
    end: str
    text: str


@dataclass
class AIAudioIssue:
    tc: str
    severity: str  # "CRÍTICO" or "ATENÇÃO"
    detail: str


@dataclass
class AISubtitleIssue:
    tc: str
    detail: str


@dataclass
class AIAuditOutput:
    audio_issues: List[AIAudioIssue] = field(default_factory=list)
    subtitle_issues: List[AISubtitleIssue] = field(default_factory=list)
    note: Optional[str] = None


@dataclass
class QCOptions:
    export_audio: bool = True
    export_contact_sheets: bool = True
    director_name: str = "Fábio"
    gemini_api_key: str = ""
    gemini_model: str = "gemini-flash-latest"
    script_by_episode: Dict[int, str] = field(default_factory=dict)


@dataclass
class EpisodeQCResult:
    file_name: str
    file_path: str
    width: int
    height: int
    fps: float
    duration: float
    total_frames: int
    elapsed: float

    media_pending: List[TimeIntervalIssue] = field(default_factory=list)
    black_frames: List[TimeIntervalIssue] = field(default_factory=list)
    flash_frames: List[FlashIssue] = field(default_factory=list)
    silences: List[TimeIntervalIssue] = field(default_factory=list)
    color_suspects: List[ColorIssue] = field(default_factory=list)
    missing_dialogue: List[TimeIntervalIssue] = field(default_factory=list)
    subtitle_typos: List[SubtitleTypoIssue] = field(default_factory=list)
    raw_subtitles: List[RawSubtitle] = field(default_factory=list)

    ai_audio_issues: List[AIAudioIssue] = field(default_factory=list)
    ai_subtitle_issues: List[AISubtitleIssue] = field(default_factory=list)
    ai_note: Optional[str] = None

    suspects_image_path: Optional[str] = None
    shots_color_image_path: Optional[str] = None
    audio_path: Optional[str] = None

    @property
    def has_critical(self) -> bool:
        if self.media_pending or self.black_frames or self.flash_frames:
            return True
        return any(
            "CRÍTICO" in a.severity.upper() or "CRITICO" in a.severity.upper()
            for a in self.ai_audio_issues
        )

    @property
    def has_attention(self) -> bool:
        if self.silences or self.color_suspects or self.missing_dialogue:
            return True
        return any(
            "CRÍTICO" not in a.severity.upper() and "CRITICO" not in a.severity.upper()
            for a in self.ai_audio_issues
        )

    @property
    def has_sub_typos(self) -> bool:
        return bool(self.subtitle_typos or self.ai_subtitle_issues)

    def to_dict(self) -> dict:
        return asdict(self)


def format_tc(seconds: float, fps: float) -> str:
    if not math.isfinite(seconds) or seconds < 0:
        return "00:00:00"
    fps_int = max(1, int(round(fps)))
    total_frames = int(round(seconds * fps))
    ff = total_frames % fps_int
    total_sec = total_frames // fps_int
    ss = total_sec % 60
    mm = total_sec // 60
    return f"{mm:02d}:{ss:02d}:{ff:02d}"
