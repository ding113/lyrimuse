#!/usr/bin/env python3
"""给悬浮歌词真机测试生成背景网页:深色网页、白底网页、深色代码编辑器、视频帧、高频纹理。

用法: python3 make-backgrounds.py <输出目录>

全是程序生成的、每次一样(固定种子):正文是 lorem ipsum,代码是随机拼的通用写法,视频帧是 CSS 渐变,不含任何真实内容。
照片类背景直接用系统自带的桌面图片(`onscreen.sh` 里挑),不在这里生成、也不拷贝。只用标准库。
"""
import html
import os
import sys

LOREM = ("lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore "
         "magna aliqua ut enim ad minim veniam quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo "
         "consequat duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur "
         "excepteur sint occaecat cupidatat non proident sunt in culpa qui officia deserunt mollit anim id est laborum").split()


class Rand:
    """线性同余,固定种子:每次生成的背景一样,真机读数可以前后比。"""

    def __init__(self, seed):
        self.s = seed & 0xFFFFFFFF

    def next(self):
        self.s = (self.s * 1664525 + 1013904223) & 0xFFFFFFFF
        return self.s >> 8

    def pick(self, items):
        return items[self.next() % len(items)]

    def range(self, lo, hi):
        return lo + self.next() % (hi - lo + 1)


def sentences(r, count):
    out = []
    for _ in range(count):
        words = [r.pick(LOREM) for _ in range(r.range(8, 18))]
        out.append(" ".join(words).capitalize() + ".")
    return " ".join(out)


def page(title, css, body):
    return ("<!doctype html><html><head><meta charset='utf-8'><title>%s</title><style>"
            "html,body{margin:0;height:100%%;overflow:hidden}%s</style></head><body>%s</body></html>\n" % (title, css, body))


def article(r, dark):
    paras = "".join("<p>%s</p>" % html.escape(sentences(r, r.range(3, 6))) for _ in range(14))
    css = ("body{background:%s;color:%s;font:16px/1.6 -apple-system,Helvetica,sans-serif;padding:20px 40px}"
           "h1{font-size:28px;margin:0 0 10px}p{margin:0 0 14px;max-width:1180px}a{color:%s}.meta{color:%s;font-size:13px}"
           % (("#1c1c1e", "#e5e5e7", "#4da3ff", "#98989d") if dark else ("#ffffff", "#1d1d1f", "#0066cc", "#6e6e73")))
    body = ("<h1>%s</h1><p class='meta'>%s · <a href='#'>%s</a></p>%s"
            % (html.escape(sentences(r, 1)[:60]), html.escape(" ".join(r.pick(LOREM) for _ in range(4))),
               html.escape(r.pick(LOREM)), paras))
    return page("page-dark" if dark else "page-white", css, body)


def code(r):
    kw, ty, ident = ["func", "let", "var", "return", "if", "guard", "for", "in", "else", "struct", "private", "static"], \
        ["Int", "Double", "String", "CGRect", "Array", "Bool"], \
        ["value", "index", "count", "result", "frame", "item", "buffer", "offset", "width", "height", "scale", "total"]
    lines = []
    for _ in range(90):
        indent = "    " * r.range(0, 3)
        kind = r.range(0, 9)
        if kind == 0:
            lines.append(indent + "<span class=c>// %s</span>" % html.escape(" ".join(r.pick(LOREM) for _ in range(r.range(3, 9)))))
        elif kind == 1:
            lines.append(indent + "<span class=k>func</span> %s(<span class=v>%s</span>: <span class=t>%s</span>) -&gt; "
                         "<span class=t>%s</span> {" % (r.pick(ident), r.pick(ident), r.pick(ty), r.pick(ty)))
        elif kind == 2:
            lines.append(indent + "}")
        elif kind == 3:
            lines.append(indent + "<span class=k>let</span> <span class=v>%s</span> = <span class=s>\"%s\"</span>"
                         % (r.pick(ident), html.escape(r.pick(LOREM))))
        else:
            lines.append(indent + "<span class=k>%s</span> <span class=v>%s</span> = %s(%s, <span class=n>%d</span>)"
                         % (r.pick(kw), r.pick(ident), r.pick(ident), r.pick(ident), r.range(0, 999)))
    css = ("body{background:#1e1e1e;color:#d4d4d4;font:13px/1.45 Menlo,monospace;padding:8px 0}"
           "pre{margin:0}.ln{color:#6e7681;display:inline-block;width:44px;text-align:right;margin-right:16px}"
           ".k{color:#569cd6}.t{color:#4ec9b0}.v{color:#9cdcfe}.s{color:#ce9178}.n{color:#b5cea8}.c{color:#6a9955}")
    body = "<pre>" + "\n".join("<span class=ln>%d</span>%s" % (i + 1, l) for i, l in enumerate(lines)) + "</pre>"
    return page("code-dark", css, body)


def video():
    css = ("body{background:#0f0f0f;color:#f1f1f1;font:15px -apple-system,Helvetica,sans-serif}"
           ".frame{position:relative;width:100%;height:78%;overflow:hidden;"
           "background:radial-gradient(circle at 28% 38%,rgba(255,214,120,.95),rgba(255,214,120,0) 32%),"
           "radial-gradient(circle at 72% 62%,rgba(70,150,255,.9),rgba(70,150,255,0) 38%),"
           "radial-gradient(circle at 55% 18%,rgba(255,255,255,.85),rgba(255,255,255,0) 18%),"
           "linear-gradient(160deg,#1b2a4a 0%,#6b4c7a 45%,#e9a06b 80%,#2b1d1a 100%)}"
           ".bar{position:absolute;left:12px;right:12px;bottom:40px;height:4px;background:rgba(255,255,255,.3)}"
           ".prog{width:34%;height:100%;background:#f00}.ctl{position:absolute;left:12px;bottom:10px;font-size:14px}"
           ".meta{padding:12px 20px;font-weight:600}")
    body = ("<div class=frame><div class=bar><div class=prog></div></div><div class=ctl>▶ 1:24 / 4:05</div></div>"
            "<div class=meta>Lorem ipsum dolor sit amet</div>")
    return page("video-frame", css, body)


def texture():
    # 同可读性台那张「高频纹理」的意思:2px 一格,亮暗相间,最难读的那种花。
    css = "body{background:repeating-conic-gradient(#f2f2f2 0 25%,#3a3a3a 0 50%) 0 0/4px 4px}"
    return page("texture", css, "")


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    pages = {
        "page-dark.html": article(Rand(0x5EED01), dark=True),
        "page-white.html": article(Rand(0x5EED02), dark=False),
        "code-dark.html": code(Rand(0x5EED03)),
        "video-frame.html": video(),
        "texture.html": texture(),
    }
    for name, text in pages.items():
        with open(os.path.join(out, name), "w", encoding="utf-8") as f:
            f.write(text)
        print(os.path.join(out, name))
    return 0


if __name__ == "__main__":
    sys.exit(main())
