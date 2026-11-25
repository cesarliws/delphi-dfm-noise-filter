"""Generates merge test cases from real DFMs.

For every text DFM O it writes two cases:

  noise/<name>/  original=O  baseline=N(O)  saved=N(O)  expected=O
  user/<name>/   original=O  baseline=N(O)  saved=N(U)  expected=U

N() applies the IDE noise seen in the team's diffs (Explicit*, ColorSchemeName,
lost OptionsImage, AutoSize = False, reordered properties, empty inherited
objects added, inherited objects dropped). U() applies user edits (caption,
width, delete a component, add a component). The noise decisions depend only on
the object path, so N(O) and N(U) get the same noise.
"""
import hashlib
import os
import sys

EOL = b"\r\n"


def h(*parts):
    return int(hashlib.md5("|".join(parts).encode()).hexdigest()[:8], 16)


class Node:
    def __init__(self, header, indent):
        self.header = header
        self.indent = indent
        s = header.strip()
        self.kind = s.split(b" ", 1)[0].decode()
        rest = s.split(b" ", 1)[1]
        if b":" in rest:
            self.name = rest.split(b":", 1)[0].strip().decode()
            self.cls = rest.split(b":", 1)[1].strip().split(b" ")[0].decode()
        else:
            self.name = ""
            self.cls = rest.strip().split(b" ")[0].decode()
        self.props = []  # (name, [lines])
        self.children = []
        self.end = None
        self.parent = None

    def path(self):
        # noise is decided by the original name, so renaming doesn't change it
        return (self.parent.path() + "." if self.parent else "") + getattr(self, "orig", self.name)

    def prop(self, name):
        for p in self.props:
            if p[0] == name:
                return p
        return None


def scan(line, state):
    depth, instr, hasval, plus = state
    plus = False
    for c in line:
        c = chr(c)
        if instr:
            if c == "'":
                instr = False
            continue
        if c == "'":
            instr, hasval = True, True
        elif c in "([<{":
            depth += 1
            hasval = True
        elif c in ")]>}":
            depth -= 1
        elif c == "+":
            plus = True
        elif c in " \t":
            pass
        else:
            hasval = True
            plus = False
    return depth, instr, hasval, plus


def parse(data):
    lines = data.split(EOL)
    trailing = lines[-1] == b""
    if trailing:
        lines = lines[:-1]
    i = 0
    stack = []
    root = None
    while i < len(lines):
        line = lines[i]
        s = line.strip()
        i += 1
        if not s:
            raise ValueError("blank line")
        w = s.split(b" ", 1)[0]
        if w in (b"object", b"inherited", b"inline") and b" " in s:
            n = Node(line, len(line) - len(line.lstrip()))
            if n.name in RENAMED:
                n.orig = RENAMED[n.name]
            if stack:
                n.parent = stack[-1]
                stack[-1].children.append(n)
            else:
                root = n
            stack.append(n)
            continue
        if s == b"end":
            stack[-1].end = line
            stack.pop()
            continue
        eq = line.index(b"=")
        name = line[:eq].strip().decode()
        st = scan(line[eq + 1:], (0, False, False, False))
        plines = [line]
        while not (st[2] and st[0] <= 0 and not st[1] and not st[3]):
            line = lines[i]
            i += 1
            plines.append(line)
            st = scan(line, st)
        stack[-1].props.append((name, plines))
    return root


def write(node, out):
    out.append(node.header)
    for _, pl in node.props:
        out.extend(pl)
    for c in node.children:
        write(c, out)
    out.append(node.end)


def serialize(root):
    out = []
    write(root, out)
    return EOL.join(out) + EOL


def single(pl):
    return len(pl) == 1


def value(pl):
    return pl[0].split(b"=", 1)[1].strip()


def ind(node, extra=2):
    return b" " * (node.indent + extra)


def walk(node):
    yield node
    for c in node.children:
        yield from walk(c)


# ---------------------------------------------------------------- noise


def noise(root):
    for n in list(walk(root)):
        if n.name.startswith("User"):
            continue
        p = n.path()
        # Explicit* after the other properties
        if n.parent is not None and n.prop("Width") and h(p, "explicit") % 3 == 0:
            for dim in ("Left", "Top", "Width", "Height"):
                src = n.prop(dim)
                if src and single(src[1]) and not n.prop("Explicit" + dim):
                    n.props.append(("Explicit" + dim, [ind(n) + b"Explicit" + dim.encode() + b" = " + value(src[1])]))
        # ribbon skin not installed
        cs = n.prop("ColorSchemeName")
        if cs:
            i = n.props.index(cs)
            n.props[i] = (cs[0], [ind(n) + b"ColorSchemeName = 'Colorful'"])
        # images module not resolved
        if h(p, "images") % 2 == 0:
            n.props = [q for q in n.props
                       if q[0] not in ("OptionsImage.Images", "OptionsImage.ImageIndex")
                       and not (q[0] == "ImageIndex" and single(q[1]) and value(q[1]) == b"-1")]
        # new default written
        if n.parent is not None and n.props and h(p, "autosize") % 11 == 0 and not n.prop("AutoSize"):
            n.props.insert(1, ("AutoSize", [ind(n) + b"AutoSize = False"]))
        # reordered properties
        if len(n.props) >= 2 and h(p, "order") % 5 == 0:
            a, b = n.props[0], n.props[1]
            if single(a[1]) and single(b[1]) and "Caption" not in (a[0], b[0]):
                n.props[0], n.props[1] = b, a
    # inherited objects: drop some that only override a few things, add empty ones
    if root.kind == "inherited":
        for n in list(walk(root)):
            if n.parent is None or n.name.startswith("User"):
                continue
            if (n.kind == "inherited" and not n.children and 0 < len(n.props) <= 3
                    and all(single(q[1]) for q in n.props) and h(n.path(), "drop") % 3 == 0):
                n.parent.children.remove(n)
        if h(root.path(), "extra") % 2 == 0:
            e = Node(ind(root) + b"inherited NoiseExtra: TdxBarButton [3]", root.indent + 2)
            e.end = ind(root) + b"end"
            e.parent = root
            root.children.append(e)
    return root


# ---------------------------------------------------------------- user edits


RENAME_BLOCK = set()
RENAMED = {}


def would_drop(n):
    root = n
    while root.parent is not None:
        root = root.parent
    return (root.kind == "inherited" and n.kind == "inherited" and not n.children
            and 0 < len(n.props) <= 3 and all(single(q[1]) for q in n.props)
            and h(n.path(), "drop") % 3 == 0)


def user(root):
    nodes = [n for n in walk(root) if n.parent is not None]
    done = []
    # caption
    for n in nodes:
        c = n.prop("Caption")
        if c and single(c[1]) and not would_drop(n):
            i = n.props.index(c)
            n.props[i] = (c[0], [ind(n) + b"Caption = 'Alterado pelo usuario'"])
            done.append("caption " + n.path())
            break
    # width, on an object without Explicit noise
    for n in nodes:
        w = n.prop("Width")
        if (w and single(w[1]) and h(n.path(), "explicit") % 3 != 0 and not would_drop(n)
                and n.parent.cls != "TdxLayoutControl"):  # managed by the layout
            i = n.props.index(w)
            n.props[i] = (w[0], [ind(n) + b"Width = 321"])
            done.append("width " + n.path())
            break
    # delete a leaf component created in this form
    for n in sorted(nodes, key=lambda n: h(n.path(), "del")):
        if n.kind == "object" and not n.children and n.parent is not None:
            n.parent.children.remove(n)
            done.append("delete " + n.path())
            break
    # rename a component (the IDE reports renames, see renames.txt)
    for n in sorted(nodes, key=lambda n: h(n.path(), "ren")):
        if n.kind == "object" and n.name and not would_drop(n) and n.name.encode() not in RENAME_BLOCK:
            old = n.name
            new = old + "Ren"
            n.header = n.header.replace(old.encode() + b":", new.encode() + b":", 1)
            n.name = new
            RENAMED[new] = old
            done.append("rename %s=%s" % (old, new))
            break
    # reorder: swap the first two components created in this form (Bring to Front)
    # (not combined with inherited objects the noise drops in the same parent:
    #  where a restored inherited object goes is then ambiguous, and harmless)
    ch = root.children
    for i in range(len(ch) - 1 if not any(would_drop(c) for c in ch) else 0):
        if ch[i].kind == "object" and ch[i + 1].kind == "object":
            done.append("reorder %s %s" % (ch[i].name, ch[i + 1].name))
            ch[i], ch[i + 1] = ch[i + 1], ch[i]
            break
    # add a component
    u = Node(ind(root) + b"object UserNovo: TLabel", root.indent + 2)
    u.props = [("Left", [ind(u) + b"Left = 8"]), ("Top", [ind(u) + b"Top = 8"]),
               ("Caption", [ind(u) + b"Caption = 'Novo'"])]
    u.end = ind(root) + b"end"
    u.parent = root
    root.children.append(u)
    done.append("add UserNovo")
    return done


def main(src_dir, out_dir):
    count = 0
    for fn in sorted(os.listdir(src_dir)):
        if not fn.lower().endswith(".dfm"):
            continue
        data = open(os.path.join(src_dir, fn), "rb").read()
        if not data.lstrip().startswith((b"object", b"inherited", b"inline")):
            continue
        try:
            o = parse(data)
        except Exception as e:  # files with blank lines etc. are covered by the identity test
            print("skip", fn, e)
            continue
        original = serialize(o)
        if original != data:
            print("skip (not canonical)", fn)
            continue
        name = fn[:-4]
        base = serialize(noise(parse(data)))
        for case in ("noise", "user"):
            d = os.path.join(out_dir, case, name)
            os.makedirs(d, exist_ok=True)
            if case == "noise":
                saved, expected = base, original
            else:
                u = parse(data)
                edits = user(u)
                expected = serialize(u)
                u2 = parse(expected)
                saved = serialize(noise(u2))
                RENAMED.clear()
                open(os.path.join(d, "edits.txt"), "w").write("\n".join(edits))
                ren = [e[7:] for e in edits if e.startswith("rename ")]
                open(os.path.join(d, "renames.txt"), "w").write("\n".join(ren))
            for k, v in (("original", original), ("baseline", base), ("saved", saved), ("expected", expected)):
                open(os.path.join(d, k + ".dfm"), "wb").write(v)
        count += 1
    print(count, "forms")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
