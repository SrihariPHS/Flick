"""Native Windows backdrop shared by the composer, call panel and welcome."""
import ctypes,sys
from PySide6.QtCore import QEvent,QObject,QTimer,Qt
from PySide6.QtWidgets import QApplication

def dark():
    app=QApplication.instance()
    return bool(app and app.styleHints().colorScheme()==Qt.ColorScheme.Dark)

class Backdrop(QObject):
    def __init__(self,window,surface):
        super().__init__(window)
        self.window=window
        self.surface=surface
        self.radius={'surface':27,'capsule':23}.get(surface.objectName(),0)
        window.installEventFilter(self)
        self.refresh()
    def eventFilter(self,obj,event):
        if event.type() in (QEvent.Show,QEvent.ThemeChange,QEvent.PaletteChange,QEvent.WinIdChange):
            QTimer.singleShot(0,self.refresh)
        elif event.type() in (QEvent.Resize,QEvent.DevicePixelRatioChange):self.clip()
        return False
    def clip(self):
        if not self.radius or not self.window.isVisible():return
        hwnd=ctypes.c_void_p(int(self.window.winId()))
        scale=self.window.devicePixelRatioF()
        width=round(self.window.width()*scale);height=round(self.window.height()*scale)
        diameter=round(self.radius*2*scale)
        dimensions=(width,height,diameter,hwnd.value)
        if dimensions==getattr(self,'dimensions',None):return
        gdi=ctypes.windll.gdi32
        gdi.CreateRoundRectRgn.restype=ctypes.c_void_p
        region=ctypes.c_void_p(gdi.CreateRoundRectRgn(0,0,width+1,height+1,diameter,diameter))
        if region:
            if ctypes.windll.user32.SetWindowRgn(hwnd,region,True):self.dimensions=dimensions
            else:gdi.DeleteObject(region)
    def refresh(self):
        if not self.window.isVisible():return
        try:
            from winreg import OpenKey,HKEY_CURRENT_USER,QueryValueEx
            with OpenKey(HKEY_CURRENT_USER,r'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize') as key:
                enabled=bool(QueryValueEx(key,'EnableTransparency')[0])
            contrast=(ctypes.c_uint64*2)()
            ctypes.cast(contrast,ctypes.POINTER(ctypes.c_uint32))[0]=ctypes.sizeof(contrast)
            if ctypes.windll.user32.SystemParametersInfoW(0x42,ctypes.sizeof(contrast),contrast,0):
                enabled=enabled and not bool(contrast[0]>>32&1)
            hwnd=ctypes.c_void_p(int(self.window.winId()))
            dwm=ctypes.windll.dwmapi
            def set_attr(number,value):
                attr=ctypes.c_int(value)
                return dwm.DwmSetWindowAttribute(hwnd,number,ctypes.byref(attr),4)==0
            set_attr(20,int(dark()))
            set_attr(34,-2)
            set_attr(33,2)
            self.clip()
            if enabled:
                margins=(ctypes.c_int*4)(-1,-1,-1,-1)
                enabled=dwm.DwmExtendFrameIntoClientArea(hwnd,ctypes.byref(margins))==0 and set_attr(38,3)
            else:set_attr(38,1)
        except (OSError,AttributeError):enabled=False
        if self.surface.property('glass')!=enabled:
            self.surface.setProperty('glass',enabled)
            self.surface.style().unpolish(self.surface);self.surface.style().polish(self.surface)
            self.surface.update()

def backdrop(window,surface):
    if sys.platform=='win32' and sys.getwindowsversion().build>=22621:
        window.material=Backdrop(window,surface)

DARK="""
QWidget {color:#f4f6fa;}
QWidget#editor,QMessageBox,QWidget#surface,QWidget#capsule {background:#2c323b;}
QWidget#surface,QWidget#capsule {border:1px solid rgba(226,237,249,43);}
QWidget#surface[glass="true"],QWidget#capsule[glass="true"],QWidget#editor[glass="true"] {background:rgba(29,38,48,90);border-color:rgba(232,243,255,42);}
QWidget#surface QLabel,QWidget#surface QPushButton#model,QLabel#hint,QLabel#brand,QLabel#status,QWidget#capsule QLabel {color:#e2e8f0;}
QWidget#surface QLabel#handle {background:rgba(232,240,252,75);}
QWidget#surface QLineEdit#prompt {color:white;}
QPushButton,QComboBox,QLineEdit {background:rgba(220,233,249,22);border-color:rgba(226,237,249,36);}
QPushButton:hover,QWidget#surface QPushButton#tool:hover,QWidget#surface QPushButton#model:hover {background:rgba(255,255,255,35);}
QComboBox QAbstractItemView,QMenu {background:#292f38;color:#f4f7fa;}
QWidget#surface QTextBrowser {color:#f8faff;border-bottom:1px solid rgba(255,255,255,42);}
QWidget#capsule QLabel#body {border-top:1px solid rgba(255,255,255,38);}
QWidget#capsule QLabel#wave {color:#5ce6da;}
"""
