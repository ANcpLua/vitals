// Das Programm in Friends.app: Ein Doppelklick öffnet ein Terminal-Fenster mit der Wache. Es löst selbst nichts aus.
import Foundation

let open = Process()
open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
open.arguments = ["-a", "Terminal", Bundle.main.bundlePath + "/Contents/Resources/Friends.command"]
try open.run()
open.waitUntilExit()
exit(open.terminationStatus)
