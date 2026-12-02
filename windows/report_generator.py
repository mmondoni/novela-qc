from __future__ import annotations

import datetime
import os
import re
from typing import List

from models import EpisodeQCResult


def _natural_key(s: str):
    return [int(t) if t.isdigit() else t.lower() for t in re.split(r"(\d+)", s)]


class ReportGenerator:
    @staticmethod
    def generate_whatsapp_text(results: List[EpisodeQCResult], batch_name: str) -> str:
        ordered = sorted(results, key=lambda r: _natural_key(r.file_name))
        lines: List[str] = [f"QC {batch_name} ({len(ordered)} episódios)", ""]

        # 1. CRÍTICOS
        criticals = [r for r in ordered if r.has_critical]
        lines.append("=== CRÍTICOS (CORRIGIR) ===")
        if not criticals:
            lines.append("Nenhum erro crítico detectado.")
        else:
            for ep in criticals:
                tag = os.path.splitext(ep.file_name)[0]
                lines.append("")
                lines.append(f"{tag}:")
                for mp in ep.media_pending:
                    lines.append(f"- {mp.start} a {mp.end} - {mp.detail}")
                for blk in ep.black_frames:
                    lines.append(f"- {blk.start} a {blk.end} - {blk.detail}")
                for fl in ep.flash_frames:
                    lines.append(f"- {fl.tc} - {fl.reason} (frame {fl.frame})")
                for ai in ep.ai_audio_issues:
                    if "CRÍTICO" in ai.severity.upper() or "CRITICO" in ai.severity.upper():
                        lines.append(f"- {ai.tc} - {ai.detail}")

        # 2. ATENÇÃO
        attentions = [r for r in ordered if r.has_attention]
        lines.append("")
        lines.append("=== ATENÇÃO (ÁUDIO / SILÊNCIO / COR) ===")
        if not attentions:
            lines.append("Nenhum ponto de atenção.")
        else:
            for ep in attentions:
                tag = os.path.splitext(ep.file_name)[0]
                for s in ep.silences:
                    lines.append(f"{tag}: {s.start} a {s.end} - {s.detail}")
                for md in ep.missing_dialogue:
                    lines.append(f"{tag}: {md.start} a {md.end} - {md.detail}")
                for ai in ep.ai_audio_issues:
                    if "CRÍTICO" not in ai.severity.upper() and "CRITICO" not in ai.severity.upper():
                        lines.append(f"{tag}: {ai.tc} - {ai.detail}")
                for c in ep.color_suspects:
                    lines.append(
                        f"{tag}: {c.start} a {c.end} - possível plano sem cor/Log (Shot {c.shot})"
                    )

        # 3. LEGENDAS
        sub_eps = [r for r in ordered if r.has_sub_typos]
        lines.append("")
        lines.append("=== LEGENDAS (CONFERIR / CORRIGIR) ===")
        if not sub_eps:
            lines.append("Nenhum erro de legenda detectado.")
        else:
            for ep in sub_eps:
                tag = os.path.splitext(ep.file_name)[0]
                lines.append("")
                lines.append(f"{tag}:")
                for ai_sub in ep.ai_subtitle_issues:
                    lines.append(f"- {ai_sub.tc} - {ai_sub.detail}")
                for st in ep.subtitle_typos:
                    lines.append(f'- {st.tc} - "{st.text}" ({st.note})')

        clean_count = sum(1 for r in ordered if not r.has_critical)
        lines.append("")
        lines.append(
            f"Resumo: {len(criticals)} crítico(s) | {clean_count}/{len(ordered)} sem erro crítico."
        )
        return "\n".join(lines)

    @staticmethod
    def generate_pdf(results: List[EpisodeQCResult], batch_name: str, pdf_path: str) -> bool:
        from reportlab.lib import colors
        from reportlab.lib.pagesizes import A4
        from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
        from reportlab.lib.units import pt
        from reportlab.platypus import (
            Image as RLImage,
            Paragraph,
            SimpleDocTemplate,
            Spacer,
            Table,
            TableStyle,
        )

        ordered = sorted(results, key=lambda r: _natural_key(r.file_name))
        page_w, _ = A4
        margin = 42
        content_w = page_w - 2 * margin

        def _footer(canvas, doc):
            canvas.saveState()
            canvas.setFont("Helvetica", 8.5)
            canvas.setFillColor(colors.grey)
            canvas.drawString(margin, 20, f"Novela QC — {batch_name}   |   Página {doc.page}")
            canvas.restoreState()

        doc = SimpleDocTemplate(
            pdf_path,
            pagesize=A4,
            leftMargin=margin,
            rightMargin=margin,
            topMargin=margin,
            bottomMargin=margin + 8,
            title=f"Relatório Técnico de QC — {batch_name}",
        )

        base = getSampleStyleSheet()
        st_title = ParagraphStyle(
            "TitleQC", parent=base["Normal"], fontName="Helvetica-Bold", fontSize=17, leading=21,
            textColor=colors.Color(0.1, 0.12, 0.2), spaceAfter=4,
        )
        st_sub = ParagraphStyle(
            "SubQC", parent=base["Normal"], fontName="Helvetica", fontSize=9.5, leading=12,
            textColor=colors.HexColor("#444444"), spaceAfter=12,
        )
        st_ep = ParagraphStyle(
            "EpQC", parent=base["Normal"], fontName="Helvetica-Bold", fontSize=10.5, leading=14,
            textColor=colors.black, spaceBefore=4, spaceAfter=2,
        )
        st_red = ParagraphStyle(
            "RedQC", parent=base["Normal"], fontName="Helvetica", fontSize=9.3, leading=12.5,
            textColor=colors.HexColor("#C62828"), leftIndent=12, spaceAfter=2,
        )
        st_body = ParagraphStyle(
            "BodyQC", parent=base["Normal"], fontName="Helvetica", fontSize=9.3, leading=12.5,
            textColor=colors.HexColor("#222222"), leftIndent=6, spaceAfter=2,
        )
        st_muted = ParagraphStyle(
            "MutedQC", parent=base["Normal"], fontName="Helvetica", fontSize=9.3, leading=12.5,
            textColor=colors.HexColor("#555555"), spaceAfter=4,
        )
        st_mono_ok = ParagraphStyle(
            "MonoOK", parent=base["Normal"], fontName="Courier", fontSize=7.4, leading=10.5,
            textColor=colors.HexColor("#1B8A34"),
        )
        st_mono_warn = ParagraphStyle(
            "MonoWarn", parent=base["Normal"], fontName="Courier", fontSize=7.4, leading=10.5,
            textColor=colors.HexColor("#D86C00"),
        )
        st_mono_crit = ParagraphStyle(
            "MonoCrit", parent=base["Normal"], fontName="Courier-Bold", fontSize=7.4, leading=10.5,
            textColor=colors.HexColor("#C62828"),
        )

        def esc(txt: str) -> str:
            return txt.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

        def section_bar(title: str, hex_col: str):
            col = colors.HexColor(hex_col)
            bg = colors.Color(col.red, col.green, col.blue, alpha=0.12)
            st = ParagraphStyle(
                "Sec", parent=base["Normal"], fontName="Helvetica-Bold", fontSize=11.5,
                textColor=col, leading=15,
            )
            t = Table([[Paragraph(esc(title), st)]], colWidths=[content_w])
            t.setStyle(
                TableStyle(
                    [
                        ("BACKGROUND", (0, 0), (-1, -1), bg),
                        ("LINEBEFORE", (0, 0), (0, -1), 4, col),
                        ("LEFTPADDING", (0, 0), (-1, -1), 10),
                        ("TOPPADDING", (0, 0), (-1, -1), 5),
                        ("BOTTOMPADDING", (0, 0), (-1, -1), 5),
                    ]
                )
            )
            return t

        story = []
        now_str = datetime.datetime.now().strftime("%d/%m/%Y %H:%M")
        story.append(Paragraph(esc(f"Relatório Técnico de QC — {batch_name}"), st_title))
        story.append(Paragraph(esc(f"Gerado em {now_str}  •  {len(ordered)} episódios analisados"), st_sub))

        # Summary cards
        crit_count = sum(1 for r in ordered if r.has_critical)
        att_count = sum(1 for r in ordered if r.has_attention)
        sub_count = sum(len(r.subtitle_typos) + len(r.ai_subtitle_issues) for r in ordered)
        ok_count = len(ordered) - crit_count

        cards_def = [
            ("CRÍTICOS", str(crit_count), "#C62828" if crit_count > 0 else "#1B8A34"),
            ("ATENÇÃO", str(att_count), "#D86C00" if att_count > 0 else "#1B8A34"),
            ("LEGENDAS", str(sub_count), "#1565C0" if sub_count > 0 else "#1B8A34"),
            ("APROVADOS", f"{ok_count}/{len(ordered)}", "#1B8A34"),
        ]
        card_cells = []
        card_styles = [
            ("VALIGN", (0, 0), (-1, -1), "MIDDLE"),
            ("TOPPADDING", (0, 0), (-1, -1), 7),
            ("BOTTOMPADDING", (0, 0), (-1, -1), 7),
            ("LEFTPADDING", (0, 0), (-1, -1), 8),
        ]
        for i, (lbl, val, hx) in enumerate(cards_def):
            c = colors.HexColor(hx)
            card_cells.append(
                Paragraph(
                    f'<font size="8" color="#555555"><b>{lbl}</b></font><br/>'
                    f'<font size="15" color="{hx}"><b>{val}</b></font>',
                    base["Normal"],
                )
            )
            card_styles.append(("BACKGROUND", (i, 0), (i, 0), colors.Color(c.red, c.green, c.blue, alpha=0.10)))
            card_styles.append(("BOX", (i, 0), (i, 0), 0.8, colors.Color(c.red, c.green, c.blue, alpha=0.45)))

        card_tbl = Table([card_cells], colWidths=[content_w / 4.0] * 4)
        card_tbl.setStyle(TableStyle(card_styles))
        story.append(card_tbl)
        story.append(Spacer(1, 14))

        # 1. Critical
        story.append(section_bar("1. Erros Críticos (Vídeo & Áudio)", "#C62828"))
        story.append(Spacer(1, 6))
        critical_eps = [r for r in ordered if r.has_critical]
        if not critical_eps:
            story.append(Paragraph("Nenhum erro crítico encontrado no lote.", st_muted))
        else:
            for ep in critical_eps:
                story.append(
                    Paragraph(esc(f"{ep.file_name}  ({ep.duration:.1f}s | {ep.fps:.2f} fps)"), st_ep)
                )
                for mp in ep.media_pending:
                    story.append(Paragraph(esc(f"• [MEDIA PENDING] {mp.start} → {mp.end} — {mp.detail}"), st_red))
                for blk in ep.black_frames:
                    story.append(Paragraph(esc(f"• [BLACK] {blk.start} → {blk.end} — {blk.detail}"), st_red))
                for fl in ep.flash_frames:
                    story.append(Paragraph(esc(f"• [FLASH FRAME] {fl.tc} (frame {fl.frame}) — {fl.reason}"), st_red))
                for ai in ep.ai_audio_issues:
                    if "CRÍTICO" in ai.severity.upper() or "CRITICO" in ai.severity.upper():
                        story.append(Paragraph(esc(f"• [ÁUDIO] {ai.tc} — {ai.detail}"), st_red))
        story.append(Spacer(1, 10))

        # 2. Attention
        story.append(section_bar("2. Pontos de Atenção (Silêncios / Sem Diálogo / Cor)", "#D86C00"))
        story.append(Spacer(1, 6))
        att_eps = [r for r in ordered if r.has_attention]
        if not att_eps:
            story.append(Paragraph("Nenhum ponto de atenção detectado.", st_muted))
        else:
            for ep in att_eps:
                tag = ep.file_name
                for s in ep.silences:
                    story.append(Paragraph(esc(f"• {tag} [{s.start} → {s.end}] {s.kind}: {s.detail}"), st_body))
                for md in ep.missing_dialogue:
                    story.append(Paragraph(esc(f"• {tag} [{md.start} → {md.end}] {md.detail}"), st_body))
                for ai in ep.ai_audio_issues:
                    if "CRÍTICO" not in ai.severity.upper() and "CRITICO" not in ai.severity.upper():
                        story.append(Paragraph(esc(f"• {tag} [{ai.tc}] Áudio: {ai.detail}"), st_body))
                for c in ep.color_suspects:
                    story.append(
                        Paragraph(
                            esc(f"• {tag} [{c.start} → {c.end}] Suspeita de cor/Log — Shot {c.shot} (Y02={int(c.y02)}, C={int(c.contrast)})"),
                            st_body,
                        )
                    )
        story.append(Spacer(1, 10))

        # 3. Subtitles
        story.append(section_bar("3. Revisão de Legendas (Áudio × Roteiro × Ortografia)", "#1565C0"))
        story.append(Spacer(1, 6))
        sub_eps = [r for r in ordered if r.has_sub_typos]
        if not sub_eps:
            story.append(Paragraph("Nenhum erro de legenda detectado.", st_muted))
        else:
            for ep in sub_eps:
                story.append(Paragraph(esc(ep.file_name), st_ep))
                for ai_sub in ep.ai_subtitle_issues:
                    story.append(Paragraph(esc(f"• [{ai_sub.tc}] {ai_sub.detail}"), st_body))
                for st in ep.subtitle_typos:
                    story.append(Paragraph(esc(f'• [{st.tc}] "{st.text}" — {st.note}'), st_body))
        story.append(Spacer(1, 10))

        # 4. Visual Evidence
        visual_eps = [
            r for r in ordered
            if (r.has_critical or r.color_suspects) and r.suspects_image_path and os.path.isfile(r.suspects_image_path)
        ]
        if visual_eps:
            story.append(section_bar("4. Evidências Visuais (Frames Suspeitos)", "#3F4258"))
            story.append(Spacer(1, 6))
            from PIL import Image as PILImage

            for ep in visual_eps:
                try:
                    with PILImage.open(ep.suspects_image_path) as im:
                        iw, ih = im.size
                    draw_w = content_w
                    draw_h = min(300.0, draw_w * (ih / max(1, iw)))
                    final_w = draw_h * (iw / max(1, ih))
                    story.append(Paragraph(esc(f"{ep.file_name} — Frames sinalizados:"), st_ep))
                    story.append(RLImage(ep.suspects_image_path, width=min(content_w, final_w), height=draw_h))
                    story.append(Spacer(1, 8))
                except Exception:
                    continue

        # 5. Episode table
        sec_num = 5 if visual_eps else 4
        story.append(section_bar(f"{sec_num}. Resumo por Episódio", "#444444"))
        story.append(Spacer(1, 5))
        story.append(
            Paragraph(
                "Legenda: MP = Media Pending/Offline  •  BLK = Black no export  •  FLSH = Frame piscando  •  SIL = Silêncio  •  COR = Suspeita de cor/Log  •  LEG = Erro de legenda",
                ParagraphStyle("Leg", parent=base["Normal"], fontSize=8, textColor=colors.HexColor("#555555"), spaceAfter=5),
            )
        )
        for ep in ordered:
            if ep.has_critical:
                status, st_row = "CRÍTICO", st_mono_crit
            elif ep.has_attention or ep.has_sub_typos:
                status, st_row = "ATENÇÃO", st_mono_warn
            else:
                status, st_row = "OK", st_mono_ok
            total_leg = len(ep.subtitle_typos) + len(ep.ai_subtitle_issues)
            line = (
                f"{ep.file_name:<16} | {ep.width}x{ep.height} {ep.fps:5.2f}fps {ep.duration:5.1f}s | "
                f"MP:{len(ep.media_pending)} BLK:{len(ep.black_frames)} FLSH:{len(ep.flash_frames)} "
                f"SIL:{len(ep.silences)} COR:{len(ep.color_suspects)} LEG:{total_leg} | {status}"
            )
            story.append(Paragraph(esc(line).replace(" ", "&nbsp;"), st_row))

        doc.build(story, onFirstPage=_footer, onLaterPages=_footer)
        return os.path.isfile(pdf_path)
