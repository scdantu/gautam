"""Project Gautam as an MCP server, so Claude can search and manage your paper library."""
from __future__ import annotations

import json

import functools
import threading

from mcp.server.fastmcp import FastMCP

from . import tools
from .library import Library, log

INSTRUCTIONS = """\
Project Gautam is Sarath's personal library of research papers (full text plus abstracts, indexed locally).
Work in two layers, and label which layer each statement comes from:
1. Library first: call search_papers (several narrow queries beat one broad one) and answer from the returned
   passages, citing [citekey, page]. Passages marked [abstract only] come from an abstract, not the full paper:
   say so when a claim rests on one.
2. Then fill gaps: add well-known work you know that the library lacks (classic papers, recent preprints),
   checking each with PubMed or web search when those tools are available, and mark it "not in library".
   Never present a reference you have not seen in the library or verified with a tool as checked.
- Say plainly when the library has nothing relevant. Flag any passage marked RETRACTED.
- search_papers checks for a few new PDFs itself. For many new files call update_library (in batches).
- One-page summary: get_paper_text, fill its summary_template from the text only, then save_summary.
- For a manuscript or grant: export_bib. To check a reference list: verify_bib. To complete a
  reference list from a .bib: fetch_missing (free legal copies only; the rest become a list of library links).
"""

mcp = FastMCP("gautam", instructions=INSTRUCTIONS)
_lib: Library | None = None
_lock = threading.RLock()  # one database connection: one tool call at a time (and the warm-up)


def lib() -> Library:
    global _lib
    with _lock:
        if _lib is None:
            _lib = Library()
    return _lib


def locked(fn):
    """Run a tool while holding the library lock (the warm-up may still be running)."""
    @functools.wraps(fn)
    def run(*args, **kwargs):
        with _lock:
            return fn(*args, **kwargs)
    return run


def _warm_up() -> None:
    """Load the model and fingerprints at start-up, so the first real search is quick."""
    try:
        with _lock:
            lib().search("protein dynamics", k=1)
        log("warm-up done: model and fingerprints loaded")
    except Exception as e:  # never block the server
        log(f"warm-up skipped: {e}")


def _excerpt(text: str, max_chars: int) -> str:
    if max_chars <= 0 or len(text) <= max_chars:
        return text
    cut = text[:max_chars].rsplit(" ", 1)[0]
    return cut + " …"


def _fmt_hits(hits: list[dict], max_chars: int = 900) -> str:
    if not hits:
        return "No matching passages in the library."
    out = []
    for i, h in enumerate(hits, 1):
        flag = ("  **RETRACTED**" if h["retracted"] else "") + ("  [abstract only]" if h.get("abstract_only") else "")
        sec = f" · {h['section']}" if h["section"] else ""
        where = f", p.{h['page']}" if h["page"] else ""
        out.append(f"[{i}] [{h['citekey']}{where}] {h['title']} ({h['year']}){flag}\n"
                   f"    DOI: {h['doi'] or 'none'}{sec}\n    {_excerpt(h['text'], max_chars)}")
    return "\n\n".join(out)


@mcp.tool()
@locked
def search_papers(query: str, k: int = 8, year_from: int | None = None, year_to: int | None = None,
                  per_paper: int = 1, full: bool = False) -> str:
    """Find the passages in the local paper library that best answer a question.
    Combines meaning-based and exact-keyword search. Returns excerpts with [citekey, page].
    per_paper=1 (default) gives k different papers; raise it to see more passages from the same paper.
    full=True returns whole passages instead of ~150-word excerpts (or use get_paper_text)."""
    with _lock:
        hits = lib().search(query, k=k, year_from=year_from, year_to=year_to, per_paper=per_paper)
    return _fmt_hits(hits, 0 if full else 900)


@mcp.tool()
@locked
def update_library(limit: int = 25, workers: int = 4) -> str:
    """Index new, changed, moved or deleted PDFs, reading `workers` PDFs in parallel.
    Works in batches of `limit` files; call again if more remain."""
    return lib().update(limit=limit, workers=workers).summary()


@mcp.tool()
@locked
def library_status() -> str:
    """How many papers and passages are indexed, how many are waiting, and where things are stored."""
    L = lib()
    todo, gone, dirs = L.scan()
    s = L.store.stats()
    s.update({"waiting_to_index": len(todo), "to_remove": len(gone), "folders": dirs,
              "summaries": len(list(L.cfg.summaries_dir.glob("*.md")))})
    return json.dumps(s, indent=2)


@mcp.tool()
@locked
def list_papers(title_contains: str = "", limit: int = 50) -> str:
    """List papers in the library (citekey, year, title), optionally filtered by words in the title."""
    rows = [r for r in lib().store.all_papers()
            if title_contains.lower() in (r["title"] or "").lower()][:limit]
    return "\n".join(f"{r['citekey']} | {r['year']} | {r['title']} | {r['doi'] or 'no DOI'}"
                     + (" | RETRACTED" if r["retracted"] else "") for r in rows) or "No papers found."


@mcp.tool()
@locked
def get_paper(ref: str) -> str:
    """Details of one paper (by citekey, DOI or title words), including its summary if one exists."""
    card = tools.paper_card(lib(), ref)
    if card is None:
        return f"No paper matching '{ref}'."
    if card["summary_file"]:
        card["summary"] = open(card["summary_file"]).read()
    return json.dumps(card, indent=2)


@mcp.tool()
@locked
def get_paper_text(ref: str, start: int = 0, max_chars: int = 80000) -> str:
    """Full text of one paper (by citekey, DOI or title), plus the one-page summary template.
    If 'more' is true, call again with start = start + max_chars."""
    t = tools.paper_text(lib(), ref, max_chars=max_chars, start=start)
    return json.dumps(t, indent=1) if t else f"No paper matching '{ref}'."


@mcp.tool()
@locked
def save_summary(ref: str, markdown: str) -> str:
    """Save a one-page summary (markdown) for a paper. Overwrites any earlier summary."""
    out = tools.save_summary(lib(), ref, markdown)
    return f"Saved to {out}" if out else f"No paper matching '{ref}'."


@mcp.tool()
@locked
def export_bib(refs: list[str] | None = None, file_name: str | None = None) -> str:
    """Write BibTeX for the given papers (citekeys, DOIs or titles), or the whole library if refs is empty."""
    r = tools.export_bib(lib(), refs, file_name)
    head = f"Wrote {r['n']} entries to {r['file']}."
    if r["not_found"]:
        head += f"\nNot in library: {', '.join(r['not_found'])}"
    if r["unverified_details"]:
        head += f"\nDetails not checked against Crossref (check by hand): {', '.join(r['unverified_details'])}"
    if r["retracted"]:
        head += f"\nRETRACTED: {', '.join(r['retracted'])}"
    return head + "\n\n" + r["bibtex"][:20000]


@mcp.tool()
@locked
def verify_bib(bib_path: str) -> str:
    """Check every reference in a .bib file against Crossref: fake or broken DOIs, missing DOIs,
    title/year/author mismatches and retractions. Writes a report and a corrected copy (*.checked.bib)."""
    r = tools.verify_bib(lib(), bib_path)
    return json.dumps(r, indent=1)[:30000]


@mcp.tool()
@locked
def fetch_missing(bib_path: str) -> str:
    """For each reference in a .bib file that is not in the library, download a free legal PDF
    (arXiv, Unpaywall, Europe PMC) into the inbox and index it. Others go on a to-download list with library links."""
    return json.dumps(tools.fetch_missing(lib(), bib_path), indent=1)


@mcp.tool()
@locked
def refresh_metadata(only_missing: bool = True) -> str:
    """Fill in paper details from Crossref, or with only_missing=False re-check all papers (catches new retractions)."""
    return lib().refresh_metadata(only_missing=only_missing)


def main(argv=None) -> None:
    """Start the server.

    No arguments: local mode for Claude Desktop / Claude Code / Codex (talks over stdin/stdout).
    --http: web mode for ChatGPT, at http://127.0.0.1:PORT/<secret>/mcp. Put a tunnel (cloudflared,
    ngrok) in front of it; the secret path keeps strangers out, so treat the address like a password.
    """
    import argparse
    import os
    import secrets

    ap = argparse.ArgumentParser(prog="gautam-mcp")
    ap.add_argument("--http", action="store_true", help="serve over HTTP (for ChatGPT) instead of stdio")
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--host", default="127.0.0.1", help="keep 127.0.0.1 and use a tunnel; never expose directly")
    ap.add_argument("--public-host", action="append", default=[],
                    help="the tunnel's host name, e.g. abc-123.trycloudflare.com (repeatable); requests for "
                         "any other name are refused")
    a = ap.parse_args(argv)
    log("Project Gautam MCP server starting")
    threading.Thread(target=_warm_up, daemon=True).start()
    if not a.http:
        mcp.run()
        return
    token = os.environ.get("GAUTAM_TOKEN") or lib().cfg.raw.get("server", {}).get("token")
    if not token:
        token_file = lib().cfg.data_dir / "server_token.txt"
        if token_file.exists():
            token = token_file.read_text().strip()
        else:
            token = secrets.token_urlsafe(24)
            token_file.write_text(token + "\n")
            token_file.chmod(0o600)
    mcp.settings.host, mcp.settings.port = a.host, a.port
    if a.public_host:
        from mcp.server.transport_security import TransportSecuritySettings

        hosts = [h.removeprefix("https://").removeprefix("http://").rstrip("/") for h in a.public_host]
        mcp.settings.transport_security = TransportSecuritySettings(
            enable_dns_rebinding_protection=True,
            allowed_hosts=["127.0.0.1:*", "localhost:*", *hosts, *[f"{h}:*" for h in hosts]],
            allowed_origins=["http://127.0.0.1:*", "http://localhost:*", *[f"https://{h}" for h in hosts]])
    else:
        log("no --public-host given: only this computer can connect (tunnels will get error 421)")
    mcp.settings.streamable_http_path = f"/{token}/mcp"
    log(f"web mode on http://{a.host}:{a.port}/<secret>/mcp (secret kept in data/server_token.txt)")
    log(f"ChatGPT connector URL = <your tunnel address>/{token}/mcp")
    mcp.run(transport="streamable-http")


if __name__ == "__main__":
    main()
