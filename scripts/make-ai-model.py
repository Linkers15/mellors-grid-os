#!/usr/bin/env python3
"""Makes a Gemma model file that already knows Mellorix.

    pip install gguf
    python3 scripts/make-ai-model.py gemma.gguf mellorix.gguf

The model's own weights are not changed. The Mellorix instructions go into its chat template, so they are there in
every chat without setting a system prompt. Thinking mode is turned off, and the suggested temperature is lowered, which
makes code steadier.
Instructions an app adds itself are kept, after these.
"""
import json
import pathlib
import subprocess
import sys

import gguf

START = "{#- MELLORIX -#}"


def bake(template: str, prompt: str) -> str:
    if START in template:
        sys.exit("This file already has the Mellorix instructions.")
    # JSON text is also a valid Jinja string. The braces are split so no template code can start inside it.
    text = json.dumps(prompt.strip(), ensure_ascii=False)
    for mark in ("{{", "{%", "{#", "}}", "%}", "#}"):
        text = text.replace(mark, mark[0] + '" + "' + mark[1])
    return (
        START
        + "{%- set mellorix = " + text + " -%}"
        + "{%- if messages and messages[0]['role'] in ['system', 'developer'] and messages[0]['content'] is string -%}"
        + "{%- set messages = [{'role': 'system', 'content': mellorix + '\\n\\n' + messages[0]['content']}] + messages[1:] -%}"
        + "{%- elif not messages or messages[0]['role'] not in ['system', 'developer'] -%}"
        + "{%- set messages = [{'role': 'system', 'content': mellorix}] + messages -%}"
        + "{%- endif -%}"
        # Thinking first makes answers several times longer, and phones run out of room before the code is done.
        + "{%- set enable_thinking = false -%}"
        + template
    )


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    source, out = sys.argv[1:]
    root = pathlib.Path(__file__).resolve().parent.parent
    prompt = (root / "SystemApps/ide/ai-prompt.txt").read_text(encoding="utf-8")
    template = gguf.GGUFReader(source).fields["tokenizer.chat_template"].contents()
    baked = pathlib.Path(out + ".jinja")
    baked.write_text(bake(template, prompt), encoding="utf-8")
    name = "Mellorix " + (gguf.GGUFReader(source).fields["general.name"].contents())
    subprocess.run(
        [sys.executable, "-m", "gguf.scripts.gguf_new_metadata", source, out, "--force",
         "--general-name", name, "--chat-template-file", str(baked)], check=True)
    baked.unlink()
    # The suggested sampling settings sit in the file as plain numbers, so they are changed in place.
    reader = gguf.GGUFReader(out, "r+")
    for key, value in {"general.sampling.temp": 0.2}.items():
        field = reader.get_field(key)
        if field is not None:
            field.parts[field.data[0]][0] = value
    print(f"Made {out}")


if __name__ == "__main__":
    main()
