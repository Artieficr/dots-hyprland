pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Cloudflare WARP connection state, shared by the bar button and the quick toggle.
 * `warp-cli -l status` prints a "Status update: <state>" line on every change.
 */
Singleton {
    id: root

    property string status: "" // "Connected", "Connecting", "Disconnected", or "" before warp-cli answers
    readonly property bool available: status !== ""
    readonly property bool connected: status === "Connected"

    function toggle() {
        Quickshell.execDetached(["warp-cli", root.connected ? "disconnect" : "connect"]);
    }

    Process {
        id: listener
        running: true
        // pdeathsig ends the listener with the shell; a plain kill of qs leaves its children running.
        command: ["setpriv", "--pdeathsig", "TERM", "warp-cli", "-l", "status"]
        stdout: SplitParser {
            onRead: line => {
                const m = line.match(/^Status update: (Connected|Connecting|Disconnected)/);
                if (m) root.status = m[1];
            }
        }
        // The listener exits when warp-svc restarts; reconnect to it.
        onExited: restartTimer.start()
    }

    Timer {
        id: restartTimer
        interval: 5000
        onTriggered: listener.running = true
    }
}
