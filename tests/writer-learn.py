#!/usr/bin/python3
"""Writer lab helper (not a test): which settings LibreOffice keeps when the status bar and
the sidebar are switched off, and the names under a few settings nodes. Talks to a running
Writer on 127.0.0.1:2003; prints what it learns."""
import sys, time, uno
from com.sun.star.beans import PropertyValue

ctx = uno.getComponentContext()
res = ctx.ServiceManager.createInstanceWithContext("com.sun.star.bridge.UnoUrlResolver", ctx)
for _ in range(30):
    try:
        remote = res.resolve("uno:socket,host=127.0.0.1,port=2003;urp;StarOffice.ComponentContext")
        break
    except Exception:
        time.sleep(1)
smgr = remote.ServiceManager
prov = smgr.createInstanceWithContext("com.sun.star.configuration.ConfigurationProvider", remote)

def names(path):
    pv = PropertyValue(); pv.Name = "nodepath"; pv.Value = path
    try:
        n = prov.createInstanceWithArguments("com.sun.star.configuration.ConfigurationAccess", (pv,))
        return list(n.getElementNames())
    except Exception as e:
        return [f"ERROR {e.__class__.__name__}"]

for p in ["/org.openoffice.Office.Recovery/AutoSave", "/org.openoffice.Office.Common/Save/Document",
          "/org.openoffice.Setup/Office/Factories/org.openoffice.Setup:Factory['com.sun.star.text.TextDocument']",
          "/org.openoffice.Office.UI.Sidebar/General", "/org.openoffice.Office.Common/Misc"]:
    print(p, "->", names(p))

desktop = smgr.createInstanceWithContext("com.sun.star.frame.Desktop", remote)
doc = desktop.loadComponentFromURL("private:factory/swriter", "_blank", 0, ())
time.sleep(4)
frame = doc.getCurrentController().getFrame()
disp = smgr.createInstanceWithContext("com.sun.star.frame.DispatchHelper", remote)
for cmd in sys.argv[1:] or [".uno:StatusBarVisible", ".uno:Sidebar"]:
    disp.executeDispatch(frame, cmd, "", 0, ())
    time.sleep(2)
    print("dispatched", cmd)
time.sleep(2)
doc.setModified(False)
try:
    desktop.terminate()
except Exception:
    pass
print("done")
