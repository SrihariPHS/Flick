"""Windows adaptation of Welcome.swift. The practice list never uses desktop input."""
from PySide6.QtCore import Qt,QTimer,QUrl
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import QDialog,QVBoxLayout,QPushButton,QWidget,QStackedWidget,QFrame

def welcome(panel,label,row,Picker,backdrop):
    dialog=QDialog(panel)
    dialog.setObjectName('editor')
    dialog.setWindowTitle('Welcome to Flick')
    dialog.setFixedWidth(576)
    backdrop(dialog,dialog)
    layout=QVBoxLayout(dialog)
    layout.setContentsMargins(30,28,30,24);layout.setSpacing(16)
    title=label('','brand');title.setStyleSheet('font-size:28px;font-weight:600')
    note=label('')
    stack=QStackedWidget()
    for widget in (title,note,stack):layout.addWidget(widget)
    def page():
        widget=QWidget();stack.addWidget(widget)
        group=QVBoxLayout(widget);group.setContentsMargins(0,8,0,8);group.setSpacing(12)
        return group
    practice=page()
    demo=QFrame();demo.setObjectName('practice')
    demo.setStyleSheet('QFrame#practice{background:rgba(147,163,185,22);border:1px solid rgba(133,148,166,48);border-radius:16px}')
    content=QVBoxLayout(demo);content.setContentsMargins(18,16,18,16)
    heading=label('Reading','status');list_text=label('','body')
    list_text.setMinimumHeight(76)
    content.addWidget(heading);content.addWidget(list_text)
    practice.addWidget(demo)
    items=['Eggs','Bread']
    def try_it(i):
        heading.setText('Groceries')
        if i==1 and 'Oat milk' not in items:items.append('Oat milk')
        if i==2:items[0]='Eggs  ✓'
        list_text.setText('\n'.join('•   '+name for name in items))
    commands=[]
    for i,phrase in enumerate(('Open groceries','Add oat milk','Tick off eggs')):
        button=QPushButton(phrase);commands.append(button)
        button.clicked.connect(lambda _,i=i:try_it(i))
    row(practice,*commands)
    timer=QTimer(dialog);timer.setSingleShot(True)
    timer.timeout.connect(lambda:try_it(0));timer.start(650)
    connect=page()
    status=label('','status');login=QPushButton('Sign in with ChatGPT')
    login.clicked.connect(lambda:panel.check_account(login.text().startswith('Sign in')))
    row(connect,status,None,login)
    models=Picker();effort=Picker()
    for i in range(panel.effort.count()):effort.addItem(panel.effort.itemText(i))
    effort.setCurrentIndex(panel.effort.currentIndex())
    row(connect,label('Model'),None,models)
    row(connect,label('Thinking'),None,effort)
    connect.addWidget(label('Choose Control screen to let Flick click and type. You’ll be asked before sensitive steps.'))
    connect.addStretch()
    calls=page()
    calls.addWidget(label('On-device dictation  ·  Parakeet v3','status'))
    calls.addWidget(label('The first call downloads about 660 MB. You can also type at any time. Flick replies in text.'))
    mic=QPushButton('Microphone privacy settings')
    mic.clicked.connect(lambda:QDesktopServices.openUrl(QUrl('ms-settings:privacy-microphone')))
    row(calls,mic,None)
    calls.addWidget(label('Open Flick from the tray or press Ctrl + Alt + Period. Press Escape twice to stop a task.'))
    calls.addStretch()
    progress=label('','status')
    back=QPushButton('Back');finish=QPushButton('Finish');next_button=QPushButton()
    next_button.setStyleSheet('QPushButton{background:#087df5;color:white;font-weight:600;padding:10px 18px;border-radius:14px} QPushButton:hover{background:#006ad5} QPushButton:disabled{background:#d8e4eb;color:#526977}')
    row(layout,progress,None,back,finish,next_button)
    def refresh(*args):
        ready=panel.go.isEnabled()
        login.setEnabled(panel.setup.isEnabled());login.setVisible(not ready)
        login.setText(panel.setup.text())
        status.setText('Codex connected' if ready else panel.state.text())
        if ready:
            models.clear()
            for i in range(panel.model.count()):models.addItem(panel.model.itemText(i))
            models.setCurrentIndex(panel.model.currentIndex())
        models.setEnabled(ready)
        index=stack.currentIndex()
        next_button.setEnabled(index!=2 or ready)
        next_button.setText(('Continue','Continue' if ready else 'Do this later','Start a call')[index])
    def show_page(i):
        title.setText(['Say it. Flick does it.','Connect Flick to your PC','Set up for where you talk'][i])
        note.setText(['Try these phrases on a practice list. Nothing on your PC is touched.',
            'Use your ChatGPT sign-in and allowance. Select a model and how much it should think.',
            'Audio stays on this PC. Your words and the window Flick uses go to your selected model.'][i])
        progress.setText(str(i+1)+'  /  3')
        stack.setCurrentIndex(i);back.setVisible(i>0);finish.setVisible(i==2)
        refresh();next_button.setDefault(True)
    def advance():
        i=stack.currentIndex()
        if i==2:dialog.done(2);return
        if i==1:
            if models.currentIndex()>=0:
                panel.model.setCurrentIndex(models.currentIndex())
                panel.settings.setValue('codex',panel.model.currentData())
            panel.effort.setCurrentIndex(effort.currentIndex())
            panel.settings.setValue('thinking',panel.effort.currentData())
        show_page(i+1)
    panel.signed.connect(refresh)
    back.clicked.connect(lambda:show_page(stack.currentIndex()-1))
    next_button.clicked.connect(advance)
    finish.clicked.connect(dialog.accept)
    show_page(0)
    result=dialog.exec()
    panel.signed.disconnect(refresh)
    dialog.deleteLater()
    if result:panel.settings.setValue('welcomeComplete',True)
    panel.show()
    if result==2:panel.toggle_call()
