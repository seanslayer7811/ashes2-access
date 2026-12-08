r"""Builds lua\A2AccessData.lua from the game's UI XML files.

For every control with an ID it records its type, its text key (its own String, else the String of the
Text/Button inside it), its tooltip key and whether the XML starts it disabled/hidden/checked.
Instances (<Instance Name="...">, reusable rows) get the same table under inst[Name].
The parser is a tolerant tag scanner because a few of the game's files are not well-formed XML.

python tools\xmldata.py [game dir]
"""
import os
import re
import sys

GAME = sys.argv[1] if len(sys.argv) > 1 else r"C:\Program Files (x86)\Steam\steamapps\common\Ashes II"
UI = os.path.join(GAME, "Assets", "UI")
OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "lua", "A2AccessData.lua")

TAG = re.compile(r"<(/?)([A-Za-z_][\w.]*)((?:\s+[\w.:-]+\s*=\s*\"[^\"]*\")*)\s*(/?)>", re.S)
ATTR = re.compile(r"([\w.:-]+)\s*=\s*\"([^\"]*)\"")
CONTROL_TAGS = {"Button", "CheckBox", "PullDown", "Slider", "EditBox", "Text", "Bar", "Meter", "ScrollPanel",
                "Container", "Stack", "FlexStack", "Image", "Box", "Graph", "ColorPicker"}


class Node:
    def __init__(self, tag, attrs, parent):
        self.tag, self.attrs, self.parent, self.children = tag, attrs, parent, []


def parse(text):
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    text = re.sub(r"<\?.*?\?>", "", text, flags=re.S)
    root = Node("#root", {}, None)
    cur = root
    for m in TAG.finditer(text):
        close, tag, attrs, selfclose = m.groups()
        if close:
            n = cur
            while n is not root and n.tag != tag:
                n = n.parent
            if n is not root:
                cur = n.parent
            continue
        node = Node(tag, dict(ATTR.findall(attrs)), cur)
        cur.children.append(node)
        if not selfclose:
            cur = node
    return root


def first_string(node, depth=0):
    """The first String of a Text (or Button) under node, breadth first."""
    queue = list(node.children)
    while queue:
        n = queue.pop(0)
        s = n.attrs.get("String")
        if s and n.tag in ("Text", "Button", "CheckBox") and s.strip():
            return s
        queue.extend(n.children)
    return None


def collect(node, out, styles, anc=()):
    for c in node.children:
        if c.tag == "Instance":
            continue
        cid = c.attrs.get("ID")
        if cid and c.tag in CONTROL_TAGS:
            e = {"t": c.tag}
            s = c.attrs.get("String") or styles.get(c.attrs.get("Style", ""), {}).get("String")
            if not s or not s.strip():
                s = first_string(c)
            if s and s.strip():
                e["s"] = s
            tip = c.attrs.get("ToolTip") or c.attrs.get("Tooltip")
            if tip:
                e["tip"] = tip
            if anc:
                e["anc"] = ",".join(anc)
            if c.attrs.get("Hidden") == "1":
                e["hid"] = True
            if c.attrs.get("Disabled") == "1":
                e["dis"] = True
            if c.attrs.get("Checked") == "1":
                e["chk"] = True
            if c.attrs.get("DoNotTranslate") == "1":
                e["raw"] = True
            # A row's label: the nearest Text with an ID among the parent's descendants (Options rows: "Name")
            parent = c.parent
            if c.tag in ("Button", "CheckBox", "PullDown", "Slider", "EditBox") and "s" not in e and parent is not None:
                for sib in iter_desc(parent):
                    if sib is not c and sib.tag == "Text" and sib.attrs.get("ID"):
                        e["lbl"] = sib.attrs["ID"]
                        break
            if c.attrs.get("RadioGroup"):
                e["radio"] = c.attrs["RadioGroup"]
            # A caption drawn before the control in its row ("TXT_ORE_INC" above a dropdown, "LOCATION"
            # left of a value): the last translatable Text before it, looking up to three levels out.
            if c.tag in ("PullDown", "Slider", "EditBox", "CheckBox", "Button", "Text") and not (c.tag == "Text" and e.get("s")):
                ls = caption_before(c)
                if ls and ls != e.get("s"):
                    e["ls"] = ls
            out.setdefault(cid, e)
        # Ancestors with an ID, nearest first: the Lua side checks whether any of them is hidden.
        collect(c, out, styles, ((cid,) + tuple(anc)) if cid else anc)


def caption_before(node, levels=3):
    child = node
    for _ in range(levels):
        parent = child.parent
        if parent is None or parent.tag in ("#root", "Instance", "Context"):
            return None
        idx = parent.children.index(child)
        for sib in reversed(parent.children[:idx]):
            found = None
            for n in [sib] + list(iter_desc(sib)):
                s = n.attrs.get("String", "")
                if n.tag == "Text" and s.startswith("TXT_") and n.attrs.get("DoNotTranslate") != "1":
                    found = s
            if found:
                return found
            if sib.tag in CONTROL_TAGS and sib.tag not in ("Text", "Container", "Image", "Box", "Stack", "FlexStack") and sib.attrs.get("ID"):
                return None   # another control sits in between: its caption is not ours
        child = parent
    return None


def iter_desc(node):
    for c in node.children:
        yield c
        yield from iter_desc(c)


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def lua_table(d):
    parts = []
    for k, v in sorted(d.items()):
        if isinstance(v, bool):
            val = "true" if v else "false"
        elif isinstance(v, dict):
            val = lua_table(v)
        else:
            val = lua_str(str(v))
        key = k if re.fullmatch(r"[A-Za-z_]\w*", k) else "[" + lua_str(k) + "]"
        parts.append(f"{key}={val}")
    return "{" + ",".join(parts) + "}"


def main():
    ctx, inst = {}, {}
    for fn in sorted(os.listdir(UI)):
        if not fn.lower().endswith(".xml"):
            continue
        root = parse(open(os.path.join(UI, fn), encoding="utf-8", errors="replace").read())
        styles = {}
        for n in iter_desc(root):
            if n.tag == "Style" and n.attrs.get("StyleName"):
                styles[n.attrs["StyleName"]] = n.attrs
        controls = {}
        collect(root, controls, styles)
        if controls:
            ctx[fn[:-4]] = controls
        for n in iter_desc(root):
            if n.tag == "Instance" and n.attrs.get("Name"):
                ic = {}
                collect(n, ic, styles)
                inst.setdefault(n.attrs["Name"], ic)
    with open(OUT, "w", encoding="utf-8", newline="\r\n") as f:
        f.write("-- Generated by tools/xmldata.py from the game's Assets/UI XML. Do not edit.\n")
        f.write("return {\n")
        f.write("ctx=" + lua_table(ctx) + ",\n")
        f.write("inst=" + lua_table(inst) + ",\n")
        f.write("}\n")
    print(f"{len(ctx)} contexts, {sum(len(v) for v in ctx.values())} controls, {len(inst)} instances -> {OUT}")


if __name__ == "__main__":
    main()
