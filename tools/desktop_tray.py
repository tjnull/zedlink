"""Optional graphical status menu for the resident ZedLink host."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import signal
import subprocess
import sys

import zedlink_manager as manager


def health(state, route):
    local, identity, count = manager.local_gateway_status(state)
    network = manager.primary_https_status(route, identity) if identity else "unavailable"
    return f"Gateway {local} · HTTPS {network} · {count} paired"


def main():
    from PySide6.QtCore import QTimer
    from PySide6.QtGui import QIcon
    from PySide6.QtWidgets import QApplication, QMenu, QSystemTrayIcon
    app = QApplication([])
    if not QSystemTrayIcon.isSystemTrayAvailable():
        return
    app.setQuitOnLastWindowClosed(False)
    data = manager.validate(manager.read_config())
    state = Path(data["state_dir"])
    tray = QSystemTrayIcon(QIcon(str(manager.ROOT / "gateway/web/icons/icon-512.png")))
    menu = QMenu()
    status = menu.addAction("Checking ZedLink…")
    status.setEnabled(False)
    pool = ThreadPoolExecutor(max_workers=1)
    pending = None
    parent = os.getppid()

    def refresh():
        nonlocal pending
        if os.getppid() != parent:
            app.quit()
            return
        if pending and not pending.done():
            return
        if pending:
            message = pending.result() if not pending.exception() else "Check gateway settings"
            status.setText(message)
            tray.setToolTip(message)
        pending = pool.submit(health,state,manager.primary_route(data))

    def toggle():
        file = state/"host.paused"
        if file.exists():
            file.unlink()
        else:
            file.touch(mode=0o600)
        pause.setText("Resume host" if file.exists() else "Pause workspace opening and recovery")

    def open_desktop():
        subprocess.Popen([sys.executable,str(manager.ROOT/"tools/desktop_host.py"),"open"],
                         start_new_session=True)

    menu.addAction("Open ZedLink Desktop", open_desktop)
    pause = menu.addAction("Resume host" if (state/"host.paused").exists()
                           else "Pause workspace opening and recovery", toggle)
    def quit_host():
        if os.getppid()==parent:
            os.kill(parent,signal.SIGTERM)
        app.quit()
    menu.addAction("Quit host · keep gateway running",quit_host)
    tray.setContextMenu(menu)
    tray.show()
    timer = QTimer()
    timer.timeout.connect(refresh)
    timer.start(5000)
    refresh()
    app.exec()
    pool.shutdown(wait=False)


if __name__=="__main__":
    main()
