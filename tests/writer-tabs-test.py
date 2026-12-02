#!/usr/bin/python3 -I
"""carrel-writer's tab keeper (Tabs), against scripted window lists: tab names, the start
screen LibreOffice shows while starting or opening a document (left alone), the one it shows
after the last document's ✕ (hidden, and a new empty document opened once), and a start screen
beside open documents (hidden, then closed). Run by tests/static.sh."""
import os
import sys

SRC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "package", "usr", "lib", "carrel", "bin", "carrel-writer")
m = {"__name__": "carrel_writer"}
exec(compile(open(SRC).read(), "carrel-writer", "exec"), m)

sent, launched, windows = [], [], []
m["sway"] = sent.append
m["writer_windows"] = lambda: windows
m["log"] = lambda _msg: None


class FakePopen:
    def __init__(self, cmd, **_kw):
        launched.append(cmd)


m["subprocess"].Popen = FakePopen
fails = 0


def check(what, ok):
    global fails
    print(("ok    " if ok else "FAIL  ") + what)
    fails += not ok


def doc(cid, title):
    return {"id": cid, "app_id": "libreoffice-writer", "name": title}


def start(cid):
    return {"id": cid, "app_id": "libreoffice-startcenter", "name": "LibreOffice"}


tabs = m["Tabs"](["soffice", "--writer"], {})
# Starting up: a start screen for a moment, then the document in its place.
windows[:] = [start(5)]
tabs.update(now=100)
check("start screen while starting up: left alone", not sent and not launched)
windows[:] = [doc(5, "Notes & <Ideas>.odt — LibreOffice Writer")]
tabs.update(now=101)
check("tab named, without the extension or the app's name (markup-safe)", sent == ['[con_id=5] title_format "Notes &amp; &lt;Ideas&gt;"'])
sent.clear()
tabs.update(now=102)
check("no repeat when nothing changed", not sent)
# Opening a second document: its start screen for a moment, next to the open one.
windows[:] = [doc(5, "Notes.odt — LibreOffice Writer"), start(7)]
tabs.update(now=110)
check("a start screen beside open documents: hidden, no new document",
      "[con_id=7] opacity 0" in sent and not launched)
windows[:] = [doc(5, "Notes.odt — LibreOffice Writer"), doc(7, 'A "quoted" name.docx - LibreOffice Writer')]
sent.clear()
tabs.update(now=111)
check("the start screen became the document: visible again, and named",
      "[con_id=7] opacity 1" in sent and '[con_id=7] title_format "A \\"quoted\\" name"' in sent)
# A start screen that stays next to open documents is closed after 10 seconds.
windows[:] = [doc(5, "Notes.odt — LibreOffice Writer"), start(9)]
sent.clear()
tabs.update(now=120)
tabs.update(now=125)
check("lingering start screen not closed yet at 5 s", "[con_id=9] kill" not in sent)
tabs.update(now=131)
check("lingering start screen closed after 10 s", "[con_id=9] kill" in sent and not launched)
# The ✕ on the last document: the start screen takes its place.
windows[:] = [start(5)]
sent.clear()
tabs.update(now=140)
check("last document closed: start screen hidden, one new document opened",
      "[con_id=5] opacity 0" in sent and launched == [["soffice", "--writer"]])
tabs.update(now=141)
tabs.update(now=143)
check("only one new document while it opens", len(launched) == 1)
windows[:] = [doc(5, "Untitled 1 — LibreOffice Writer")]
sent.clear()
tabs.update(now=145)
check("the new document visible, named Untitled 1",
      "[con_id=5] opacity 1" in sent and '[con_id=5] title_format "Untitled 1"' in sent)
sys.exit(1 if fails else 0)
