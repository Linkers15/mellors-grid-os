#!/usr/bin/env python3
"""Makes a Gemma model file that writes Mellorix apps and Grid OS management profiles.

    pip install gguf numpy
    python3 scripts/make-ai-model.py gemma.gguf mellorix.gguf

What it knows about language is not changed. These things are:

- The Mellorix instructions are in the chat template, so they are there in every chat without a system prompt. The
  template reads the request first: apps get the instructions for apps, profiles those for profiles. A small model
  that sees both mixes them up. For a profile it also looks up the keys that fit the words of the request.
- It carries a library of tested programs (scripts/ai-examples) and shows the two that are closest to the request.
- The model thinks briefly first, which makes a clear difference to what it remembers to build. The first line of that
  part is given, because left alone small models fill it with remarks about how they are going to think, and then
  invent rules and defaults nobody asked for.
- The model is steadier. Chat apps usually pick words with a temperature around 0.7, which is good for stories and bad for code. The
  scale of the model's last step is raised, which has exactly the effect of dividing the temperature by the same number.
- Instructions an app adds itself are kept, after these.
"""
import json
import pathlib
import subprocess
import sys

import gguf

START = "{#- MELLORIX -#}"


STEADY = 3.5
SPLIT = "===== PROFILES ====="
# Words that ask for a management profile. Anything else is a request for an app.
PROFILE_WORDS = ["management profile", "mdm", "device management", "management policy", "management json", "device policy", "json profile", "profile that", "profile for", "policy for", "policy that", "restriction profile", "profile json"]
# Unless it is clearly an app: "a dating app with a profile for each person". Just naming apps does not make it one,
# as in "a profile that stops installing apps and blocks games".
APP_WORDS = ["an app", "app for", "app that", "app to", "app where", "app with", "make a game", "game where", "game with", "game for", "program", "mellorix", "tracker", "profile page", "profile picture"]


def quote(text: str) -> str:
    """JSON text is also a valid Jinja string. The braces are split so no template code can start inside it."""
    out = json.dumps(text.strip(), ensure_ascii=False)
    for mark in ("{{", "{%", "{#", "}}", "%}", "#}"):
        out = out.replace(mark, mark[0] + '" + "' + mark[1])
    return out


def bake(template: str, prompt: str, examples: list, hints: list) -> str:
    if START in template:
        sys.exit("This file already has the Mellorix instructions.")
    apps, profiles = prompt.split(SPLIT)
    end = "{{- '<|turn>model\\n' -}}"
    if template.count(end) != 1:
        sys.exit("This model's chat template is not the one this script knows.")
    # The first line of the thinking part keeps it short and about the request.
    template = template.replace(end, "{{- '<|turn>model\\n<|channel>thought\\n' + ('What was asked for, and the one key for each. Nothing else:\\n*' if mx.profile else 'What the person types in, sees and taps:\\n*') -}}")
    # The instructions name examples; the ones to show depend on the request.
    cut, rest = apps.index("EXAMPLE: "), apps.index("Before you answer, check")
    head, tail = apps[:cut], apps[rest:]
    library = "[" + ", ".join("{'words': " + json.dumps(w) + ", 'code': " + quote(c) + "}" for w, c in examples) + "]"
    # The keys that fit the words of the request, so the model does not have to find them among a hundred others.
    keys = "[" + ", ".join("{'words': " + json.dumps(w) + ", 'key': " + quote(k) + "}" for w, k in hints) + "]"
    return (
        START
        + "{%- set mx = namespace(profile=false, wish='', shown='', one=0, two=0, a='', b='') -%}"
        # Every request in the chat can change what it is about. A short follow-up changes nothing.
        + "{%- for m in messages -%}{%- if m['role'] == 'user' -%}"
        + "{%- set said = namespace(text='') -%}"
        + "{%- if m['content'] is string -%}{%- set said.text = m['content'] | lower -%}"
        + "{%- elif m['content'] -%}{%- for part in m['content'] -%}{%- if part['type'] == 'text' -%}{%- set said.text = said.text + (part['text'] | lower) -%}{%- endif -%}{%- endfor -%}{%- endif -%}"
        + "{%- set hit = namespace(profile=false, app=false) -%}"
        + "{%- for w in " + json.dumps(PROFILE_WORDS) + " -%}{%- if w in said.text -%}{%- set hit.profile = true -%}{%- endif -%}{%- endfor -%}"
        + "{%- for w in " + json.dumps(APP_WORDS) + " -%}{%- if w in said.text -%}{%- set hit.app = true -%}{%- endif -%}{%- endfor -%}"
        + "{%- if 'mdm' in said.text or 'management' in said.text -%}{%- if hit.profile -%}{%- set mx.profile = true -%}{%- endif -%}"
        + "{%- elif hit.app -%}{%- set mx.profile = false -%}"
        + "{%- elif hit.profile -%}{%- set mx.profile = true -%}{%- endif -%}"
        # A short follow-up, such as "add a reset button", keeps the examples of the request before it.
        + "{%- if hit.app or hit.profile or not mx.wish or (said.text | length) > 60 -%}{%- set mx.wish = ' ' + said.text + ' ' -%}{%- endif -%}"
        + "{%- endif -%}{%- endfor -%}"
        # Longer words say more about what is wanted, so they count for more.
        + "{%- for e in " + library + " -%}{%- set score = namespace(n=0) -%}{%- for w in e.words -%}{%- if w in mx.wish -%}{%- set score.n = score.n + (w | length) -%}{%- endif -%}{%- endfor -%}"
        + "{%- if score.n > mx.one -%}{%- set mx.two = mx.one -%}{%- set mx.b = mx.a -%}{%- set mx.one = score.n -%}{%- set mx.a = e.code -%}"
        + "{%- elif score.n > mx.two -%}{%- set mx.two = score.n -%}{%- set mx.b = e.code -%}{%- endif -%}{%- endfor -%}"
        # Nothing fits: the list with a second screen and the log show most of what an app needs.
        + "{%- if not mx.a -%}{%- set mx.a = " + quote(examples[1][1]) + " -%}{%- endif -%}{%- if not mx.b and mx.a != " + quote(examples[0][1]) + " -%}{%- set mx.b = " + quote(examples[0][1]) + " -%}{%- endif -%}"
        + "{%- set mx.shown = 'EXAMPLE of a complete program\\n\\n```mellorix\\n' + mx.a + '\\n```\\n\\n' -%}"
        + "{%- if mx.b -%}{%- set mx.shown = mx.shown + 'ANOTHER EXAMPLE\\n\\n```mellorix\\n' + mx.b + '\\n```\\n\\n' -%}{%- endif -%}"
        + "{%- if mx.profile -%}{%- set mx.shown = '- always: \"organization\": \"the name in the request, or My organization\"\\n' -%}{%- for h in " + keys + " -%}{%- set fits = namespace(yes=false) -%}{%- for w in h.words -%}{%- if w in mx.wish -%}{%- set fits.yes = true -%}{%- endif -%}{%- endfor -%}"
        + "{%- if fits.yes -%}{%- set mx.shown = mx.shown + '- ' + h.key + '\\n' -%}{%- endif -%}{%- endfor -%}"
        + "{%- set mellorix = " + quote(profiles) + " + ('\\n\\nKEYS THAT FIT THIS REQUEST. Use these, and leave out every key that is not in this list and was not asked for:\\n' + mx.shown) -%}{%- else -%}{%- set mellorix = " + quote(head) + " + '\\n\\n' + mx.shown + " + quote(tail) + " -%}{%- endif -%}"
        + "{%- if messages and messages[0]['role'] in ['system', 'developer'] and messages[0]['content'] is string -%}"
        + "{%- set messages = [{'role': 'system', 'content': mellorix + '\\n\\n' + messages[0]['content']}] + messages[1:] -%}"
        + "{%- elif not messages or messages[0]['role'] not in ['system', 'developer'] -%}"
        + "{%- set messages = [{'role': 'system', 'content': mellorix}] + messages -%}"
        + "{%- endif -%}"
        + "{%- set enable_thinking = false -%}"
        + template
    )


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    source, out = sys.argv[1:]
    root = pathlib.Path(__file__).resolve().parent.parent
    prompt = (root / "SystemApps/ide/ai-prompt.txt").read_text(encoding="utf-8")
    folder = root / "scripts/ai-examples"
    examples = [(words, (folder / f"{name}.mlx").read_text(encoding="utf-8")) for name, words in json.loads((root / "scripts/ai-examples.json").read_text(encoding="utf-8")).items()]
    hints = json.loads((root / "scripts/ai-profile-hints.json").read_text(encoding="utf-8"))
    template = gguf.GGUFReader(source).fields["tokenizer.chat_template"].contents()
    baked = pathlib.Path(out + ".jinja")
    baked.write_text(bake(template, prompt, examples, hints), encoding="utf-8")
    name = "Mellorix " + (gguf.GGUFReader(source).fields["general.name"].contents())
    subprocess.run(
        [sys.executable, "-m", "gguf.scripts.gguf_new_metadata", source, out, "--force",
         "--general-name", name, "--chat-template-file", str(baked)], check=True)
    baked.unlink()
    reader = gguf.GGUFReader(out, "r+")
    # The last step is: scale the result, work out a score for every word, squash scores above a limit. Raising the
    # scale and the limit together multiplies every score by the same number and changes nothing else.
    arch = reader.fields["general.architecture"].contents()
    limit = reader.get_field(f"{arch}.final_logit_softcapping")
    if limit is None:
        sys.exit("This model works differently, so it cannot be made steadier this way.")
    limit.parts[limit.data[0]][0] *= STEADY
    scale = next(t for t in reader.tensors if t.name == "output_norm.weight")
    scale.data[:] = scale.data * STEADY
    # Suggested to apps that read it, on top of the change above.
    field = reader.get_field("general.sampling.temp")
    if field is not None:
        field.parts[field.data[0]][0] = 0.7
    print(f"Made {out}")


if __name__ == "__main__":
    main()
