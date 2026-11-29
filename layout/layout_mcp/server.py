"""LayOut MCP connector.

Builds and edits SketchUp LayOut (.layout) documents for Claude or Codex. LayOut itself has
no scripting interface, so this goes through SketchUp: the SketchUp MCP extension must be
running (Extensions > MCP Server > Start Server). Each tool sends a small Ruby call that uses
SketchUp's built-in LayOut API to open the .layout file, change it, and save it.

Paper coordinates are inches from the page's top-left corner, y pointing down.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import socket
from pathlib import Path
from typing import Any, Optional

from mcp.server.fastmcp import FastMCP

PORT = int(os.environ.get("SKETCHUP_MCP_PORT", "9876"))
TIMEOUT = float(os.environ.get("LAYOUT_MCP_TIMEOUT", "300"))

_LIB_SRC = (Path(__file__).with_name("layout_lib.rb")).read_text(encoding="utf-8")
_LIB_VER = hashlib.sha1(_LIB_SRC.encode("utf-8")).hexdigest()[:12]
_LIB = _LIB_SRC.replace("__LAYOUT_MCP_VERSION__", _LIB_VER)

mcp = FastMCP(
    "layout",
    instructions=(
        "Tools for SketchUp LayOut documents (.layout). They work through the SketchUp MCP "
        "extension, so SketchUp must be open with its MCP server started. Coordinates are "
        "paper inches from the page's top-left, y down. Viewports read the SketchUp file from "
        "disk, so the user must save the model before new work shows up. Close a .layout file "
        "in the LayOut app before editing it here, then reopen it to see the changes."
    ),
)


# ---- transport ---------------------------------------------------------------


def _send(code: str) -> str:
    req = json.dumps(
        {
            "jsonrpc": "2.0",
            "method": "tools/call",
            "params": {"name": "eval_ruby", "arguments": {"code": code}},
            "id": 1,
        }
    ) + "\n"
    try:
        sock = socket.create_connection(("127.0.0.1", PORT), timeout=5)
    except OSError as e:
        raise RuntimeError(
            f"Can't reach SketchUp on port {PORT}. In SketchUp choose "
            "Extensions > MCP Server > Start Server."
        ) from e
    with sock:
        sock.settimeout(TIMEOUT)
        sock.sendall(req.encode("utf-8"))
        buf = b""
        while b"\n" not in buf:
            chunk = sock.recv(65536)
            if not chunk:
                break
            buf += chunk
    if not buf:
        raise RuntimeError("SketchUp closed the connection without answering.")
    resp = json.loads(buf.decode("utf-8"))
    if resp.get("error"):
        msg = resp["error"].get("message", "SketchUp reported an error")
        raise RuntimeError(re.sub(r"^Ruby evaluation error:\s*", "", msg))
    return resp["result"]["content"][0]["text"]


def _call(tool: str, **args: Any) -> Any:
    args = {k: v for k, v in args.items() if v is not None}
    payload = json.dumps(args)
    code = (
        f"unless defined?(::LayoutMCP) && ::LayoutMCP::VERSION == '{_LIB_VER}'\n"
        "  Object.send(:remove_const, :LayoutMCP) if defined?(::LayoutMCP)\n"
        "  eval(<<'__LAYOUT_MCP_LIB__', TOPLEVEL_BINDING, 'layout_lib.rb')\n"
        f"{_LIB}\n"
        "__LAYOUT_MCP_LIB__\n"
        "end\n"
        f"::LayoutMCP.dispatch('{tool}', JSON.parse(<<'__LAYOUT_MCP_ARGS__'))\n"
        f"{payload}\n"
        "__LAYOUT_MCP_ARGS__\n"
    )
    text = _send(code)
    text = re.sub(r"^Ruby evaluation error:\s*", "", text)
    try:
        return json.loads(text)
    except ValueError:
        return text


_FRAC = r"(\d+(?:\.\d+)?(?:/\d+)?|\d+\s+\d+/\d+)"


def _num(s: str) -> float:
    s = s.strip()
    if " " in s:
        whole, frac = s.split()
        return float(whole) + _num(frac)
    if "/" in s:
        a, b = s.split("/")
        return float(a) / float(b)
    return float(s)


def parse_scale(scale: Optional[str | float]) -> Optional[float]:
    """Turn '1"=40\'', '1/8"=1\'-0"', '1:480' or 0.00208 into paper/model ratio."""
    if scale is None or scale == "":
        return None
    if isinstance(scale, (int, float)):
        return float(scale) if scale <= 1 else 1.0 / float(scale)
    s = str(scale).strip().lower().replace("’", "'").replace("”", '"').replace("″", '"')
    s = s.replace("''", '"')
    m = re.fullmatch(r"1\s*:\s*(\d+(?:\.\d+)?)", s)
    if m:
        return 1.0 / float(m.group(1))
    m = re.fullmatch(_FRAC + r'\s*"\s*=\s*(.+)', s)
    if m:
        paper = _num(m.group(1))
        rhs = m.group(2).replace(" ", "")
        mm = re.fullmatch(r"(?:(\d+(?:\.\d+)?)')?-?(?:(\d+(?:\.\d+)?)\")?", rhs)
        if not mm or (mm.group(1) is None and mm.group(2) is None):
            raise ValueError(f"Can't read the model side of scale {scale!r}")
        model_in = float(mm.group(1) or 0) * 12 + float(mm.group(2) or 0)
        return paper / model_in
    try:
        v = float(s)
        return v if v <= 1 else 1.0 / v
    except ValueError:
        raise ValueError(
            f"Can't read scale {scale!r}. Use forms like 1\"=40', 1/8\"=1'-0\", or 1:480."
        ) from None


# ---- tools -------------------------------------------------------------------


@mcp.tool()
def layout_new(
    path: str,
    width: float = 36.0,
    height: float = 24.0,
    template: Optional[str] = None,
    first_page_name: Optional[str] = None,
    overwrite: bool = False,
) -> Any:
    """Create a new .layout file. width/height are the sheet size in inches
    (36x24 = ARCH D, 24x18 = ARCH C, 17x11 = tabloid). Optionally start from a
    .layout template file."""
    return _call("new", path=path, width=width, height=height, template=template,
                 first_page_name=first_page_name, overwrite=overwrite)


@mcp.tool()
def layout_info(path: str) -> Any:
    """List a .layout file's sheet size, layers, pages, and every entity on each
    page (type, bounds, text, viewport scene and scale). Entity indexes are used
    by layout_remove."""
    return _call("info", path=path)


@mcp.tool()
def layout_add_page(path: str, name: Optional[str] = None) -> Any:
    """Add a page at the end of the document."""
    return _call("add_page", path=path, name=name)


@mcp.tool()
def layout_rename_page(path: str, page: str, name: str) -> Any:
    """Rename a page. page is a 1-based number or the current name."""
    return _call("rename_page", path=path, page=page, name=name)


@mcp.tool()
def layout_scenes(skp: Optional[str] = None) -> Any:
    """List the scenes in a SketchUp file (default: the model open in SketchUp),
    and warn if it has unsaved changes that LayOut won't see."""
    return _call("scenes", skp=skp)


@mcp.tool()
def layout_add_viewport(
    path: str,
    x: float,
    y: float,
    w: float,
    h: float,
    scene: Optional[str] = None,
    scale: Optional[str] = None,
    page: Optional[str] = None,
    skp: Optional[str] = None,
    render_mode: Optional[str] = None,
    line_weight: Optional[float] = None,
    background: Optional[bool] = None,
    layer: Optional[str] = None,
) -> Any:
    """Place a SketchUp viewport on a page. x, y, w, h are paper inches.
    scene is a scene name from layout_scenes. scale like 1"=40' or 1/8"=1'-0"
    (forces orthographic). render_mode: vector, raster, or hybrid. skp defaults to
    the model open in SketchUp (it must be saved)."""
    return _call("add_viewport", path=path, x=x, y=y, w=w, h=h, scene=scene,
                 scale=parse_scale(scale), page=page, skp=skp, render_mode=render_mode,
                 line_weight=line_weight, background=background, layer=layer)


@mcp.tool()
def layout_update_viewport(
    path: str,
    page: Optional[str] = None,
    viewport: int = 1,
    scene: Optional[str] = None,
    scale: Optional[str] = None,
    render_mode: Optional[str] = None,
    x: Optional[float] = None,
    y: Optional[float] = None,
    w: Optional[float] = None,
    h: Optional[float] = None,
    line_weight: Optional[float] = None,
    refresh: bool = False,
) -> Any:
    """Change a viewport already on a page (viewport = 1-based among that page's
    viewports): scene, scale, render mode, position/size, or refresh=True to reload
    the SketchUp file after the model was saved."""
    return _call("update_viewport", path=path, page=page, viewport=viewport, scene=scene,
                 scale=parse_scale(scale), render_mode=render_mode, x=x, y=y, w=w, h=h,
                 line_weight=line_weight, refresh=refresh)


@mcp.tool()
def layout_add_text(
    path: str,
    text: str,
    x: float,
    y: float,
    w: Optional[float] = None,
    h: Optional[float] = None,
    size: float = 10.0,
    bold: bool = False,
    italic: bool = False,
    font: str = "Arial",
    align: str = "left",
    color: Optional[str] = None,
    page: Optional[str] = None,
    layer: Optional[str] = None,
) -> Any:
    """Add text. With w and h the text wraps inside that box; otherwise it is
    anchored at its top-left x, y. size is in points; align left/center/right."""
    return _call("add_text", path=path, text=text, x=x, y=y, w=w, h=h, size=size, bold=bold,
                 italic=italic, font=font, align=align, color=color, page=page, layer=layer)


@mcp.tool()
def layout_add_rectangle(
    path: str,
    x: float,
    y: float,
    w: float,
    h: float,
    stroke_width: float = 1.0,
    stroke_color: Optional[str] = None,
    fill: Optional[str] = None,
    page: Optional[str] = None,
    layer: Optional[str] = None,
) -> Any:
    """Add a rectangle (paper inches). stroke_width in points; fill is a color
    name or hex, or omit for no fill."""
    return _call("add_rectangle", path=path, x=x, y=y, w=w, h=h, stroke_width=stroke_width,
                 stroke_color=stroke_color, fill=fill, page=page, layer=layer)


@mcp.tool()
def layout_add_line(
    path: str,
    points: list[list[float]],
    stroke_width: float = 1.0,
    stroke_color: Optional[str] = None,
    closed: bool = False,
    page: Optional[str] = None,
    layer: Optional[str] = None,
) -> Any:
    """Add a line or polyline through [[x, y], ...] paper points."""
    return _call("add_line", path=path, points=points, stroke_width=stroke_width,
                 stroke_color=stroke_color, closed=closed, page=page, layer=layer)


@mcp.tool()
def layout_add_dimension(
    path: str,
    x1: float,
    y1: float,
    x2: float,
    y2: float,
    offset: float = 0.25,
    page: Optional[str] = None,
    layer: Optional[str] = None,
) -> Any:
    """Add a paper-space linear dimension between two points."""
    return _call("add_dimension", path=path, x1=x1, y1=y1, x2=x2, y2=y2, offset=offset,
                 page=page, layer=layer)


@mcp.tool()
def layout_add_image(
    path: str,
    image: str,
    x: float,
    y: float,
    w: float,
    h: float,
    page: Optional[str] = None,
    layer: Optional[str] = None,
) -> Any:
    """Place an image file (logo, photo, stamp) in a paper-inch box."""
    return _call("add_image", path=path, image=image, x=x, y=y, w=w, h=h, page=page,
                 layer=layer)


@mcp.tool()
def layout_add_title_block(
    path: str,
    page: Optional[str] = None,
    company: Optional[str] = None,
    company_info: Optional[str] = None,
    project: Optional[str] = None,
    project_info: Optional[str] = None,
    sheet_title: Optional[str] = None,
    sheet_number: Optional[str] = None,
    scale: Optional[str] = None,
    date: Optional[str] = None,
    drawn_by: Optional[str] = None,
    checked_by: Optional[str] = None,
    job_number: Optional[str] = None,
    revision: Optional[str] = None,
    notes: Optional[str] = None,
    logo: Optional[str] = None,
    logo_height: Optional[float] = None,
    margin: float = 0.5,
    strip_width: Optional[float] = None,
) -> Any:
    """Draw a sheet border with a title strip down the right edge, on its own
    'Title Block' layer. logo is an image file placed at the top of the strip
    (logo_height caps its height in inches). Returns drawing_area (x, y, w, h)
    for placing viewports."""
    fields = dict(company=company, company_info=company_info, project=project,
                  project_info=project_info, sheet_title=sheet_title,
                  sheet_number=sheet_number, scale=scale, date=date, drawn_by=drawn_by,
                  checked_by=checked_by, job_number=job_number, revision=revision, notes=notes)
    return _call("add_title_block", path=path, page=page, margin=margin,
                 strip_width=strip_width, logo=logo, logo_height=logo_height,
                 fields={k: v for k, v in fields.items() if v})


@mcp.tool()
def layout_remove(
    path: str,
    page: Optional[str] = None,
    indexes: Optional[list[int]] = None,
    type: Optional[str] = None,
    layer: Optional[str] = None,
    all: bool = False,
) -> Any:
    """Remove entities from a page: by indexes (from layout_info), by type
    (SketchUpModel, FormattedText, Rectangle, Path, LinearDimension, Image),
    by layer name, or all=True."""
    return _call("remove", path=path, page=page, indexes=indexes, type=type, layer=layer,
                 all=all or None)


@mcp.tool()
def layout_export_pdf(
    path: str,
    pdf: Optional[str] = None,
    start_page: Optional[int] = None,
    end_page: Optional[int] = None,
) -> Any:
    """Export the document (or a page range) to PDF. pdf defaults to the
    .layout path with a .pdf extension."""
    return _call("export_pdf", path=path, pdf=pdf, start_page=start_page, end_page=end_page)


@mcp.tool()
def layout_open(path: str) -> str:
    """Open a .layout (or exported .pdf) file in its Windows app so the user can see it."""
    if not os.path.exists(path):
        raise RuntimeError(f"Not found: {path}")
    os.startfile(path)  # type: ignore[attr-defined]
    return f"Opened {path}"


@mcp.tool()
def layout_run_ruby(path: str, code: str, save: bool = True) -> Any:
    """Escape hatch: run Ruby inside SketchUp with `doc` bound to the opened
    Layout::Document (SketchUp's LayOut Ruby API), then save. Returns the last
    expression's value. Use when no other tool covers what's needed."""
    return _call("run_ruby", path=path, code=code, save=save)


def main() -> None:
    import sys

    if len(sys.argv) > 1 and sys.argv[1] in ("register", "unregister"):
        from layout_mcp.register import run

        run(remove=sys.argv[1] == "unregister")
        return
    mcp.run()


if __name__ == "__main__":
    main()
