import os
import sys
import threading
import time
import ctypes
from pathlib import Path
if sys.stdout is None:sys.stdout=open(os.devnull,'w')
if sys.stderr is None:sys.stderr=sys.stdout
if sys.platform=='win32':
    import pywin32_bootstrap
from PySide6.QtCore import Qt, Signal, QTimer, QUrl, QSettings
from PySide6.QtGui import QDesktopServices, QIcon
from PySide6.QtWidgets import (QApplication,QWidget,QHBoxLayout,QVBoxLayout,QLabel,
    QPushButton,QComboBox,QLineEdit,QTextBrowser,QMessageBox,QCheckBox,QSystemTrayIcon,QMenu)
from session import Session

STYLE="""
QWidget {color:#203847; font: 15px 'Segoe UI';}
QWidget#editor,QMessageBox {background:#f3f5f8;}
QWidget#editor[glass="true"] {background:rgba(238,246,255,106);}
QLabel,QCheckBox {background:transparent;}
QLabel#brand {font: 600 23px 'Segoe UI'; color:#132e40;}
QLabel#hint {color:#415d6c;font-size:14px;}
QLabel#status {color:#1263c5;font-weight:600;}
QPushButton,QComboBox,QLineEdit,QTextBrowser {background:rgba(255,255,255,153);border:1px solid rgba(30,69,92,38);border-radius:14px;padding:10px 12px;}
QPushButton:hover {background:rgba(255,255,255,228);border-color:rgba(17,107,105,80);}
QPushButton:pressed {background:#c5e2e5;}
QLineEdit:focus,QComboBox:focus,QPushButton:focus {border-color:#087df5;}
QPushButton#primary {background:#087df5;color:white;font-weight:600;border:none;border-radius:20px;padding:0;font-size:23px;border-radius:22px;}
QPushButton#primary:hover {background:#0069d8;}
QPushButton#stop {background:#bf3849;color:white;border:0;border-radius:16px;padding:7px 15px;font-weight:600;}
QWidget#capsule {background:rgba(237,246,251,245);border:1px solid rgba(49,81,101,55);border-radius:23px;}
QWidget#capsule[glass="true"] {background:rgba(238,246,255,78);}
QWidget#capsule QLabel {background:transparent;font-weight:600;}
QWidget#capsule QLabel#wave {color:#00766e;font-size:17px;}
QWidget#capsule QLabel#body {border-top:1px solid rgba(29,71,91,36);padding-top:10px;font-size:17px;}
QPushButton:disabled,QPushButton#primary:disabled {background:#d8e4eb;color:#526977;}
QTextBrowser {background:rgba(255,255,255,105);selection-background-color:#087df5;}
QComboBox QAbstractItemView {background:#f4f9fc;selection-background-color:#087df5;selection-color:white;}
QComboBox::drop-down {border:none;width:30px;}
QCheckBox {spacing:8px;}
QCheckBox::indicator {width:16px;height:16px;border:1px solid #708996;border-radius:5px;background:#f8fcff;}
QCheckBox::indicator:checked {background:#087df5;border-color:#087df5;}
QCheckBox::indicator:focus {border:2px solid #00766e;}
"""

from glass import backdrop,dark,DARK

STYLE+="""
QWidget#surface {background:#f5f6f8;border:1px solid rgba(84,98,122,48);border-radius:27px;}
QWidget#surface[glass="true"] {background:rgba(238,246,255,78);border-color:rgba(255,255,255,112);}
QWidget#surface QLabel {font-size:12px;color:#465363;}
QWidget#surface QLineEdit#prompt {font:17px 'Segoe UI';padding:0;border:none;background:transparent;color:#18212b;selection-background-color:#1478eb;}
QWidget#surface QPushButton#tool,QWidget#surface QPushButton#model {background:transparent;border:0;padding:2px;border-radius:10px;font:500 12px 'Segoe UI';color:#334055;}
QWidget#surface QPushButton#tool:hover,QWidget#surface QPushButton#model:hover {background:rgba(92,113,139,24);}
QWidget#surface QPushButton#primary {background:#087df5;border-radius:17px;}
QWidget#surface QPushButton#primary:hover {background:#006ce0;}
QWidget#surface QPushButton#primary:disabled {background:#b3c2d0;}
QWidget#surface QLabel#handle {background:rgba(44,56,76,62);border-radius:2px;}
QWidget#surface QLabel#dot {background:#84909e;border-radius:3px;}
QWidget#surface QTextBrowser {background:transparent;border:none;border-bottom:1px solid rgba(84,98,122,40);border-radius:0;padding:5px;}
QMenu {background:#f8fafc;border:1px solid #cbd4de;border-radius:10px;padding:5px;}
QMenu::item {padding:6px 18px;border-radius:6px;}
QMenu::item:selected {color:white;background:#1176de;}
"""

def symbol(name,color='#354355'):
    from PySide6.QtSvg import QSvgRenderer
    from PySide6.QtGui import QPixmap,QPainter
    if dark() and color=='#354355':color='#e5ebf4'
    paths={
        'clip':'M20 10 10 20a5 5 0 0 1-7-7L14 2a3.5 3.5 0 0 1 5 5L8 18a2 2 0 0 1-3-3l10-10',
        'mic':'M9 5a3 3 0 0 1 6 0v7a3 3 0 0 1-6 0z M5 11v1a7 7 0 0 0 14 0v-1 M12 19v3 M9 22h6',
        'send':'M12 20V4 M5 11l7-7 7 7',
        'settings':'M3 6h4m5 0h9M3 12h11m5 0h2M3 18h3m5 0h10 M12 6a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0 M19 12a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0 M11 18a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0',
        'new':'M12 5H5a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-7M10 15l1-4 9-9 2 2-9 9z',
        'check':'M4 12l5 5L20 6'}
    data=f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="{paths[name]}" fill="none" stroke="{color}" stroke-width="{2.6 if name=="send" else 1.8}" stroke-linecap="round" stroke-linejoin="round"/></svg>'
    pix=QPixmap(72,72);pix.fill(Qt.transparent)
    painter=QPainter(pix);QSvgRenderer(data.encode()).render(painter);painter.end()
    return QIcon(pix)

def icon_button(button,icon,name,size=20,color='#354355'):
    from PySide6.QtCore import QSize
    button.setAccessibleName(name);button.setToolTip(name)
    button.setText('');button.setObjectName('tool')
    button.setIcon(symbol(icon,color));button.setIconSize(QSize(size,size))
    button.setFixedSize(30,32)

class Picker(QComboBox):
    def paintEvent(self,event):
        super().paintEvent(event)
        from PySide6.QtGui import QPainter,QPen,QColor
        painter=QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setPen(QPen(QColor('#dee6ed' if dark() else '#416171'),1.6,Qt.SolidLine,Qt.RoundCap))
        painter.translate(self.width()-17,self.height()//2)
        painter.drawLine(-4,-2,0,2)
        painter.drawLine(0,2,4,-2)
        painter.end()

class Option(QCheckBox):
    def paintEvent(self,event):
        super().paintEvent(event)
        if not self.isChecked():return
        from PySide6.QtGui import QPainter,QPen,QColor
        from PySide6.QtWidgets import QStyle,QStyleOptionButton
        option=QStyleOptionButton()
        self.initStyleOption(option)
        box=self.style().subElementRect(QStyle.SE_CheckBoxIndicator,option,self)
        painter=QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setPen(QPen(QColor("white"),2,Qt.SolidLine,Qt.RoundCap))
        painter.translate(box.center())
        painter.drawLine(-4,0,-1,3)
        painter.drawLine(-1,3,5,-3)
        painter.end()

def label(text,name='hint'):
    x=QLabel(text);x.setObjectName(name);x.setWordWrap(True)
    x.setTextFormat(Qt.PlainText)
    return x

def row(layout,*controls):
    r=QHBoxLayout();layout.addLayout(r)
    for c in controls:
        if c is None:r.addStretch()
        else:r.addWidget(c)

class Panel(QWidget):
    progress=Signal(str)
    done=Signal(str)
    permission=Signal(str,object)
    voice_status=Signal(object,str)
    transcript=Signal(object,str,int)
    ended=Signal(object,str)
    signed=Signal(int,str,object)
    def __init__(self):
        super().__init__()
        self.setWindowFlags(Qt.Tool|Qt.FramelessWindowHint|Qt.WindowStaysOnTopHint)
        self.setAttribute(Qt.WA_TranslucentBackground)
        outer=QVBoxLayout(self);outer.setContentsMargins(0,0,0,0)
        surface=QWidget();surface.setObjectName('surface');outer.addWidget(surface)
        self.surface=surface
        self.setWindowTitle('Flick')
        self.setWindowIcon(QIcon(str(Path(__file__).with_name('Flick.png'))))
        self.setFixedWidth(500)
        self.settings=QSettings('Flick','Desktop')
        self.call=None
        self.history=[]
        self.worker=None
        self.dialog=None
        layout=QVBoxLayout(surface);layout.setContentsMargins(18,6,18,12);layout.setSpacing(6)
        layout.setSizeConstraint(QVBoxLayout.SetMinimumSize)
        handle=label('','handle');handle.setFixedSize(36,4)
        layout.addWidget(handle,0,Qt.AlignHCenter)
        handle.setCursor(Qt.OpenHandCursor)
        self.positioned=False
        self.setMinimumHeight(97)
        self.state=label('Ready','status')
        self.tray=None
        self.quitting=False
        self.control_grant=None
        self.preferences=QPushButton('Settings')
        self.preferences.setCheckable(True)
        self.preferences.toggled.connect(self.show_settings)
        self.shortcut=False
        self.reset=QPushButton('New chat')
        self.reset.clicked.connect(self.new_chat)
        self.state.hide()
        self.preferences.setObjectName('model');self.preferences.setLayoutDirection(Qt.RightToLeft)
        self.preferences.setIcon(symbol('settings'))
        self.preferences.setText('Codex')
        self.preferences.setToolTip('Model, thinking and controls')
        icon_button(self.reset,'new','New chat',16)
        self.reset.hide()
        self.options=QWidget()
        self.options.hide()
        details=QVBoxLayout(self.options)
        details.setContentsMargins(0,0,0,0)
        layout.addWidget(self.options)
        self.model=Picker();self.model.setEditable(False);self.model.setMinimumWidth(190)
        self.reload=QPushButton('Refresh')
        row(details,self.model,self.reload)
        from codex_lane import EFFORTS
        self.effort=Picker()
        for level in EFFORTS:self.effort.addItem('Extra high' if level=='xhigh' else level.title(),level)
        self.effort.setCurrentIndex(max(0,self.effort.findData(self.settings.value('thinking','low'))))
        self.fast=Option('Fast · uses more allowance')
        self.reason=label('Thinking')
        row(details,self.reason,self.effort,self.fast)
        self.signed.connect(self.account_result)
        self.info=label('');layout.addWidget(self.info)
        self.setup=QPushButton('Sign in with ChatGPT')
        self.scan_id=0
        self.setup.clicked.connect(lambda:self.check_account(self.setup.text().startswith('Sign in')))
        layout.addWidget(self.setup)
        self.question=label('');self.question.hide()
        row(layout,self.question,None,self.reset)
        self.reply=QTextBrowser();self.reply.setOpenLinks(False)
        self.reply.hide();self.reply.setFixedHeight(46)
        self.reply.textChanged.connect(self.fit_reply)
        layout.addWidget(self.reply,1)
        self.task=QLineEdit();self.task.setPlaceholderText('Ask or do something…');self.task.setObjectName('prompt');self.task.setMinimumHeight(34)
        self.task.setAccessibleName('Ask Flick')
        self.go=QPushButton()
        icon_button(self.go,'send','Send request',19,'white')
        self.go.setObjectName('primary')
        self.go.setAccessibleName('Send request')
        self.go.setFixedSize(34,34)

        self.talk=QPushButton('Start call')
        self.mute=QPushButton('Mute')
        self.mute.hide()
        self.heard=label('Preview only · no clicks or typing')
        self.mode=Picker()
        self.mode.addItems(['Preview','Control screen','Background'])
        self.mode.setMinimumWidth(155)
        self.mode.hide()
        self.attach=QPushButton()
        icon_button(self.attach,'clip','Attachments and controls',23,'#087bee')
        self.attach.clicked.connect(self.tools_menu)
        icon_button(self.talk,'mic','Start call')
        row(layout,self.attach,self.task,self.mute,self.talk,self.go)
        self.app_icon=QLabel();self.app_icon.setFixedSize(16,16);self.app_icon.hide()
        self.focus_label=label('Front window');self.focus_label.setWordWrap(False)
        self.focus_label.setMaximumWidth(126)
        self.dot=label('','dot');self.dot.setFixedSize(6,6)
        self.heard.setText('Connecting…')
        self.preferences.setMinimumHeight(21)
        row(layout,self.app_icon,self.focus_label,self.dot,self.heard,None,self.preferences)
        self.heard.setMinimumWidth(176)
        self.heard.setToolTip("Press Escape twice to stop a task")
        details.addWidget(self.mode)
        self.mode.show()
        self.talk.clicked.connect(self.toggle_call)
        self.mute.clicked.connect(self.toggle_mute)
        self.voice_status.connect(self.voice_update)
        self.transcript.connect(self.on_words)
        self.ended.connect(self.call_ended)
        self.target=Picker();self.target.setFixedWidth(258)
        self.refresh_windows=QPushButton('Refresh')
        row(layout,self.target,self.refresh_windows)
        self.refresh_windows.clicked.connect(lambda:self.select_window(True))
        self.target.hide();self.refresh_windows.hide()
        self.mode.currentIndexChanged.connect(self.set_mode)
        self.bar=QWidget(None,Qt.Tool|Qt.WindowStaysOnTopHint|Qt.FramelessWindowHint|Qt.WindowDoesNotAcceptFocus)
        self.bar.setAttribute(Qt.WA_ShowWithoutActivating)
        self.bar.setWindowTitle('Flick activity')
        self.bar.setAttribute(Qt.WA_TranslucentBackground)
        surround=QVBoxLayout(self.bar);surround.setContentsMargins(0,0,0,0)
        capsule=QWidget();capsule.setObjectName('capsule');surround.addWidget(capsule)
        capsule.setFixedWidth(490)
        backdrop(self,surface)
        backdrop(self.bar,capsule)
        b=QVBoxLayout(capsule);b.setContentsMargins(17,10,17,15)
        self.activity=label('','status');self.activity.setWordWrap(False)
        self.bartext=label('','body');self.bartext.setFixedWidth(454)
        self.stop=QPushButton('Stop');self.stop.setObjectName('stop')
        self.bar_mute=QPushButton('Mute')
        self.bar_mute.clicked.connect(self.toggle_mute)
        self.bar_mute.hide()
        row(b,label('▏▎▌▎▏','wave'),self.activity,None,self.bar_mute,self.stop)
        b.addWidget(self.bartext)
        self.timer=QTimer(self);self.timer.timeout.connect(self.tick)
        self.stop.clicked.connect(self.cancel)

        self.go.clicked.connect(self.start);self.task.returnPressed.connect(self.start)
        self.progress.connect(self.update_state);self.done.connect(self.finish)
        self.permission.connect(self.ask)
        self.reload.clicked.connect(self.change)
        self.change()
        self.task.setFocus()
    def fit_reply(self):
        document=self.reply.document().clone(self.reply)
        document.setTextWidth(430)
        self.reply.setFixedHeight(max(44,min(265,int(document.size().height())+17)))
        document.deleteLater()
        QTimer.singleShot(0,self.adjustSize)
    def tools_menu(self):
        menu=QMenu(self)
        menu.addAction('New chat',self.new_chat)
        menu.addAction('Add clipboard',lambda:self.task.insert(QApplication.clipboard().text()[:8000]))
        menu.addAction('Attach text file…',self.attach_file)
        menu.addSeparator()
        for i in range(self.mode.count()):
            action=menu.addAction(self.mode.itemText(i))
            action.setCheckable(True);action.setChecked(i==self.mode.currentIndex())
            action.triggered.connect(lambda _,i=i:self.mode.setCurrentIndex(i))
        menu.addSeparator()
        menu.addAction('Hide Flick',self.close)
        menu.exec(self.attach.mapToGlobal(self.attach.rect().bottomLeft()))
    def attach_file(self):
        from PySide6.QtWidgets import QFileDialog
        path,_=QFileDialog.getOpenFileName(self,'Attach text',filter='Text (*.txt *.md *.csv)')
        if path:
            try:
                with open(path,encoding='utf-8') as f:self.task.insert(f.read(8000))
            except (OSError,UnicodeError):self.heard.setText('Could not read text file')
    def mousePressEvent(self,event):
        if event.button()==Qt.LeftButton and event.position().y()<20:self.windowHandle().startSystemMove()
    def keyPressEvent(self,event):
        if event.key()==Qt.Key_Escape:self.close()
        else:super().keyPressEvent(event)
    def showEvent(self,event):
        super().showEvent(event)
        if sys.platform=='win32':
            from background import windows
            from PySide6.QtWidgets import QFileIconProvider
            from PySide6.QtCore import QFileInfo
            import win32process,win32api
            try:
                title,(hwnd,_,_)=windows()[0]
                pid=win32process.GetWindowThreadProcessId(hwnd)[1]
                proc=win32api.OpenProcess(0x1000,False,pid)
                try:
                    buf=ctypes.create_unicode_buffer(32768);length=ctypes.c_uint32(len(buf))
                    if not ctypes.windll.kernel32.QueryFullProcessImageNameW(ctypes.c_void_p(int(proc)),0,buf,ctypes.byref(length)):raise OSError()
                    icon=QFileIconProvider().icon(QFileInfo(buf.value))
                    self.app_icon.setPixmap(icon.pixmap(16,16));self.app_icon.show()
                    name=title.split(' - ')[-1]
                    self.focus_label.setText(self.focus_label.fontMetrics().elidedText(name,Qt.ElideRight,125))
                finally:proc.Close()
            except Exception:self.app_icon.hide();self.focus_label.setText('Front window')
        if not self.positioned:
            self.positioned=True
            QTimer.singleShot(0,self.place)
    def place(self):
        self.adjustSize()
        area=self.screen().availableGeometry()
        self.move(area.center().x()-250,area.top()+max(12,int(area.height()*.22)))
    def show_settings(self,on):
        self.preferences.setText('Done' if on else 'Codex')
        self.preferences.setIcon(symbol('check' if on else 'settings'))
        self.options.setVisible(on)
        self.info.setVisible(on or self.setup.isVisible())
        QTimer.singleShot(0,self.adjustSize)
    def new_chat(self):
        if self.worker:return
        self.history.clear()
        self.task.clear();self.reply.clear();self.reply.hide();self.reset.hide();self.question.hide()
        self.control_grant=None
        self.mode.setCurrentIndex(0)
        self.task.setFocus();self.adjustSize()
    def check_account(self,login=False):
        import codex_lane
        generation=self.scan_id
        self.go.setEnabled(False)
        self.setup.setEnabled(False)
        self.info.show()
        self.state.setText('Signing in…' if login else 'Connecting…')
        self.info.setText('Finish signing in to ChatGPT in your browser. Flick will reconnect automatically.' if login else 'Checking your Codex sign-in…')
        def check():
            status=codex_lane.account(login)
            self.signed.emit(generation,status,codex_lane.offered() if status=='ready' else [])
        threading.Thread(target=check,daemon=True).start()
    def account_result(self,generation,status,models):
        if generation!=self.scan_id:return
        ready=status=='ready'
        self.setup.setEnabled(status!='missing')
        self.go.setEnabled(ready)
        self.talk.setEnabled(ready or bool(self.call))
        self.setup.setVisible(not ready)
        self.info.setVisible(not ready or self.options.isVisible())
        self.setup.setText('Try again' if status in ('retry','missing') else 'Sign in with ChatGPT')
        self.state.setText('Codex' if ready else 'Connect Codex')
        if not self.call:self.heard.setText(['Preview','Ready','Background'][self.mode.currentIndex()] if ready else 'Connect Codex')
        self.adjustSize()
        self.mode.setEnabled(ready)
        self.info.setText({
            'ready':'Your ChatGPT account handles requests and screen images. Everything you say is transcribed locally.',
            'missing':'This copy is missing Codex. Reinstall Flick or extract the whole ZIP.',
            'retry':'Could not connect. Check your connection and try again.',
            'other':'Codex is using a different sign-in method. Choose ChatGPT to use your plan.',
        }.get(status,'Sign in once to let Flick use Codex for requests and screen images. No API key needed.'))
        self.model.clear()
        self.model.addItem('Codex default','default')
        for m in models:self.model.addItem(m,m)
        saved=self.settings.value('codex','gpt-6.1-terra')
        self.model.setCurrentIndex(max(0,self.model.findData(saved)))
        self.fast.setChecked(self.settings.value('priority',False,type=bool))
        self.adjustSize()
    def nativeEvent(self,eventType,message):
        if sys.platform=='win32' and self.shortcut:
            from ctypes.wintypes import MSG
            msg=MSG.from_address(int(message))
            if msg.message==0x312 and msg.wParam==0x461:
                if self.isActiveWindow() and not self.call:self.hide()
                else:self.restore_panel()
                return True,0
        return super().nativeEvent(eventType,message)
    def enable_tray(self):
        if not QSystemTrayIcon.isSystemTrayAvailable():return
        self.tray=QSystemTrayIcon(self.windowIcon(),self)
        self.tray.setToolTip('Flick')
        self.menu=QMenu()
        self.menu.addAction('Open Flick',self.restore_panel)
        self.menu.addAction('New chat',lambda:(self.restore_panel(),self.new_chat()))
        self.menu.addSeparator()
        self.menu.addAction('Quit Flick',self.quit_app)
        self.tray.setContextMenu(self.menu)
        self.tray.activated.connect(lambda why:self.restore_panel() if why==QSystemTrayIcon.Trigger else None)
        self.tray.show()
        if sys.platform=='win32':
            self.shortcut=bool(ctypes.windll.user32.RegisterHotKey(ctypes.c_void_p(int(self.winId())),0x461,0x4003,0xBE))
            if self.shortcut:self.tray.setToolTip('Flick · Ctrl + Alt + .')
    def quit_app(self):
        if self.shortcut:
            ctypes.windll.user32.UnregisterHotKey(ctypes.c_void_p(int(self.winId())),0x461)
            self.shortcut=False
        self.quitting=True
        self.close()
    def toggle_call(self):
        if self.call:
            self.call.stop();self.talk.setEnabled(False);self.heard.setText('Ending call…')
            return
        from speech import Call,local
        if not local.installed() and QMessageBox.question(self,'Enable local calls?',
            'Download Parakeet v3 (670 MB) and start the microphone? Audio is transcribed on this PC. Spoken tasks go to your selected model. Screen control still requires confirmation.',
            QMessageBox.Yes|QMessageBox.No,QMessageBox.No)!=QMessageBox.Yes:return
        call=Call(lambda s:self.voice_status.emit(call,s),lambda s,e:self.transcript.emit(call,s,e))
        self.call=call
        self.history=[]
        icon_button(self.talk,'mic','End call',20,'#df3445');self.mute.show();self.mute.setText('Mute')
        self.dot.setStyleSheet('background:#31b872')
        self.heard.setText('Preparing voice…')
        def run():
            error=''
            try:call.run()
            except Exception as exc:
                if not call.end.is_set():error=str(exc)[:160] or 'Check Windows microphone permissions and try again.'
            self.ended.emit(call,error)
        threading.Thread(target=run,daemon=True).start()
    def voice_update(self,call,text):
        if call is self.call and not call.mute.is_set():self.heard.setText(text)
    def toggle_mute(self):
        if not self.call:return
        on=not self.call.mute.is_set()
        self.call.pause(on)
        self.dot.setStyleSheet('background:#ff9820' if on else 'background:#31b872')
        self.mute.setText('Unmute' if on else 'Mute')
        self.bar_mute.setText(self.mute.text())
        self.heard.setText('Mic off · type a request' if on else 'Reconnecting…')
    def call_ended(self,call,error):
        if call is not self.call:return
        self.call=None;self.history=[];self.bar_mute.hide()
        icon_button(self.talk,'mic','Start call');self.talk.setEnabled(True);self.mute.hide()
        self.dot.setStyleSheet('')
        self.heard.setText(error or 'Call ended')
    def on_words(self,call,words,epoch):
        from speech import is_stop
        if call is not self.call or call.epoch!=epoch or call.mute.is_set():return
        if is_stop(words) and self.worker:
            self.cancel();return
        if self.worker or self.dialog or QApplication.activeModalWidget() or self.bar.isVisible():return
        if words.lower().strip(' .!') in ('mute','mute microphone'):self.toggle_mute();return
        if words.lower().strip(' .!') in ('end call','hang up'):self.toggle_call();return
        if not self.isActiveWindow():return
        if self.task.text() and not self.task.hasSelectedText():
            self.task.insert(' '+words);return
        self.task.setText(words)
        if self.go.isEnabled() and self.isVisible() and self.isActiveWindow():self.start()
        else:self.heard.setText('Draft ready · review before running')
    def change(self):
        self.scan_id+=1
        self.control_grant=None
        self.history.clear()
        self.check_account()
    def set_mode(self,index):
        self.select_window(index==2)
        if index!=1:self.control_grant=None
        self.heard.setText(['Preview','Ready','Background'][index])
        self.adjustSize()
    def select_window(self,on):
        self.reply.setVisible(on or bool(self.reply.toPlainText()))
        self.target.setVisible(on);self.refresh_windows.setVisible(on)
        self.target.clear()
        if on:
            from background import windows
            self.target.addItem('Choose a window…',None)
            if sys.platform=='win32':
                for title,identity in windows():self.target.addItem(title,identity)
            self.reply.setPlainText('Ask about one open window or say “scroll down” in a supported document. Other actions require screen control.')
        elif self.reply.toPlainText().startswith("Ask about one open window"):self.reply.clear();self.reply.hide()
    def update_state(self,text):
        self.detail=text;self.tick()
    def tick(self):
        if self.worker:
            if sys.platform=='win32':
                down=bool(ctypes.windll.user32.GetAsyncKeyState(27)&0x8000)
                if down and not self.escape_down:
                    now=time.monotonic()
                    if now-self.escape_at<.7:self.cancel()
                    self.escape_at=now
                self.escape_down=down
            mode='Background'  if (self.mode.currentIndex()==2) else 'Working' if (self.mode.currentIndex()==1) else 'Preview'
            self.activity.setText(f'{mode}  ·  {int(time.monotonic()-self.start_time)}s')
            self.bartext.setText(self.detail[:110]);self.bar.adjustSize()
    def start(self):
        if self.worker or not self.go.isEnabled():return
        vendor='codex'
        task=self.task.text().strip();live=(self.mode.currentIndex()==1)
        target=self.target.currentData() if (self.mode.currentIndex()==2) else None
        if (self.mode.currentIndex()==2) and not target:self.target.showPopup();return
        if not task:self.task.setFocus();return
        effort=self.effort.currentData();fast=self.fast.isChecked()
        model=self.model.currentData() or 'default'
        self.settings.setValue('thinking',effort);self.settings.setValue('priority',fast)
        if live and self.control_grant!=(vendor,model) and QMessageBox.question(self,'Allow screen control?',
             'Flick can click and type in the front window in this chat. New chat resets access. Sensitive actions still ask. Press Esc twice to stop.',
             QMessageBox.Yes|QMessageBox.No,QMessageBox.No)!=QMessageBox.Yes:return
        if live:self.control_grant=(vendor,model)
        self.request_words=task
        self.request_model=(vendor,model)
        self.request_call=self.call
        history=''.join(f'User: {q}\nAssistant: {a}\n' for v,m,q,a in self.history if (v,m)==self.request_model and not target)
        self.settings.setValue(vendor,model)
        self.task.clear()
        self.worker=Session(self.progress.emit,self.permission.emit)
        self.start_time=time.monotonic();self.update_state('Preparing')
        self.bar_mute.setVisible(bool(self.call));self.bar_mute.setText(self.mute.text())
        self.hide();self.bar.adjustSize()
        area=QApplication.primaryScreen().availableGeometry()
        top=area.top()+12
        if sys.platform=='win32':
            import win32gui
            island=win32gui.FindWindow(None,'Nook')
            if island and win32gui.IsWindowVisible(island):
                left,y,right,bottom=win32gui.GetWindowRect(island)
                scale=self.bar.screen().devicePixelRatio()
                if left<=area.center().x()*scale<=right and abs(y/scale-area.top())<50:
                    top=max(top,round(bottom/scale)+8)
        self.bar.move(area.center().x()-self.bar.width()//2,top)
        self.bar.show();self.bar.adjustSize()
        if sys.platform=='win32':
            ctypes.windll.user32.SetWindowDisplayAffinity(ctypes.c_void_p(int(self.bar.winId())),0x11)
        self.escape_down=False;self.escape_at=0;self.timer.start(45)
        def run():
            try:result=self.worker.run(model,task,live,target,effort,fast,history)
            except Exception as exc:
                detail=str(exc)
                result='Could not finish. '+detail[:400]
            self.done.emit(result)
        QTimer.singleShot(250,lambda:threading.Thread(target=run,daemon=True).start())
    def ask(self,text,respond):
        if not self.worker or self.worker.stopped.is_set():respond(False);return
        box=QMessageBox();self.dialog=box
        box.setWindowTitle('Flick · Approval required');box.setTextFormat(Qt.PlainText)
        box.setText(text);box.setStandardButtons(QMessageBox.Yes|QMessageBox.No)
        box.setDefaultButton(QMessageBox.No);box.setWindowFlag(Qt.WindowStaysOnTopHint)
        timeout=QTimer(box);timeout.setSingleShot(True);timeout.timeout.connect(box.reject);timeout.start(55000)
        allowed=box.exec()==QMessageBox.Yes;self.dialog=None
        QTimer.singleShot(120,lambda:respond(allowed))
    def cancel(self):
        if not self.worker:
            self.bar.hide();self.stop.setText('Stop');self.restore_panel();return
        if self.worker:self.worker.stop();self.update_state('Stopping')
        if self.dialog:self.dialog.reject()
    def finish(self,result):
        if not self.worker.stopped.is_set() and not (self.mode.currentIndex()==2):
            self.history=(self.history+[(*self.request_model,self.request_words[:600],result[:650])])[-6:]
        self.timer.stop();self.worker=None
        if self.quitting:self.close();return
        self.question.setText(self.question.fontMetrics().elidedText(self.request_words,Qt.ElideRight,403))
        self.question.show();self.reset.show()
        self.reply.show()
        self.state.setText('Codex');self.reply.setPlainText(result)
        self.adjustSize()
        if (self.mode.currentIndex()==2):
            self.activity.setText('Background · Finished')
            self.bartext.setText(result[:130]+('…' if len(result)>130 else ''))
            self.stop.setText('Open');self.bar.adjustSize();return
        self.bar.hide();self.restore_panel()
    def restore_panel(self):
        if self.worker:
            self.bar.show();self.bar.raise_();return
        self.bar.hide()
        self.stop.setText('Stop')
        self.show();self.raise_();self.activateWindow();self.task.setFocus();self.task.selectAll()
    def closeEvent(self,event):
        if self.call:self.call.stop()
        if self.worker:self.cancel();event.ignore()
        elif self.tray and not self.quitting:
            self.hide();event.ignore()
        else:
            self.bar.close();event.accept()
            if self.quitting:QApplication.quit()

if __name__=='__main__':
    app=QApplication(sys.argv);app.setStyle('Fusion');app.setStyleSheet(STYLE+(DARK if dark() else ''))
    from handoff import serve
    panel=Panel()
    if not serve(panel):sys.exit(0)
    panel.enable_tray()
    if not panel.settings.value('welcomeComplete',False,type=bool):
        from welcome import welcome
        welcome(panel,label,row,Picker,backdrop)
    else:panel.show()
    sys.exit(app.exec())
