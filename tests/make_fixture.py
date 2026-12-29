"""Regenerates tests/sample.ipynb using only the standard library."""

import base64
import json
import pathlib
import struct
import zlib


def png(width, height, pixel):
    def chunk(kind, data):
        crc = zlib.crc32(kind + data)
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", crc)

    rows = b"".join(
        b"\0" + b"".join(bytes(pixel(x, y)) for x in range(width)) for y in range(height)
    )
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
    data += chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
    return base64.b64encode(data).decode()


gradient = png(480, 240, lambda x, y: (x * 255 // 480, y * 255 // 240, 160))
checker = png(160, 160, lambda x, y: (240, 90, 60) if (x // 20 + y // 20) % 2 else (40, 60, 90))
svg = (
    '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100">'
    '<circle cx="100" cy="50" r="45" fill="orange"/></svg>'
)


def md(source, **extra):
    return {"cell_type": "markdown", "metadata": {}, "source": source, **extra}


def code(count, source, *outputs):
    return {
        "cell_type": "code",
        "execution_count": count,
        "metadata": {},
        "source": source,
        "outputs": list(outputs),
    }


def result(kind="display_data", **data):
    out = {"output_type": kind, "metadata": {}, "data": data.pop("data")}
    return {**out, **data}


def stream(name, text):
    return {"output_type": "stream", "name": name, "text": text}


cells = [
    md(["# Sample notebook\n", "\n", "Some **bold** prose and a [link](https://jupyter.org)."]),
    md(
        "| Model | Accuracy | Notes |\n|:--|--:|:-:|\n"
        "| **baseline** | 0.8 | `a \\| b` |\n| 日本語 | 0.9125 | ok |\n| short |"
    ),
    code(
        1,
        ["import pandas as pd\n", "\n", 'df = pd.DataFrame({"a": [1, 2]})\n', "df"],
        result(
            "execute_result",
            execution_count=1,
            data={"text/plain": ["   a\n", "0  1\n", "1  2"], "text/html": "<table></table>"},
        ),
    ),
    code(
        2,
        "plot()",
        # Jupyter wraps base64 and ends it with a newline.
        result(data={"image/png": gradient[:76] + "\n" + gradient[76:] + "\n", "text/plain": "<Figure>"}),
    ),
    code(3, "display(SVG(...))", result(data={"image/svg+xml": [svg]})),
    md(
        "Attached image:\n\n![checker](attachment:my%20image.png)",
        attachments={"my image.png": {"image/png": checker}},
    ),
    code(
        4,
        "for i in tqdm(range(3)): ...",
        stream("stderr", "  0%\r 50%\r"),
        stream("stderr", "100%\n"),
        stream("stdout", "done\n"),
    ),
    code(
        5,
        "1 / 0",
        {
            "output_type": "error",
            "ename": "ZeroDivisionError",
            "evalue": "division by zero",
            "traceback": [
                "\x1b[0;31m-----\x1b[0m",
                "\x1b[0;32m----> 1\x1b[0m \x1b[38;5;241m1\x1b[39m / \x1b[1;36m0\x1b[0m",
                "\x1b[0;31mZeroDivisionError\x1b[0m: division by zero",
            ],
        },
    ),
    code(6, 'print("```")', stream("stdout", "```\nnot a fence\n")),
    md("Unclosed fence:\n\n```python\nx = 1"),
    code(
        7,
        "%%bash\nseq 300",
        stream("stdout", "".join(f"{i}\n" for i in range(1, 301))),
    ),
    code(
        8,
        "HTML(...)",
        result(
            data={
                "text/plain": "<IPython.core.display.HTML object>",
                "text/html": "<style>p{}</style><p>Hello &amp; <b>bye</b></p><script>x()</script>",
            }
        ),
        result(data={"application/vnd.plotly.v1+json": {"data": []}}),
    ),
    code(None, "never_run()"),
    {"cell_type": "raw", "metadata": {}, "source": "raw text"},
]

notebook = {
    "cells": cells,
    "metadata": {"language_info": {"name": "python"}},
    "nbformat": 4,
    "nbformat_minor": 5,
}
path = pathlib.Path(__file__).with_name("sample.ipynb")
path.write_text(json.dumps(notebook, indent=1) + "\n")
