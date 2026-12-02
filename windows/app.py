from __future__ import annotations

import os
import re
import shutil
import sys
import threading
import traceback
from concurrent.futures import ThreadPoolExecutor, as_completed
from typing import Dict, List, Optional

from PySide6.QtCore import QRectF, QSettings, Qt, QThread, QTimer, QUrl, Signal
from PySide6.QtGui import QColor, QDesktopServices, QIcon, QPainter, QPen
from PySide6.QtWidgets import (
    QApplication,
    QCheckBox,
    QComboBox,
    QDialog,
    QDialogButtonBox,
    QFileDialog,
    QFormLayout,
    QFrame,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QMainWindow,
    QMessageBox,
    QPlainTextEdit,
    QProgressBar,
    QPushButton,
    QScrollArea,
    QTabWidget,
    QVBoxLayout,
    QWidget,
)

from ai_auditor import GeminiAIAuditor, ScriptParser
from models import CancelController, EpisodeQCResult, QCOptions
from qc_engine import QCEngine
from report_generator import ReportGenerator

APP_VERSION = "1.3.1"
VIDEO_EXTS = {".mp4", ".mov", ".m4v", ".mkv"}
SCRIPT_EXTS = {".pdf", ".txt"}


def _natural_key(s: str):
    return [int(t) if t.isdigit() else t.lower() for t in re.split(r"(\d+)", s)]


def _open_path(path: str) -> None:
    if not path or not os.path.exists(path):
        return
    if os.name == "nt":
        os.startfile(path)  # type: ignore[attr-defined]
    else:
        QDesktopServices.openUrl(QUrl.fromLocalFile(path))


def _find_asset(filename: str) -> Optional[str]:
    meipass = getattr(sys, "_MEIPASS", None)
    base = os.path.dirname(sys.executable) if getattr(sys, "frozen", False) else os.path.dirname(os.path.abspath(__file__))
    candidates = []
    if meipass:
        candidates.append(os.path.join(meipass, filename))
    candidates.extend([
        os.path.join(base, filename),
        os.path.join(base, "_internal", filename),
    ])
    for c in candidates:
        if os.path.isfile(c):
            return c
    return None


# ---------------------------------------------------------------------------
# Dark Stylesheet (Modern Broadcast QC aesthetic matching macOS NovelaQC)
# ---------------------------------------------------------------------------

DARK_QSS = """
QMainWindow, QWidget {
    background-color: #14151B;
    color: #E8EAF0;
    font-family: "Segoe UI", "Inter", sans-serif;
    font-size: 13px;
}
QFrame#Toolbar {
    background-color: #1B1D26;
    border-bottom: 1px solid #2A2D3B;
}
QFrame#FooterBar {
    background-color: #181A22;
    border-top: 1px solid #252836;
}
QFrame#DropZone {
    background-color: #1A1C25;
    border: 2px dashed #3A3F54;
    border-radius: 12px;
}
QFrame#EpisodeCard {
    background-color: #1C1E28;
    border: 1px solid #2C3040;
    border-radius: 10px;
}
QFrame#StatCard {
    background-color: #1C1E28;
    border: 1px solid #2D3142;
    border-radius: 10px;
}
QFrame#StatCard[selected="true"] {
    border: 2px solid #7C5CFF;
    background-color: #232436;
}
QPushButton {
    background-color: #262938;
    color: #E8EAF0;
    border: 1px solid #383D52;
    border-radius: 7px;
    padding: 6px 13px;
    font-weight: 500;
}
QPushButton:hover {
    background-color: #313548;
    border-color: #4D536E;
}
QPushButton:disabled {
    color: #6B7085;
    background-color: #1D1F2A;
    border-color: #272A36;
}
QPushButton#PrimaryBtn {
    background-color: #6D4AFF;
    color: #FFFFFF;
    border: 1px solid #8264FF;
    font-weight: 600;
    padding: 7px 18px;
}
QPushButton#PrimaryBtn:hover {
    background-color: #7D5DFF;
}
QPushButton#DangerBtn {
    background-color: #C62828;
    color: #FFFFFF;
    border: 1px solid #E53935;
    font-weight: 600;
    padding: 7px 18px;
}
QPushButton#DangerBtn:hover {
    background-color: #D32F2F;
}
QPushButton#LinkBtn {
    background-color: transparent;
    color: #7CAEFF;
    border: none;
    padding: 2px 4px;
    text-align: left;
}
QPushButton#LinkBtn:hover {
    color: #A8CCFF;
    text-decoration: underline;
}
QLineEdit, QComboBox, QPlainTextEdit {
    background-color: #101117;
    color: #ECEEF4;
    border: 1px solid #2E3244;
    border-radius: 6px;
    padding: 6px 8px;
}
QProgressBar {
    background-color: #1E202B;
    border: 1px solid #2E3244;
    border-radius: 6px;
    height: 12px;
    text-align: center;
    font-size: 10.5px;
    color: #FFFFFF;
}
QProgressBar::chunk {
    background-color: #6D4AFF;
    border-radius: 5px;
}
QTabWidget::pane {
    border: 1px solid #292C3A;
    background-color: #14151B;
    border-radius: 8px;
}
QTabBar::tab {
    background-color: #1B1D26;
    color: #9DA3B8;
    padding: 8px 18px;
    margin-right: 4px;
    border-top-left-radius: 7px;
    border-top-right-radius: 7px;
}
QTabBar::tab:selected {
    background-color: #262938;
    color: #FFFFFF;
    font-weight: 600;
}
QScrollArea {
    border: none;
    background-color: transparent;
}
"""


# ---------------------------------------------------------------------------
# Animated Spinning Indicator Widget (Rodinha girando)
# ---------------------------------------------------------------------------

class SpinnerWidget(QWidget):
    def __init__(self, size: int = 20, parent: Optional[QWidget] = None) -> None:
        super().__init__(parent)
        self._size = size
        self._angle = 0
        self.setFixedSize(size, size)
        self._timer = QTimer(self)
        self._timer.setInterval(33)  # ~30 FPS smooth rotation
        self._timer.timeout.connect(self._tick)
        self.setVisible(False)

    def start(self) -> None:
        self.setVisible(True)
        if not self._timer.isActive():
            self._timer.start()

    def stop(self) -> None:
        self._timer.stop()
        self.setVisible(False)

    def _tick(self) -> None:
        self._angle = (self._angle + 12) % 360
        self.update()

    def paintEvent(self, event) -> None:
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        margin = 3
        rect = QRectF(margin, margin, self._size - 2 * margin, self._size - 2 * margin)

        # Subtle background track
        bg_pen = QPen(QColor("#2F3347"), 2.6)
        painter.setPen(bg_pen)
        painter.drawEllipse(rect)

        # Active spinning arc
        fg_pen = QPen(QColor("#7C5CFF"), 2.8)
        fg_pen.setCapStyle(Qt.RoundCap)
        painter.setPen(fg_pen)
        painter.drawArc(rect, -self._angle * 16, -110 * 16)


# ---------------------------------------------------------------------------
# Background QC Worker Thread with Live Stage-by-Stage Progress
# ---------------------------------------------------------------------------

class QCWorker(QThread):
    progress_changed = Signal(int, str, str)  # permille (0..1000), headline, active_detail
    episode_done = Signal(object)
    log_message = Signal(str)
    finished_batch = Signal(list, str, str, str, str)

    def __init__(
        self,
        files: List[str],
        batch_title: str,
        options: QCOptions,
        cancel_controller: CancelController,
    ) -> None:
        super().__init__()
        self.files = files
        self.batch_title = batch_title
        self.options = options
        self.cancel_controller = cancel_controller

    def run(self) -> None:
        parent_dir = os.path.dirname(self.files[0])
        safe_title = re.sub(r'[<>:"/\\|?*]', "_", self.batch_title).strip() or "Lote"
        out_root = os.path.join(parent_dir, f"QC_{safe_title}")
        os.makedirs(out_root, exist_ok=True)

        total = len(self.files)
        results: List[EpisodeQCResult] = []
        done = 0

        # Track per-episode live fraction (0..1) and active stage text
        prog_lock = threading.Lock()
        ep_frac: Dict[str, float] = {os.path.basename(p): 0.0 for p in self.files}
        ep_stage: Dict[str, str] = {}

        def _emit_overall() -> None:
            with prog_lock:
                overall = sum(ep_frac.values()) / max(1, total)
                permille = int(round(overall * 1000))
                active_items = [f"{fn}: {st}" for fn, st in list(ep_stage.items())[:2]]
                headline = f"Revisando lote ({done}/{total} concluídos — {int(overall * 100)}%)"
                detail = "  |  ".join(active_items) if active_items else "Preparando..."
            self.progress_changed.emit(permille, headline, detail)

        self.log_message.emit(f"▶ Iniciando QC de {total} episódio(s) — saída: {out_root}")
        if self.options.gemini_api_key.strip():
            self.log_message.emit(
                f"🤖 Auditoria IA ativa ({self.options.gemini_model}) | Diretor: {self.options.director_name}"
            )
        else:
            self.log_message.emit("ℹ️ Modo técnico offline (sem Gemini API Key configurada).")
        _emit_overall()

        max_workers = min(4, max(1, os.cpu_count() or 2))

        def _process_one(path: str) -> Optional[EpisodeQCResult]:
            if self.cancel_controller.is_cancelled:
                return None
            fname = os.path.basename(path)
            ep_stem = os.path.splitext(fname)[0]
            ep_dir = os.path.join(out_root, ep_stem)

            def _cb(stage: str, frac: float) -> None:
                with prog_lock:
                    ep_frac[fname] = frac
                    ep_stage[fname] = stage
                _emit_overall()

            try:
                return QCEngine.analyze_episode(
                    path, ep_dir, self.options, self.cancel_controller, progress_cb=_cb
                )
            finally:
                with prog_lock:
                    ep_frac[fname] = 1.0
                    ep_stage.pop(fname, None)

        with ThreadPoolExecutor(max_workers=max_workers) as pool:
            futs = {pool.submit(_process_one, p): p for p in self.files}
            for fut in as_completed(futs):
                path = futs[fut]
                fname = os.path.basename(path)
                done += 1
                if self.cancel_controller.is_cancelled:
                    self.log_message.emit(f"⏹ Cancelado antes de concluir {fname}")
                    continue
                try:
                    res = fut.result()
                    if res is not None:
                        results.append(res)
                        self.episode_done.emit(res)
                        status = "CRÍTICO" if res.has_critical else ("ATENÇÃO" if (res.has_attention or res.has_sub_typos) else "OK")
                        self.log_message.emit(f"✓ {fname} ({res.elapsed:.1f}s) — {status}")
                except InterruptedError:
                    self.log_message.emit(f"⏹ {fname} cancelado.")
                except Exception as exc:
                    self.log_message.emit(f"✗ Erro em {fname}: {exc}")
                _emit_overall()

        results.sort(key=lambda r: _natural_key(r.file_name))
        wa_text = ReportGenerator.generate_whatsapp_text(results, self.batch_title)
        txt_path = os.path.join(out_root, f"QC_{safe_title}_WhatsApp.txt")
        pdf_path = os.path.join(out_root, f"QC_{safe_title}_Relatorio.pdf")

        if results:
            try:
                with open(txt_path, "w", encoding="utf-8") as tf:
                    tf.write(wa_text)
                ReportGenerator.generate_pdf(results, self.batch_title, pdf_path)
                self.log_message.emit(f"📄 Relatórios salvos em: {out_root}")
            except Exception as exc:
                self.log_message.emit(f"⚠ Erro ao gerar PDF/TXT: {exc}\n{traceback.format_exc()}")

        self.finished_batch.emit(results, out_root, pdf_path, txt_path, wa_text)


# ---------------------------------------------------------------------------
# Splash / Onboarding Dialog (100% parity with macOS IntroOnboardingView)
# ---------------------------------------------------------------------------

class IntroDialog(QDialog):
    def __init__(self, parent: MainWindow) -> None:
        super().__init__(parent)
        self.setWindowTitle(f"Bem-vindo ao NovelaQC v{APP_VERSION}")
        self.setFixedWidth(570)
        self.open_settings_requested = False

        lay = QVBoxLayout(self)
        lay.setContentsMargins(24, 22, 24, 20)
        lay.setSpacing(14)

        # Header with prominent Developer credit
        hdr = QVBoxLayout()
        hdr.setSpacing(4)

        title = QLabel(f"NovelaQC  v{APP_VERSION}")
        title.setStyleSheet("font-size: 22px; font-weight: 800; color: #FFFFFF;")
        hdr.addWidget(title)

        sub = QLabel("Controle de Qualidade (QC) Frame-Perfect para Novelas Verticais — Windows")
        sub.setStyleSheet("font-size: 12.5px; color: #9DA3B8;")
        hdr.addWidget(sub)

        dev_pill = QLabel("  ★  Desenvolvido por Marcos Mondoni  ")
        dev_pill.setStyleSheet(
            "background-color: #262244; color: #9CF2C4; border: 1px solid #6D4AFF; "
            "border-radius: 6px; padding: 4px 10px; font-size: 12.5px; font-weight: 700; margin-top: 4px;"
        )
        dev_pill.setFixedHeight(28)
        dev_row = QHBoxLayout()
        dev_row.addWidget(dev_pill)
        dev_row.addStretch(1)
        hdr.addLayout(dev_row)
        lay.addLayout(hdr)

        sep1 = QFrame()
        sep1.setFrameShape(QFrame.HLine)
        sep1.setStyleSheet("color: #2B2E3E;")
        lay.addWidget(sep1)

        # Offline features
        lbl_off = QLabel("🎬  O que já funciona 100% offline (sem API Key):")
        lbl_off.setStyleSheet("font-size: 13.5px; font-weight: 700; color: #FFFFFF;")
        lay.addWidget(lbl_off)

        txt_off = QLabel(
            "• Detecta Media Pending / Media Offline, Black no export e Flash frames (frame a frame).\n"
            "• Detecta silêncios, suspeitas de plano sem cor (Log) e erros básicos de ortografia via OCR.\n"
            "• Gera Relatório PDF completo (A4) + Texto pronto para WhatsApp + Grades visuais."
        )
        txt_off.setWordWrap(True)
        txt_off.setStyleSheet("color: #B4BACB; font-size: 12px; padding-left: 16px; line-height: 1.4;")
        lay.addWidget(txt_off)

        # Gemini AI features
        lbl_ai = QLabel("✨  Como deixar a revisão no nível máximo (com IA Gemini):")
        lbl_ai.setStyleSheet("font-size: 13.5px; font-weight: 700; color: #FFB74D; margin-top: 4px;")
        lay.addWidget(lbl_ai)

        txt_ai = QLabel(
            "1. Arraste ou anexe o Roteiro oficial (.pdf ou .txt) — usado como guia de contexto e grafia de nomes.\n"
            "2. Adicione sua Gemini API Key em \"Configurações\" — o app ouve o áudio completo de cada episódio e pega:\n"
            "   • Voz do diretor vazando no set (comandos, deixas, voz-guia e efeitos feitos com a boca) — ignorando grunhidos naturais dos atores.\n"
            "   • Qualquer legenda queimada que não bate com o que foi realmente falado no áudio (inversões de sentido, nomes trocados, falas sem legenda)."
        )
        txt_ai.setWordWrap(True)
        txt_ai.setStyleSheet("color: #C4C9D9; font-size: 12px; padding-left: 16px; line-height: 1.4;")
        lay.addWidget(txt_ai)

        btn_aistudio = QPushButton("🔗 Obter chave Gemini grátis no Google AI Studio (aistudio.google.com/apikey)")
        btn_aistudio.setObjectName("LinkBtn")
        btn_aistudio.setCursor(Qt.PointingHandCursor)
        btn_aistudio.clicked.connect(lambda: QDesktopServices.openUrl(QUrl("https://aistudio.google.com/apikey")))
        lay.addWidget(btn_aistudio)

        sep2 = QFrame()
        sep2.setFrameShape(QFrame.HLine)
        sep2.setStyleSheet("color: #2B2E3E;")
        lay.addWidget(sep2)

        # Bottom controls
        bottom = QHBoxLayout()
        self.chk_hide = QCheckBox("Não mostrar esta tela ao abrir")
        self.chk_hide.setChecked(parent.hide_intro)
        bottom.addWidget(self.chk_hide)
        bottom.addStretch(1)

        btn_cfg = QPushButton("⚙ Configurar API Key agora")
        btn_cfg.clicked.connect(self._go_settings)
        bottom.addWidget(btn_cfg)

        btn_start = QPushButton("Começar")
        btn_start.setObjectName("PrimaryBtn")
        btn_start.clicked.connect(self.accept)
        bottom.addWidget(btn_start)
        lay.addLayout(bottom)

    def _go_settings(self) -> None:
        self.open_settings_requested = True
        self.accept()


# ---------------------------------------------------------------------------
# Settings Dialog
# ---------------------------------------------------------------------------

class SettingsDialog(QDialog):
    def __init__(self, parent: MainWindow) -> None:
        super().__init__(parent)
        self.setWindowTitle("Configurações de Auditoria com IA — NovelaQC")
        self.setMinimumWidth(500)
        self._parent = parent

        layout = QVBoxLayout(self)
        form = QFormLayout()
        form.setSpacing(10)

        self.api_edit = QLineEdit(parent.gemini_api_key)
        self.api_edit.setEchoMode(QLineEdit.PasswordEchoOnEdit)
        self.api_edit.setPlaceholderText("Cole sua chave AIza... aqui")
        form.addRow("Gemini API Key:", self.api_edit)

        link_row = QHBoxLayout()
        lbl_loc = QLabel("Salva apenas localmente neste PC.")
        lbl_loc.setStyleSheet("color: #8C92A8; font-size: 11px;")
        btn_key = QPushButton("Obter chave grátis no Google AI Studio")
        btn_key.setObjectName("LinkBtn")
        btn_key.setCursor(Qt.PointingHandCursor)
        btn_key.clicked.connect(lambda: QDesktopServices.openUrl(QUrl("https://aistudio.google.com/apikey")))
        link_row.addWidget(lbl_loc)
        link_row.addStretch(1)
        link_row.addWidget(btn_key)
        form.addRow("", link_row)

        model_row = QHBoxLayout()
        self.model_combo = QComboBox()
        self.model_combo.setEditable(True)
        for m in parent.available_models:
            self.model_combo.addItem(m)
        self.model_combo.setCurrentText(parent.gemini_model)
        self.refresh_btn = QPushButton("Listar da minha chave")
        self.refresh_btn.clicked.connect(self._refresh_models)
        model_row.addWidget(self.model_combo, 1)
        model_row.addWidget(self.refresh_btn)
        form.addRow("Modelo Gemini:", model_row)

        self.dir_edit = QLineEdit(parent.director_name)
        self.dir_edit.setPlaceholderText("Ex.: Fábio")
        form.addRow("Nome do Diretor:", self.dir_edit)

        self.chk_audio = QCheckBox("Manter audio.m4a salvo na pasta de saída")
        self.chk_audio.setChecked(parent.export_audio)
        form.addRow("", self.chk_audio)

        self.chk_sheets = QCheckBox("Gerar contact sheets visuais (shots_color.jpg e suspects.jpg)")
        self.chk_sheets.setChecked(parent.export_contact_sheets)
        form.addRow("", self.chk_sheets)

        layout.addLayout(form)

        btns = QDialogButtonBox(QDialogButtonBox.Save | QDialogButtonBox.Cancel)
        btns.accepted.connect(self.accept)
        btns.rejected.connect(self.reject)
        layout.addWidget(btns)

    def _refresh_models(self) -> None:
        key = self.api_edit.text().strip()
        if not key:
            QMessageBox.information(self, "API Key", "Informe a Gemini API Key primeiro.")
            return
        self.refresh_btn.setEnabled(False)
        self.refresh_btn.setText("Buscando...")
        QApplication.processEvents()
        fetched = GeminiAIAuditor.fetch_available_models(key)
        self.refresh_btn.setEnabled(True)
        self.refresh_btn.setText("Listar da minha chave")
        if not fetched:
            QMessageBox.warning(self, "Gemini API", "Não foi possível listar modelos. Verifique a API Key.")
            return
        merged = ["gemini-flash-latest", "gemini-pro-latest"]
        for m in fetched:
            if m not in merged:
                merged.append(m)
        cur = self.model_combo.currentText()
        self.model_combo.clear()
        for m in merged:
            self.model_combo.addItem(m)
        if cur in merged:
            self.model_combo.setCurrentText(cur)
        self._parent.available_models = merged


# ---------------------------------------------------------------------------
# Clickable Stat Filter Card
# ---------------------------------------------------------------------------

class StatCard(QFrame):
    clicked = Signal(str)

    def __init__(self, key: str, title: str, accent_hex: str) -> None:
        super().__init__()
        self.key = key
        self.setObjectName("StatCard")
        self.setCursor(Qt.PointingHandCursor)
        self.setProperty("selected", False)

        lay = QVBoxLayout(self)
        lay.setContentsMargins(14, 10, 14, 10)
        lay.setSpacing(2)

        self.lbl_title = QLabel(title.upper())
        self.lbl_title.setStyleSheet("color: #9DA3B8; font-size: 11px; font-weight: 600;")
        self.lbl_val = QLabel("0")
        self.lbl_val.setStyleSheet(f"color: {accent_hex}; font-size: 22px; font-weight: 700;")

        lay.addWidget(self.lbl_title)
        lay.addWidget(self.lbl_val)

    def set_value(self, text: str) -> None:
        self.lbl_val.setText(text)

    def set_selected(self, sel: bool) -> None:
        self.setProperty("selected", sel)
        self.style().unpolish(self)
        self.style().polish(self)

    def mousePressEvent(self, event) -> None:
        self.clicked.emit(self.key)
        super().mousePressEvent(event)


# ---------------------------------------------------------------------------
# Main Window
# ---------------------------------------------------------------------------

class MainWindow(QMainWindow):
    def __init__(self) -> None:
        super().__init__()
        self.setWindowTitle(f"NovelaQC v{APP_VERSION} — por Marcos Mondoni")
        self.resize(1120, 770)
        self.setAcceptDrops(True)

        # Persistent settings
        self.settings = QSettings("MarcosMondoni", "NovelaQC")
        self.gemini_api_key: str = str(self.settings.value("geminiApiKey", ""))
        saved_model = str(self.settings.value("geminiModel", "gemini-flash-latest"))
        if not saved_model or saved_model.startswith(("gemini-2.5", "gemini-2.0", "gemini-1.5")):
            saved_model = "gemini-flash-latest"
        self.gemini_model: str = saved_model
        self.available_models: List[str] = [
            "gemini-flash-latest",
            "gemini-pro-latest",
            "gemini-3.8-flash",
        ]
        self.director_name: str = str(self.settings.value("directorName", "Fábio"))
        self.export_audio: bool = self.settings.value("exportAudio", True, type=bool)
        self.export_contact_sheets: bool = self.settings.value("exportContactSheets", True, type=bool)
        self.hide_intro: bool = self.settings.value("hideIntro", False, type=bool)

        # State
        self.selected_files: List[str] = []
        self.batch_title: str = "Lote"
        self.script_path: Optional[str] = None
        self.script_map: Dict[int, str] = {}
        self.results: List[EpisodeQCResult] = []
        self.active_filter: str = "all"
        self.out_dir: str = ""
        self.pdf_path: str = ""
        self.txt_path: str = ""
        self.cancel_controller = CancelController()
        self.worker: Optional[QCWorker] = None

        self._build_ui()

        if not self.hide_intro:
            QTimer.singleShot(150, self._show_intro)

    def _build_ui(self) -> None:
        root = QWidget()
        self.setCentralWidget(root)
        main_lay = QVBoxLayout(root)
        main_lay.setContentsMargins(0, 0, 0, 0)
        main_lay.setSpacing(0)

        # Toolbar
        tb = QFrame()
        tb.setObjectName("Toolbar")
        tb_lay = QHBoxLayout(tb)
        tb_lay.setContentsMargins(14, 10, 14, 10)
        tb_lay.setSpacing(8)

        brand = QLabel(f"NovelaQC  v{APP_VERSION}")
        brand.setStyleSheet("font-size: 16px; font-weight: 700; color: #FFFFFF; margin-right: 6px;")
        tb_lay.addWidget(brand)

        self.btn_folder = QPushButton("📁 Pasta")
        self.btn_folder.clicked.connect(self._pick_folder)
        tb_lay.addWidget(self.btn_folder)

        self.btn_videos = QPushButton("🎬 Vídeos")
        self.btn_videos.clicked.connect(self._pick_videos)
        tb_lay.addWidget(self.btn_videos)

        self.btn_script = QPushButton("📜 Roteiro")
        self.btn_script.clicked.connect(self._pick_script)
        tb_lay.addWidget(self.btn_script)

        self.lbl_script = QLabel("")
        self.lbl_script.setStyleSheet("color: #7CE0B0; font-size: 12px;")
        tb_lay.addWidget(self.lbl_script)

        self.btn_clear_script = QPushButton("✕")
        self.btn_clear_script.setFixedWidth(28)
        self.btn_clear_script.setVisible(False)
        self.btn_clear_script.clicked.connect(self._clear_script)
        tb_lay.addWidget(self.btn_clear_script)

        tb_lay.addStretch(1)

        self.btn_settings = QPushButton("⚙ Configurar IA")
        self.btn_settings.clicked.connect(self._open_settings)
        tb_lay.addWidget(self.btn_settings)

        self.btn_help = QPushButton("❓ Guia")
        self.btn_help.clicked.connect(self._show_intro)
        tb_lay.addWidget(self.btn_help)

        self.btn_about = QPushButton("ℹ Sobre")
        self.btn_about.clicked.connect(self._show_about)
        tb_lay.addWidget(self.btn_about)

        self.btn_start = QPushButton("▶ Iniciar QC")
        self.btn_start.setObjectName("PrimaryBtn")
        self.btn_start.setEnabled(False)
        self.btn_start.clicked.connect(self._start_qc)
        tb_lay.addWidget(self.btn_start)

        self.btn_cancel = QPushButton("⏹ Cancelar")
        self.btn_cancel.setObjectName("DangerBtn")
        self.btn_cancel.setVisible(False)
        self.btn_cancel.clicked.connect(self._cancel_qc)
        tb_lay.addWidget(self.btn_cancel)

        main_lay.addWidget(tb)

        # Body container
        body = QWidget()
        body_lay = QVBoxLayout(body)
        body_lay.setContentsMargins(16, 12, 16, 10)
        body_lay.setSpacing(10)

        # Live Activity + Spinner + Progress Bar
        status_row = QHBoxLayout()
        status_row.setSpacing(8)
        self.spinner = SpinnerWidget(20)
        status_row.addWidget(self.spinner)

        self.lbl_status = QLabel("Arraste uma pasta de episódios (.mp4), vídeos ou roteiro (.pdf/.txt) aqui.")
        self.lbl_status.setStyleSheet("color: #DCE0EC; font-weight: 600;")
        status_row.addWidget(self.lbl_status, 1)

        self.lbl_ai_badge = QLabel()
        self._update_ai_badge()
        status_row.addWidget(self.lbl_ai_badge)
        body_lay.addLayout(status_row)

        self.lbl_active_stage = QLabel("")
        self.lbl_active_stage.setStyleSheet("color: #9DA8D0; font-size: 12px;")
        self.lbl_active_stage.setVisible(False)
        body_lay.addWidget(self.lbl_active_stage)

        self.progress_bar = QProgressBar()
        self.progress_bar.setRange(0, 1000)
        self.progress_bar.setValue(0)
        self.progress_bar.setFormat("%p%")
        self.progress_bar.setTextVisible(True)
        body_lay.addWidget(self.progress_bar)

        # Tabs: QC / PDF / WhatsApp
        self.tabs = QTabWidget()

        # --- Tab 0: QC Results ---
        tab_qc = QWidget()
        qc_lay = QVBoxLayout(tab_qc)
        qc_lay.setContentsMargins(10, 10, 10, 10)
        qc_lay.setSpacing(10)

        cards_row = QHBoxLayout()
        cards_row.setSpacing(10)
        self.card_all = StatCard("all", "Total", "#E8EAF0")
        self.card_crit = StatCard("critical", "Críticos", "#FF5C6C")
        self.card_att = StatCard("attention", "Atenção", "#FFB74D")
        self.card_sub = StatCard("subtitles", "Legendas", "#64B5F6")
        for c in (self.card_all, self.card_crit, self.card_att, self.card_sub):
            c.clicked.connect(self._set_filter)
            cards_row.addWidget(c)
        self.card_all.set_selected(True)
        qc_lay.addLayout(cards_row)

        self.scroll = QScrollArea()
        self.scroll.setWidgetResizable(True)
        self.scroll_inner = QWidget()
        self.cards_layout = QVBoxLayout(self.scroll_inner)
        self.cards_layout.setContentsMargins(2, 2, 2, 2)
        self.cards_layout.setSpacing(8)
        self.cards_layout.addStretch(1)
        self.scroll.setWidget(self.scroll_inner)
        qc_lay.addWidget(self.scroll, 1)

        self.log_box = QPlainTextEdit()
        self.log_box.setReadOnly(True)
        self.log_box.setMaximumHeight(105)
        self.log_box.setPlaceholderText("Log de execução aparecerá aqui...")
        self.log_box.setStyleSheet("font-family: Consolas, monospace; font-size: 11.5px; color: #9DA3B8;")
        qc_lay.addWidget(self.log_box)

        self.tabs.addTab(tab_qc, "QC")

        # --- Tab 1: PDF ---
        tab_pdf = QWidget()
        pdf_lay = QVBoxLayout(tab_pdf)
        pdf_lay.setContentsMargins(16, 16, 16, 16)
        pdf_lay.setSpacing(12)

        self.lbl_pdf_info = QLabel("Execute um QC para gerar o relatório PDF completo (A4).")
        self.lbl_pdf_info.setStyleSheet("font-size: 14px; color: #B4BACB;")
        pdf_lay.addWidget(self.lbl_pdf_info)

        pdf_btns = QHBoxLayout()
        self.btn_open_pdf = QPushButton("📄 Abrir PDF")
        self.btn_open_pdf.setObjectName("PrimaryBtn")
        self.btn_open_pdf.setEnabled(False)
        self.btn_open_pdf.clicked.connect(lambda: _open_path(self.pdf_path))
        pdf_btns.addWidget(self.btn_open_pdf)

        self.btn_open_out = QPushButton("📂 Abrir Pasta de Saída")
        self.btn_open_out.setEnabled(False)
        self.btn_open_out.clicked.connect(lambda: _open_path(self.out_dir))
        pdf_btns.addWidget(self.btn_open_out)

        self.btn_save_pdf = QPushButton("💾 Salvar Cópia do PDF...")
        self.btn_save_pdf.setEnabled(False)
        self.btn_save_pdf.clicked.connect(self._save_pdf_copy)
        pdf_btns.addWidget(self.btn_save_pdf)
        pdf_btns.addStretch(1)
        pdf_lay.addLayout(pdf_btns)
        pdf_lay.addStretch(1)

        self.tabs.addTab(tab_pdf, "Relatório PDF")

        # --- Tab 2: WhatsApp ---
        tab_wa = QWidget()
        wa_lay = QVBoxLayout(tab_wa)
        wa_lay.setContentsMargins(12, 12, 12, 12)
        wa_lay.setSpacing(8)

        wa_bar = QHBoxLayout()
        self.btn_copy_wa = QPushButton("📋 Copiar para WhatsApp")
        self.btn_copy_wa.setObjectName("PrimaryBtn")
        self.btn_copy_wa.setEnabled(False)
        self.btn_copy_wa.clicked.connect(self._copy_whatsapp)
        wa_bar.addWidget(self.btn_copy_wa)

        self.lbl_copied = QLabel("")
        self.lbl_copied.setStyleSheet("color: #42E695; font-weight: 600;")
        wa_bar.addWidget(self.lbl_copied)
        wa_bar.addStretch(1)
        wa_lay.addLayout(wa_bar)

        self.wa_edit = QPlainTextEdit()
        self.wa_edit.setReadOnly(True)
        self.wa_edit.setStyleSheet("font-family: Consolas, monospace; font-size: 12.5px;")
        self.wa_edit.setPlaceholderText("Resumo pronto para colar no WhatsApp aparecerá aqui após o QC.")
        wa_lay.addWidget(self.wa_edit, 1)

        self.tabs.addTab(tab_wa, "WhatsApp")

        body_lay.addWidget(self.tabs, 1)
        main_lay.addWidget(body, 1)

        # Footer credit bar
        footer = QFrame()
        footer.setObjectName("FooterBar")
        f_lay = QHBoxLayout(footer)
        f_lay.setContentsMargins(14, 5, 14, 5)
        f_lbl = QLabel(f"NovelaQC v{APP_VERSION}  •  Desenvolvido por Marcos Mondoni")
        f_lbl.setStyleSheet("color: #7F86A0; font-size: 11.5px; font-weight: 600;")
        f_lay.addWidget(f_lbl)
        f_lay.addStretch(1)
        main_lay.addWidget(footer)

        self._render_empty_dropzone()

    # -----------------------------------------------------------------------
    # UI helpers
    # -----------------------------------------------------------------------

    def _update_ai_badge(self) -> None:
        if self.gemini_api_key.strip():
            self.lbl_ai_badge.setText(f"● IA Gemini ativa ({self.gemini_model})")
            self.lbl_ai_badge.setStyleSheet("color: #42E695; font-size: 12px; font-weight: 600;")
        else:
            self.lbl_ai_badge.setText("○ IA desligada (configure API Key)")
            self.lbl_ai_badge.setStyleSheet("color: #8C92A8; font-size: 12px;")

    def _clear_cards(self) -> None:
        while self.cards_layout.count():
            item = self.cards_layout.takeAt(0)
            w = item.widget()
            if w is not None:
                w.deleteLater()

    def _render_empty_dropzone(self) -> None:
        self._clear_cards()
        dz = QFrame()
        dz.setObjectName("DropZone")
        dz.setMinimumHeight(240)
        lay = QVBoxLayout(dz)
        lay.setAlignment(Qt.AlignCenter)
        lbl1 = QLabel("Arraste aqui uma pasta de episódios (.mp4) ou o roteiro (.pdf/.txt)")
        lbl1.setStyleSheet("font-size: 15px; font-weight: 600; color: #D8DCE8;")
        lbl1.setAlignment(Qt.AlignCenter)
        lbl2 = QLabel("Ou use os botões Pasta / Vídeos / Roteiro na barra superior")
        lbl2.setStyleSheet("font-size: 12.5px; color: #8B91A8;")
        lbl2.setAlignment(Qt.AlignCenter)
        lay.addWidget(lbl1)
        lay.addWidget(lbl2)
        self.cards_layout.addWidget(dz)
        self.cards_layout.addStretch(1)

    def _render_selected_queue(self) -> None:
        self._clear_cards()
        for p in self.selected_files:
            card = QFrame()
            card.setObjectName("EpisodeCard")
            row = QHBoxLayout(card)
            row.setContentsMargins(12, 8, 12, 8)
            lbl = QLabel(f"🎬  {os.path.basename(p)}")
            lbl.setStyleSheet("font-weight: 600;")
            row.addWidget(lbl, 1)
            sz_mb = os.path.getsize(p) / (1024 * 1024) if os.path.isfile(p) else 0
            lbl_sz = QLabel(f"{sz_mb:.1f} MB")
            lbl_sz.setStyleSheet("color: #8C92A8;")
            row.addWidget(lbl_sz)
            self.cards_layout.addWidget(card)
        self.cards_layout.addStretch(1)

    def _render_results(self) -> None:
        self._clear_cards()
        ordered = sorted(self.results, key=lambda r: _natural_key(r.file_name))
        if self.active_filter == "critical":
            shown = [r for r in ordered if r.has_critical]
        elif self.active_filter == "attention":
            shown = [r for r in ordered if r.has_attention]
        elif self.active_filter == "subtitles":
            shown = [r for r in ordered if r.has_sub_typos]
        else:
            shown = ordered

        if not shown:
            lbl = QLabel("Nenhum episódio neste filtro.")
            lbl.setStyleSheet("color: #8C92A8; padding: 20px;")
            lbl.setAlignment(Qt.AlignCenter)
            self.cards_layout.addWidget(lbl)
            self.cards_layout.addStretch(1)
            return

        for ep in shown:
            card = QFrame()
            card.setObjectName("EpisodeCard")
            vlay = QVBoxLayout(card)
            vlay.setContentsMargins(12, 10, 12, 10)
            vlay.setSpacing(6)

            top = QHBoxLayout()
            if ep.has_critical:
                badge_txt, badge_bg = "CRÍTICO", "#C62828"
            elif ep.has_attention or ep.has_sub_typos:
                badge_txt, badge_bg = "ATENÇÃO", "#D86C00"
            else:
                badge_txt, badge_bg = "APROVADO", "#1B8A34"

            badge = QLabel(badge_txt)
            badge.setStyleSheet(
                f"background-color: {badge_bg}; color: #FFFFFF; font-size: 10.5px; "
                f"font-weight: 700; padding: 2px 8px; border-radius: 5px;"
            )
            top.addWidget(badge)

            title = QLabel(f"  {ep.file_name}")
            title.setStyleSheet("font-size: 13.5px; font-weight: 700;")
            top.addWidget(title)

            meta = QLabel(f"  {ep.width}×{ep.height} • {ep.fps:.2f} fps • {ep.duration:.1f}s")
            meta.setStyleSheet("color: #9DA3B8; font-size: 12px;")
            top.addWidget(meta)
            top.addStretch(1)

            btn_play = QPushButton("Abrir Vídeo")
            btn_play.clicked.connect(lambda _=False, p=ep.file_path: _open_path(p))
            top.addWidget(btn_play)

            if ep.suspects_image_path and os.path.isfile(ep.suspects_image_path):
                btn_susp = QPushButton("Frames Suspeitos")
                btn_susp.clicked.connect(lambda _=False, p=ep.suspects_image_path: _open_path(p))
                top.addWidget(btn_susp)

            vlay.addLayout(top)

            issue_lines: List[tuple[str, str]] = []
            for mp in ep.media_pending:
                issue_lines.append((f"🔴 [MEDIA PENDING] {mp.start} → {mp.end} — {mp.detail}", "#FF7A85"))
            for blk in ep.black_frames:
                issue_lines.append((f"🔴 [BLACK] {blk.start} → {blk.end} — {blk.detail}", "#FF7A85"))
            for fl in ep.flash_frames:
                issue_lines.append((f"🔴 [FLASH] {fl.tc} (f{fl.frame}) — {fl.reason}", "#FF7A85"))
            for ai in ep.ai_audio_issues:
                is_c = "CRÍTICO" in ai.severity.upper() or "CRITICO" in ai.severity.upper()
                col = "#FF7A85" if is_c else "#FFB74D"
                icon = "🔴" if is_c else "🟠"
                issue_lines.append((f"{icon} [ÁUDIO IA] {ai.tc} — {ai.detail}", col))
            for s in ep.silences:
                issue_lines.append((f"🟠 [SILÊNCIO] {s.start} → {s.end} — {s.detail}", "#FFB74D"))
            for md in ep.missing_dialogue:
                issue_lines.append((f"🟠 [SEM DIÁLOGO] {md.start} → {md.end} — {md.detail}", "#FFB74D"))
            for cs in ep.color_suspects:
                issue_lines.append((f"🟠 [COR/LOG] {cs.start} → {cs.end} — Shot {cs.shot} (Y02={int(cs.y02)}, C={int(cs.contrast)})", "#FFB74D"))
            for asub in ep.ai_subtitle_issues:
                issue_lines.append((f"🔵 [LEGENDA IA] {asub.tc} — {asub.detail}", "#7CC4FF"))
            for st in ep.subtitle_typos:
                issue_lines.append((f'🔵 [ORTOGRAFIA] {st.tc} — "{st.text}" ({st.note})', "#7CC4FF"))
            if ep.ai_note:
                issue_lines.append((f"ℹ️ {ep.ai_note}", "#9DA3B8"))

            for txt, col in issue_lines:
                ilbl = QLabel(txt)
                ilbl.setWordWrap(True)
                ilbl.setStyleSheet(f"color: {col}; font-size: 12px; padding-left: 8px;")
                vlay.addWidget(ilbl)

            self.cards_layout.addWidget(card)
        self.cards_layout.addStretch(1)

    def _update_stat_cards(self) -> None:
        total = len(self.results)
        crit = sum(1 for r in self.results if r.has_critical)
        att = sum(1 for r in self.results if r.has_attention)
        subs = sum(1 for r in self.results if r.has_sub_typos)
        self.card_all.set_value(str(total))
        self.card_crit.set_value(str(crit))
        self.card_att.set_value(str(att))
        self.card_sub.set_value(str(subs))

    def _set_filter(self, key: str) -> None:
        self.active_filter = key
        for c in (self.card_all, self.card_crit, self.card_att, self.card_sub):
            c.set_selected(c.key == key)
        if self.results:
            self._render_results()

    # -----------------------------------------------------------------------
    # File loading & Drag-and-Drop
    # -----------------------------------------------------------------------

    def dragEnterEvent(self, event) -> None:
        if event.mimeData().hasUrls():
            event.acceptProposedAction()

    def dropEvent(self, event) -> None:
        paths = [u.toLocalFile() for u in event.mimeData().urls() if u.isLocalFile()]
        if paths:
            self._load_paths(paths)

    def _pick_folder(self) -> None:
        d = QFileDialog.getExistingDirectory(self, "Escolha a pasta contendo os episódios (.mp4)")
        if d:
            self._load_paths([d])

    def _pick_videos(self) -> None:
        files, _ = QFileDialog.getOpenFileNames(
            self, "Selecione os vídeos", "", "Vídeos (*.mp4 *.mov *.m4v *.mkv)"
        )
        if files:
            self._load_paths(files)

    def _pick_script(self) -> None:
        f, _ = QFileDialog.getOpenFileName(
            self, "Selecione o roteiro oficial (.pdf ou .txt)", "", "Roteiro (*.pdf *.txt)"
        )
        if f:
            self._load_script(f)

    def _load_script(self, path: str) -> None:
        self.script_path = path
        self.script_map = ScriptParser.load_script_by_episode(path)
        ep_cnt = sum(1 for k in self.script_map if k > 0)
        lbl = f"📜 {os.path.basename(path)}" + (f" ({ep_cnt} EPs)" if ep_cnt else "")
        self.lbl_script.setText(lbl)
        self.btn_clear_script.setVisible(True)

    def _clear_script(self) -> None:
        self.script_path = None
        self.script_map = {}
        self.lbl_script.setText("")
        self.btn_clear_script.setVisible(False)

    def _load_paths(self, paths: List[str]) -> None:
        found: List[str] = []
        resolved_title = "Lote"
        for p in paths:
            if os.path.isdir(p):
                resolved_title = os.path.basename(p.rstrip("/\\"))
                for fn in os.listdir(p):
                    if fn.startswith("."):
                        continue
                    ext = os.path.splitext(fn)[1].lower()
                    if ext in VIDEO_EXTS:
                        found.append(os.path.join(p, fn))
            else:
                ext = os.path.splitext(p)[1].lower()
                if ext in VIDEO_EXTS:
                    found.append(p)
                elif ext in SCRIPT_EXTS:
                    self._load_script(p)

        if not found:
            return

        found.sort(key=lambda x: _natural_key(os.path.basename(x)))
        if len(found) == 1 and resolved_title == "Lote":
            resolved_title = os.path.splitext(os.path.basename(found[0]))[0]
        elif resolved_title == "Lote":
            resolved_title = os.path.basename(os.path.dirname(found[0]))

        self.batch_title = resolved_title
        self.selected_files = found
        self.results = []
        self.progress_bar.setValue(0)
        self.log_box.clear()
        self.wa_edit.clear()
        self.btn_start.setEnabled(True)
        self.lbl_status.setText(f"{len(found)} vídeo(s) pronto(s) para QC — {resolved_title}")
        self._update_stat_cards()
        self._render_selected_queue()

    # -----------------------------------------------------------------------
    # Intro, Settings & About
    # -----------------------------------------------------------------------

    def _show_intro(self) -> None:
        dlg = IntroDialog(self)
        dlg.exec()
        self.hide_intro = dlg.chk_hide.isChecked()
        self.settings.setValue("hideIntro", self.hide_intro)
        if dlg.open_settings_requested:
            self._open_settings()

    def _open_settings(self) -> None:
        dlg = SettingsDialog(self)
        if dlg.exec() == QDialog.Accepted:
            self.gemini_api_key = dlg.api_edit.text().strip()
            self.gemini_model = dlg.model_combo.currentText().strip() or "gemini-flash-latest"
            self.director_name = dlg.dir_edit.text().strip() or "Fábio"
            self.export_audio = dlg.chk_audio.isChecked()
            self.export_contact_sheets = dlg.chk_sheets.isChecked()

            self.settings.setValue("geminiApiKey", self.gemini_api_key)
            self.settings.setValue("geminiModel", self.gemini_model)
            self.settings.setValue("directorName", self.director_name)
            self.settings.setValue("exportAudio", self.export_audio)
            self.settings.setValue("exportContactSheets", self.export_contact_sheets)
            self._update_ai_badge()

    def _show_about(self) -> None:
        QMessageBox.about(
            self,
            f"Sobre o NovelaQC v{APP_VERSION}",
            f"<h2>NovelaQC v{APP_VERSION}</h2>"
            "<p><b>Criado e desenvolvido por Marcos Mondoni</b><br>"
            "em conjunto com Antigravity (Google DeepMind) ♥</p>"
            "<p>Controle de Qualidade (QC) técnico frame-perfect para novelas verticais:<br>"
            "• Media Pending/Offline, Black no export, Flash Frames, Silêncios e Cor/Log<br>"
            "• OCR em português offline (RapidOCR ONNX)<br>"
            "• Auditoria IA de Áudio + Legendas × Roteiro (Google Gemini)<br>"
            "• Relatório PDF A4 com evidências visuais + Resumo para WhatsApp</p>",
        )

    # -----------------------------------------------------------------------
    # Run / Cancel QC
    # -----------------------------------------------------------------------

    def _start_qc(self) -> None:
        if not self.selected_files:
            return
        self.cancel_controller.reset()
        self.results = []
        self.log_box.clear()
        self.wa_edit.clear()
        self.progress_bar.setValue(0)
        self.spinner.start()
        self.lbl_active_stage.setText("Iniciando análise...")
        self.lbl_active_stage.setVisible(True)

        self.btn_start.setVisible(False)
        self.btn_cancel.setVisible(True)
        for b in (self.btn_folder, self.btn_videos, self.btn_script, self.btn_settings):
            b.setEnabled(False)
        self.btn_open_pdf.setEnabled(False)
        self.btn_open_out.setEnabled(False)
        self.btn_save_pdf.setEnabled(False)
        self.btn_copy_wa.setEnabled(False)

        opts = QCOptions(
            export_audio=self.export_audio,
            export_contact_sheets=self.export_contact_sheets,
            director_name=self.director_name,
            gemini_api_key=self.gemini_api_key,
            gemini_model=self.gemini_model,
            script_by_episode=dict(self.script_map),
        )
        self.worker = QCWorker(self.selected_files, self.batch_title, opts, self.cancel_controller)
        self.worker.progress_changed.connect(self._on_progress)
        self.worker.episode_done.connect(self._on_episode_done)
        self.worker.log_message.connect(self._on_log)
        self.worker.finished_batch.connect(self._on_finished)
        self.worker.start()

    def _cancel_qc(self) -> None:
        self.cancel_controller.cancel_all()
        self.lbl_status.setText("Cancelando lote...")
        self.log_box.appendPlainText("⏹ Cancelamento solicitado...")

    def _on_progress(self, permille: int, headline: str, active_detail: str) -> None:
        self.progress_bar.setValue(max(0, min(1000, permille)))
        self.lbl_status.setText(headline)
        self.lbl_active_stage.setText(f"⏳ Em andamento: {active_detail}")

    def _on_episode_done(self, res: EpisodeQCResult) -> None:
        self.results.append(res)
        self._update_stat_cards()
        self._render_results()

    def _on_log(self, msg: str) -> None:
        self.log_box.appendPlainText(msg)

    def _on_finished(
        self, results: list, out_dir: str, pdf_path: str, txt_path: str, wa_text: str
    ) -> None:
        self.results = results
        self.out_dir = out_dir
        self.pdf_path = pdf_path
        self.txt_path = txt_path

        self.spinner.stop()
        self.lbl_active_stage.setVisible(False)
        self.btn_start.setVisible(True)
        self.btn_cancel.setVisible(False)
        for b in (self.btn_folder, self.btn_videos, self.btn_script, self.btn_settings):
            b.setEnabled(True)

        self._update_stat_cards()
        self._render_results()

        if wa_text:
            self.wa_edit.setPlainText(wa_text)
            self.btn_copy_wa.setEnabled(True)
        if os.path.isfile(pdf_path):
            self.lbl_pdf_info.setText(f"Relatório PDF gerado com sucesso:\n{pdf_path}")
            self.btn_open_pdf.setEnabled(True)
            self.btn_save_pdf.setEnabled(True)
        if os.path.isdir(out_dir):
            self.btn_open_out.setEnabled(True)

        if self.cancel_controller.is_cancelled:
            self.lbl_status.setText(f"QC cancelado ({len(results)} episódios processados).")
        else:
            crit = sum(1 for r in results if r.has_critical)
            self.progress_bar.setValue(1000)
            self.lbl_status.setText(
                f"Concluído: {len(results)} episódio(s) | {crit} crítico(s) | Relatório salvo em {os.path.basename(out_dir)}"
            )

    def _copy_whatsapp(self) -> None:
        QApplication.clipboard().setText(self.wa_edit.toPlainText())
        self.lbl_copied.setText("✓ Copiado!")

    def _save_pdf_copy(self) -> None:
        if not os.path.isfile(self.pdf_path):
            return
        dst, _ = QFileDialog.getSaveFileName(
            self, "Salvar Cópia do Relatório PDF", os.path.basename(self.pdf_path), "PDF (*.pdf)"
        )
        if dst:
            shutil.copy2(self.pdf_path, dst)
            QMessageBox.information(self, "PDF Salvo", f"Cópia salva em:\n{dst}")


def main() -> None:
    app = QApplication(sys.argv)
    app.setStyleSheet(DARK_QSS)
    app.setApplicationName("NovelaQC")

    ico = _find_asset("novelaqc.ico")
    if ico:
        app.setWindowIcon(QIcon(ico))

    win = MainWindow()
    win.show()

    # Close PyInstaller native --onefile splash screen as soon as main window is visible
    try:
        import pyi_splash  # type: ignore

        pyi_splash.close()
    except Exception:
        pass

    sys.exit(app.exec())


if __name__ == "__main__":
    main()
