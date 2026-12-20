"""One local inbox. External input can only fill a draft."""
from PySide6.QtNetwork import QLocalServer, QLocalSocket
from PySide6.QtCore import QTimer
import json

NAME='Flick.Desktop.Drafts.v1'

def serve(panel):
    server=QLocalServer(panel)
    server.setSocketOptions(QLocalServer.UserAccessOption)
    def receive():
        socket=server.nextPendingConnection()
        socket.setReadBufferSize(8193)
        def ready():
            if socket.bytesAvailable()>8192:socket.abort();return
            if not socket.canReadLine():return
            try:
                request=json.loads(bytes(socket.readLine()))
                draft=request.get('draft')
                if not isinstance(draft,str) or len(draft)>1800:raise ValueError()
                if panel.worker or panel.call or panel.task.text().strip() and draft:
                    reply='Busy'
                else:
                    if draft:panel.task.setText(draft)
                    panel.restore_panel()
                    reply='Ready'
            except (ValueError,AttributeError):reply='Invalid'
            socket.write((reply+'\n').encode())
            socket.disconnectFromServer()
        socket.readyRead.connect(ready)
        socket.disconnected.connect(socket.deleteLater)
        QTimer.singleShot(3000,socket,socket.abort)
        ready()
    server.newConnection.connect(receive)
    if not server.listen(NAME):
        existing=QLocalSocket()
        existing.connectToServer(NAME)
        if existing.waitForConnected(300):
            existing.write(b'{"draft":""}\n')
            existing.waitForBytesWritten(500)
            return False
    return True
