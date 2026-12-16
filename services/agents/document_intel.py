"""Zero-dependency Document Intelligence, MinIO S3 Archival & Hybrid RRF Search.

Supports extracting structured Markdown + outlines from:
- Office Open XML: .docx, .xlsx, .pptx
- OpenDocument: .odt
- Web & tabular: .html, .htm, .csv, .md, .txt, .json
- PDF: pure-Python FlateDecode + Tj/TJ text extraction (flags scanned PDFs as needs_ocr)

Also provides:
- Pure-stdlib AWS Signature Version 4 upload to MinIO S3 (`upload_to_minio_s3`)
- Hybrid Lexical + Character 3-gram Vector Cosine Reciprocal Rank Fusion (RRF) search
"""

from __future__ import annotations

import csv
import hashlib
import hmac
import io
import math
import os
import re
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
import zlib
from collections import Counter
from datetime import datetime, timezone
from html.parser import HTMLParser
from typing import Any, Dict, List, Optional
from urllib.parse import quote, urlparse

MINIO_ENDPOINT = os.environ.get("MINIO_ENDPOINT", "").strip().rstrip("/")
MINIO_ACCESS_KEY = os.environ.get("MINIO_ACCESS_KEY", "minio_admin").strip()
MINIO_SECRET_KEY = os.environ.get("MINIO_SECRET_KEY", "minio_password").strip()
MINIO_BUCKET = os.environ.get("MINIO_BUCKET", "sarrera-agents").strip()


class _MarkdownHTMLParser(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self._skip_depth = 0
        self._lines: List[str] = []
        self._buf: List[str] = []
        self._heading_level = 0

    def handle_starttag(self, tag: str, attrs: Any) -> None:
        t = tag.lower()
        if t in ("script", "style", "noscript"):
            self._skip_depth += 1
            return
        if self._skip_depth > 0:
            return
        if t in ("h1", "h2", "h3", "h4", "h5", "h6"):
            self._flush()
            self._heading_level = int(t[1])
        elif t in ("p", "div", "li", "tr", "br", "section", "article"):
            self._flush()
            if t == "li":
                self._buf.append("- ")

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t in ("script", "style", "noscript"):
            self._skip_depth = max(0, self._skip_depth - 1)
            return
        if self._skip_depth > 0:
            return
        if t in ("h1", "h2", "h3", "h4", "h5", "h6", "p", "div", "li", "tr"):
            self._flush()
            self._heading_level = 0

    def handle_data(self, data: str) -> None:
        if self._skip_depth == 0 and data:
            self._buf.append(data)

    def _flush(self) -> None:
        txt = re.sub(r"\s+", " ", "".join(self._buf)).strip()
        self._buf.clear()
        if not txt:
            return
        if self._heading_level > 0:
            self._lines.append(f"{'#' * self._heading_level} {txt}")
        else:
            self._lines.append(txt)

    def to_markdown(self) -> str:
        self._flush()
        return "\n\n".join(self._lines)


def _tag_is(el: ET.Element, name: str) -> bool:
    return el.tag == name or el.tag.endswith(f"}}{name}")


def _extract_docx(raw_bytes: bytes) -> str:
    with zipfile.ZipFile(io.BytesIO(raw_bytes)) as zf:
        xml_bytes = zf.read("word/document.xml")
    root = ET.fromstring(xml_bytes)
    lines: List[str] = []
    for p in root.iter():
        if _tag_is(p, "p"):
            heading_lvl = 0
            texts: List[str] = []
            for el in p.iter():
                if _tag_is(el, "pStyle"):
                    for k, v in el.attrib.items():
                        if k.endswith("}val") or k == "val":
                            m = re.match(r"Heading([1-6])", str(v), re.IGNORECASE)
                            if m:
                                heading_lvl = int(m.group(1))
                elif _tag_is(el, "t") and el.text:
                    texts.append(el.text)
            line = "".join(texts).strip()
            if line:
                if heading_lvl > 0:
                    lines.append(f"{'#' * heading_lvl} {line}")
                else:
                    lines.append(line)
    return "\n\n".join(lines)


def _col_index(cell_ref: str) -> int:
    letters = "".join(ch for ch in cell_ref if ch.isalpha()).upper()
    idx = 0
    for ch in letters:
        idx = idx * 26 + (ord(ch) - ord("A") + 1)
    return max(0, idx - 1)


def _extract_xlsx(raw_bytes: bytes) -> str:
    with zipfile.ZipFile(io.BytesIO(raw_bytes)) as zf:
        shared: List[str] = []
        if "xl/sharedStrings.xml" in zf.namelist():
            s_root = ET.fromstring(zf.read("xl/sharedStrings.xml"))
            for si in s_root.iter():
                if _tag_is(si, "si"):
                    parts = [t.text for t in si.iter() if _tag_is(t, "t") and t.text]
                    shared.append("".join(parts))

        sheet_names = [n for n in zf.namelist() if re.match(r"xl/worksheets/sheet\d+\.xml$", n)]
        sheet_names.sort(key=lambda n: int(re.search(r"(\d+)", n).group(1)))

        sections: List[str] = []
        for s_idx, sname in enumerate(sheet_names, start=1):
            s_root = ET.fromstring(zf.read(sname))
            rows_out: List[List[str]] = []
            for row_el in s_root.iter():
                if _tag_is(row_el, "row"):
                    row_cells: Dict[int, str] = {}
                    for c_el in row_el:
                        if not _tag_is(c_el, "c"):
                            continue
                        ref = c_el.attrib.get("r", "")
                        ctype = c_el.attrib.get("t", "")
                        val = ""
                        for child in c_el:
                            if _tag_is(child, "v") and child.text is not None:
                                if ctype == "s":
                                    try:
                                        val = shared[int(child.text)]
                                    except Exception:
                                        val = child.text
                                else:
                                    val = child.text
                            elif _tag_is(child, "is"):
                                val = "".join(t.text for t in child.iter() if _tag_is(t, "t") and t.text)
                        cidx = _col_index(ref) if ref else len(row_cells)
                        row_cells[cidx] = val.replace("|", "\\|").strip()
                    if row_cells:
                        width = max(row_cells.keys()) + 1
                        rows_out.append([row_cells.get(i, "") for i in range(width)])
            if rows_out:
                max_cols = max(len(r) for r in rows_out)
                norm = [r + [""] * (max_cols - len(r)) for r in rows_out]
                md_lines = [f"## Sheet {s_idx}", ""]
                md_lines.append("| " + " | ".join(norm[0]) + " |")
                md_lines.append("| " + " | ".join(["---"] * max_cols) + " |")
                for r in norm[1:]:
                    md_lines.append("| " + " | ".join(r) + " |")
                sections.append("\n".join(md_lines))
        return "\n\n".join(sections)


def _extract_pptx(raw_bytes: bytes) -> str:
    with zipfile.ZipFile(io.BytesIO(raw_bytes)) as zf:
        slides = [n for n in zf.namelist() if re.match(r"ppt/slides/slide\d+\.xml$", n)]
        slides.sort(key=lambda n: int(re.search(r"(\d+)", n).group(1)))
        sections: List[str] = []
        for idx, sname in enumerate(slides, start=1):
            root = ET.fromstring(zf.read(sname))
            texts = [el.text.strip() for el in root.iter() if _tag_is(el, "t") and el.text and el.text.strip()]
            body = "\n".join(f"- {t}" for t in texts) if texts else "(empty slide)"
            sections.append(f"## Slide {idx}\n\n{body}")
        return "\n\n".join(sections)


def _extract_odt(raw_bytes: bytes) -> str:
    with zipfile.ZipFile(io.BytesIO(raw_bytes)) as zf:
        root = ET.fromstring(zf.read("content.xml"))
    lines: List[str] = []
    for el in root.iter():
        if _tag_is(el, "h"):
            txt = "".join(el.itertext()).strip()
            if txt:
                lines.append(f"## {txt}")
        elif _tag_is(el, "p"):
            txt = "".join(el.itertext()).strip()
            if txt:
                lines.append(txt)
    return "\n\n".join(lines)


def _extract_csv(raw_bytes: bytes) -> str:
    text = raw_bytes.decode("utf-8", errors="replace")
    rows = list(csv.reader(io.StringIO(text)))
    if not rows:
        return ""
    width = max(len(r) for r in rows)
    norm = [[c.replace("|", "\\|").strip() for c in r] + [""] * (width - len(r)) for r in rows]
    lines = [
        "| " + " | ".join(norm[0]) + " |",
        "| " + " | ".join(["---"] * width) + " |",
    ]
    for r in norm[1:]:
        lines.append("| " + " | ".join(r) + " |")
    return "\n".join(lines)


def _unescape_pdf_literal(raw: bytes) -> str:
    out = bytearray()
    i = 0
    n = len(raw)
    while i < n:
        b = raw[i]
        if b == 92 and i + 1 < n:  # backslash
            nxt = raw[i + 1]
            if nxt == ord("n"):
                out.append(10)
            elif nxt == ord("r"):
                out.append(13)
            elif nxt == ord("t"):
                out.append(9)
            elif nxt in (ord("("), ord(")"), 92):
                out.append(nxt)
            else:
                out.append(nxt)
            i += 2
            continue
        out.append(b)
        i += 1
    return out.decode("latin-1", errors="replace")


def _extract_pdf_text(raw_bytes: bytes) -> str:
    """Pure-Python PDF text extractor scanning uncompressed & FlateDecode content streams."""
    chunks: List[bytes] = [raw_bytes]
    for m in re.finditer(rb"stream[\r\n]+(.*?)[\r\n]*endstream", raw_bytes, re.DOTALL):
        stream_data = m.group(1)
        try:
            chunks.append(zlib.decompress(stream_data))
        except Exception:
            pass

    extracted: List[str] = []
    for chunk in chunks:
        # Match (literal) Tj or [(literal)...] TJ inside BT...ET blocks or streams
        for tj in re.finditer(rb"\(([^()]*|\\[()])*\)\s*Tj", chunk):
            lit = tj.group(0).rsplit(b")", 1)[0][1:]
            txt = _unescape_pdf_literal(lit).strip()
            if txt:
                extracted.append(txt)
        for arr in re.finditer(rb"\[(.*?)\]\s*TJ", chunk, re.DOTALL):
            parts = []
            for item in re.finditer(rb"\(([^()]*|\\[()])*\)", arr.group(1)):
                parts.append(_unescape_pdf_literal(item.group(0)[1:-1]))
            joined = "".join(parts).strip()
            if joined:
                extracted.append(joined)

    # Deduplicate adjacent identical fragments and keep printable text
    clean = " ".join(extracted)
    clean = re.sub(r"[^\x20-\x7E\u00A0-\u024F\n]+", " ", clean)
    clean = re.sub(r"\s+", " ", clean).strip()
    return clean


def extract_document(filename: str, raw_bytes: bytes) -> Dict[str, Any]:
    """Extract Markdown content & OCR requirement flag from binary or text uploads."""
    ext = os.path.splitext((filename or "").lower())[1].lstrip(".")
    fmt = ext or "txt"
    needs_ocr = False

    if fmt == "docx":
        md = _extract_docx(raw_bytes)
    elif fmt == "xlsx":
        md = _extract_xlsx(raw_bytes)
    elif fmt == "pptx":
        md = _extract_pptx(raw_bytes)
    elif fmt == "odt":
        md = _extract_odt(raw_bytes)
    elif fmt in ("html", "htm"):
        parser = _MarkdownHTMLParser()
        parser.feed(raw_bytes.decode("utf-8", errors="replace"))
        md = parser.to_markdown()
    elif fmt == "csv":
        md = _extract_csv(raw_bytes)
    elif fmt == "pdf":
        txt = _extract_pdf_text(raw_bytes)
        if len(txt) < 20:
            needs_ocr = True
            md = f"# {filename}\n\n> [needs_ocr: true] Scanned or image-only PDF ({len(raw_bytes)} bytes); no extractable text layer found."
        else:
            md = f"# {filename}\n\n{txt}"
    else:
        md = raw_bytes.decode("utf-8", errors="replace")

    return {
        "markdown": md.strip() or f"# {filename}\n\n(empty document)",
        "format": fmt,
        "needs_ocr": needs_ocr,
        "char_count": len(md),
    }


# ==============================================================================
# CHUNKING & HYBRID RRF SEARCH (LEXICAL + CHARACTER 3-GRAM VECTOR COSINE)
# ==============================================================================

def chunk_markdown(content: str, outline: List[Dict[str, Any]], max_chars: int = 800) -> List[Dict[str, Any]]:
    """Split a Markdown document along outline section boundaries into search chunks."""
    lines = (content or "").splitlines()
    if not lines:
        return []
    if not outline:
        outline = [{"index": 0, "title": "Document", "start_line": 1, "end_line": len(lines)}]

    chunks: List[Dict[str, Any]] = []
    for sec in outline:
        sec_idx = int(sec.get("index", 0))
        sec_title = str(sec.get("title") or f"Section {sec_idx}")
        start = max(1, int(sec.get("start_line", 1)))
        end = min(len(lines), int(sec.get("end_line", len(lines))))
        sec_text = "\n".join(lines[start - 1 : end]).strip()
        if not sec_text:
            continue
        for pos in range(0, len(sec_text), max_chars):
            part = sec_text[pos : pos + max_chars].strip()
            if part:
                chunks.append({
                    "section_index": sec_idx,
                    "section_title": sec_title,
                    "text": part,
                })
    return chunks


def _tokenize(text: str) -> List[str]:
    return re.findall(r"[a-z0-9\u00e0-\u00fc]{2,}", (text or "").lower())


def _trigram_vec(text: str) -> Counter:
    cleaned = re.sub(r"\s+", " ", (text or "").lower()).strip()
    if len(cleaned) < 3:
        return Counter({cleaned: 1}) if cleaned else Counter()
    return Counter(cleaned[i : i + 3] for i in range(len(cleaned) - 2))


def _cosine_sim(a: Counter, b: Counter) -> float:
    if not a or not b:
        return 0.0
    common = set(a.keys()) & set(b.keys())
    if not common:
        return 0.0
    dot = sum(a[k] * b[k] for k in common)
    norm_a = math.sqrt(sum(v * v for v in a.values()))
    norm_b = math.sqrt(sum(v * v for v in b.values()))
    if norm_a == 0.0 or norm_b == 0.0:
        return 0.0
    return dot / (norm_a * norm_b)


def hybrid_search_chunks(query: str, chunks: List[Dict[str, Any]], top_k: int = 6) -> List[Dict[str, Any]]:
    """Fuse Lexical TF-IDF/BM25-style ranking and character 3-gram cosine similarity via RRF."""
    q = (query or "").strip()
    if not q or not chunks:
        return []

    q_tokens = _tokenize(q)
    q_vec = _trigram_vec(q)
    n_docs = len(chunks)

    # Document frequency across chunks for lexical IDF weighting
    doc_freq: Counter = Counter()
    chunk_tokens: List[Counter] = []
    for ch in chunks:
        toks = Counter(_tokenize(f"{ch.get('section_title', '')} {ch.get('text', '')}"))
        chunk_tokens.append(toks)
        for t in toks.keys():
            doc_freq[t] += 1

    scored: List[Dict[str, Any]] = []
    for idx, ch in enumerate(chunks):
        toks = chunk_tokens[idx]
        lex = 0.0
        for qt in q_tokens:
            tf = toks.get(qt, 0)
            if tf > 0:
                idf = math.log(1.0 + (n_docs - doc_freq[qt] + 0.5) / (doc_freq[qt] + 0.5))
                lex += (tf / (tf + 1.2)) * max(0.2, idf)

        vec = _cosine_sim(q_vec, _trigram_vec(f"{ch.get('section_title', '')} {ch.get('text', '')}"))
        if lex > 0.0 or vec > 0.05:
            scored.append({
                "idx": idx,
                "chunk": ch,
                "lexical_score": round(lex, 4),
                "vector_score": round(vec, 4),
            })

    if not scored:
        return []

    by_lex = sorted(scored, key=lambda x: x["lexical_score"], reverse=True)
    by_vec = sorted(scored, key=lambda x: x["vector_score"], reverse=True)
    lex_rank = {item["idx"]: rank for rank, item in enumerate(by_lex, start=1)}
    vec_rank = {item["idx"]: rank for rank, item in enumerate(by_vec, start=1)}

    results: List[Dict[str, Any]] = []
    for item in scored:
        i = item["idx"]
        rrf = (1.0 / (60.0 + lex_rank[i])) + (1.0 / (60.0 + vec_rank[i]))
        ch = item["chunk"]
        results.append({
            "document_id": ch.get("document_id"),
            "document_title": ch.get("document_title"),
            "section_index": ch.get("section_index", 0),
            "section_title": ch.get("section_title", ""),
            "snippet": str(ch.get("text", ""))[:320],
            "score": round(rrf, 6),
            "lexical_score": item["lexical_score"],
            "vector_score": item["vector_score"],
        })

    results.sort(key=lambda r: r["score"], reverse=True)
    return results[: max(1, min(25, int(top_k)))]


# ==============================================================================
# MINIO S3 ARCHIVAL (PURE-STDLIB AWS SIGV4)
# ==============================================================================

def _sign_hmac(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode("utf-8"), hashlib.sha256).digest()


def _sigv4_put(endpoint: str, path: str, body: bytes, content_type: str, access_key: str, secret_key: str) -> int:
    parsed = urlparse(endpoint)
    host = parsed.netloc
    now = datetime.now(timezone.utc)
    amz_date = now.strftime("%Y%m%dT%H%M%SZ")
    date_stamp = now.strftime("%Y%m%d")
    region = "us-east-1"
    service = "s3"

    payload_hash = hashlib.sha256(body).hexdigest()
    canonical_uri = quote(path, safe="/-_.~")
    canonical_headers = (
        f"host:{host}\n"
        f"x-amz-content-sha256:{payload_hash}\n"
        f"x-amz-date:{amz_date}\n"
    )
    signed_headers = "host;x-amz-content-sha256;x-amz-date"
    canonical_request = "\n".join([
        "PUT",
        canonical_uri,
        "",
        canonical_headers,
        signed_headers,
        payload_hash,
    ])
    scope = f"{date_stamp}/{region}/{service}/aws4_request"
    string_to_sign = "\n".join([
        "AWS4-HMAC-SHA256",
        amz_date,
        scope,
        hashlib.sha256(canonical_request.encode("utf-8")).hexdigest(),
    ])
    k_date = _sign_hmac(("AWS4" + secret_key).encode("utf-8"), date_stamp)
    k_region = _sign_hmac(k_date, region)
    k_service = _sign_hmac(k_region, service)
    k_signing = _sign_hmac(k_service, "aws4_request")
    signature = hmac.new(k_signing, string_to_sign.encode("utf-8"), hashlib.sha256).hexdigest()

    auth_header = (
        f"AWS4-HMAC-SHA256 Credential={access_key}/{scope}, "
        f"SignedHeaders={signed_headers}, Signature={signature}"
    )
    req = urllib.request.Request(
        f"{endpoint}{canonical_uri}",
        data=body,
        method="PUT",
        headers={
            "Host": host,
            "Content-Type": content_type,
            "x-amz-date": amz_date,
            "x-amz-content-sha256": payload_hash,
            "Authorization": auth_header,
        },
    )
    with urllib.request.urlopen(req, timeout=5.0) as resp:
        return resp.status


def upload_to_minio_s3(object_key: str, raw_bytes: bytes, content_type: str = "application/octet-stream") -> Optional[str]:
    """Archive uploaded binary bytes to MinIO S3 (fail-soft if MinIO is unconfigured)."""
    if not MINIO_ENDPOINT:
        return None
    bucket = MINIO_BUCKET or "sarrera-agents"
    try:
        try:
            _sign_status = _sigv4_put(MINIO_ENDPOINT, f"/{bucket}", b"", "application/octet-stream", MINIO_ACCESS_KEY, MINIO_SECRET_KEY)
            _ = _sign_status
        except urllib.error.HTTPError as he:
            if he.code not in (200, 409):
                raise
        key_clean = object_key.lstrip("/")
        _sigv4_put(MINIO_ENDPOINT, f"/{bucket}/{key_clean}", raw_bytes, content_type, MINIO_ACCESS_KEY, MINIO_SECRET_KEY)
        return f"s3://{bucket}/{key_clean}"
    except Exception:
        return None
