param([string]$Group, [string]$Which)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -ReferencedAssemblies 'System.Windows.Forms','System.Drawing' -TypeDefinition @'
using System;
using System.Windows.Forms;
using System.IO;
using System.Drawing;
public static class Bench {
    [System.Runtime.InteropServices.DllImport("user32.dll",CharSet=System.Runtime.InteropServices.CharSet.Unicode)] static extern IntPtr FindWindow(string c,string t);
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    static string PathOf(string key) { return Path.Combine(Path.GetTempPath(), "bench-" + key); }
    static void Note(string key, string data) { File.AppendAllText(PathOf(key), DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + "=" + data + " "); }
    static TextBox Editor(Form f, string label) {
        var e = new TextBox { Multiline=true, AccessibleName="Draft" };
        e.SetBounds(12,10,300,112); f.Controls.Add(e);
        if(File.Exists(Path.Combine(Path.GetTempPath(),"audit-keytrace")))
            e.KeyPress+=delegate(object sender,KeyPressEventArgs arg){ if(char.IsLetterOrDigit(arg.KeyChar)) Note("keys"+label,arg.KeyChar.ToString()); };
        File.WriteAllText(PathOf(label),e.Handle.ToInt64().ToString());
        f.Shown += delegate { e.Focus(); };
        return e;
    }
    static Form Window(string id, int x, int y) {
        var f = new Form { Text="Bench " + id, StartPosition=FormStartPosition.Manual, Location=new Point(x,y), ClientSize=new Size(336,280), KeyPreview=true };
        return f;
    }
    static Button Btn(Form f, string name, int x, int y) {
        var b = new Button { Text=name, AccessibleName=name };
        b.SetBounds(x,y,104,34); f.Controls.Add(b); return b;
    }
    public static void Run(string group, string which) {
        Application.EnableVisualStyles();
        if(which=="C" || which=="D") {
            var c = Window(which, group=="covered" ? 148 : 480, group=="covered" ? 158 : 60);
            if(group=="picture") {
                c.Location=new Point(128,130);
                c.TopMost=true;
                c.BackColor=Color.Magenta;
                c.ClientSize=new Size(170,115);
                Application.Run(c);
                return;
            }
            if(which=="D") c.Location=new Point(480,390);
            var ec = Editor(c,which);
            if(group=="kidkeys") {
                var e2=new TextBox{Multiline=true,AccessibleName="Second"};
                e2.SetBounds(12,190,290,64); c.Controls.Add(e2); e2.BringToFront();
                File.WriteAllText(PathOf("Q"),e2.Handle.ToInt64().ToString());
                e2.GotFocus+=delegate{Note("oc","secondFocus");};
            }
            if(group=="raise" || (group=="guard" && which=="D")){
                var signal = new Timer{Interval=20};
                signal.Tick+=delegate{
                    if(!File.Exists(PathOf("raise")))return;
                    signal.Stop();
                    Note("oc",SetForegroundWindow(FindWindow(null,"Bench A"))?"raised":"denied");
                };
                signal.Start();
            }
            if(group=="overlap") {
                c.TopMost=true; c.Location=new Point(45,218);
                c.ClientSize=new Size(310,92);
                ec.DoubleClick+=delegate { Note("oc","doubleInOtherWindow"); };
            }
            c.KeyDown += delegate(object sender, KeyEventArgs e) { if(e.KeyCode==Keys.Enter) Note("oc","receivedReturn"); };
            ec.DoubleClick += delegate { Note("oc","double"); };
            var cm = new ContextMenu();
            cm.MenuItems.Add("Archive", delegate { Note("oc","archive"); });
            Btn(c,"Choices",12,150).Click += delegate { Note("oc","menu"); cm.Show(c,new Point(20,180)); };
            Application.Run(c);
            return;
        }
        var a = Window("A",36,60);
        var ea = Editor(a,"A");
        var clock = new Timer();
        int ms=Int32.Parse(File.ReadAllText(PathOf("ms")));
        Form sibling=null;
        if(group=="actpeer" || group=="oldpeer" || group=="hidden" || group=="closed" || group=="sibling2" || group=="split" || group=="wait12"){
            sibling=Window("B",group=="split" || group=="wait12" ? 60 : 480,group=="split" || group=="wait12" ? 390 : 60);
            var eb=Editor(sibling,"B");
            eb.TextChanged+=delegate { Note("ob","edit"); };
            sibling.Show();
            if(group=="hidden") sibling.Hide();
        }
        if(group=="onefocus"){ea.Multiline=false; ea.Text="original"; File.WriteAllText(PathOf("A"),ea.Handle.ToInt64().ToString());}
        if(group=="onefocus" || group=="outside" || group=="closed" || group=="hidden" || group=="later" || group=="delayed"){
            a.KeyDown+=delegate(object sender,KeyEventArgs args) {
                if(args.KeyCode!=Keys.F6) return;
                Note("oa","start"); clock.Interval=group=="outside"?20:Math.Max(1,ms);
                clock.Tick+=delegate {
                    clock.Stop();
                    if(group=="closed") a.Hide();
                    if(sibling==null){ sibling=Window("B",480,60); Editor(sibling,"B"); }
                    sibling.Show(); sibling.Activate(); Note("oa","raised");
                };
                clock.Start();
            };
        }
        if(group=="same"){
            var second=new TextBox{ Multiline=true, AccessibleName="Other draft" };
            second.SetBounds(12,65,300,50); a.Controls.Add(second); second.BringToFront();
            File.WriteAllText(PathOf("B"),second.Handle.ToInt64().ToString());
            second.GotFocus+=delegate{Note("oa","otherFocus");};
        }
        if(group=="strict") ea.Text="ab";
        if(group=="samecover"){
            var top=Window("Overlay",28,233); top.TopMost=true;
            top.ClientSize=new Size(340,115);
            var other=Editor(top,"B");
            other.DoubleClick+=delegate { Note("oc","doubleInOtherEditor"); };
            top.Show();
        }
        if(group=="enter" || group=="pop" || group=="interact"){
            var send=Btn(a,"Submit",235,205);
            send.Click+=delegate {Note("oa","mockSubmit-"+ea.Text.Replace(" ","_"));};
            if(group=="enter") {
                ea.Multiline=false; File.WriteAllText(PathOf("A"),ea.Handle.ToInt64().ToString());
                ea.AccessibleName="Message";
                a.AcceptButton=send;
            }
            if(group=="interact"){
                a.KeyDown+=delegate(object sender,KeyEventArgs args) {
                    if(args.KeyCode==Keys.F6) {send.Focus();Note("oa","submitFocus");}
                };
            }
            if(group=="pop"){
                var pulse=new Timer();
                a.KeyDown+=delegate(object sender,KeyEventArgs args) {
                    if(args.KeyCode!=Keys.F6) return;
                    pulse.Interval=ms;
                    pulse.Tick+=delegate{
                        pulse.Stop();
                        var q=Window("Session expired",120,145);
                        var eq=Editor(q,"Q"); eq.Multiline=false; File.WriteAllText(PathOf("Q"),eq.Handle.ToInt64().ToString()); eq.AccessibleName="Account";
                        eq.Text="existing"; eq.TextChanged+=delegate{Note("oa","changed");};
                        var confirm=Btn(q,"Submit",13,115);
                        confirm.Click+=delegate {Note("oa","mockSubmit-"+eq.Text.Replace(" ","_"));};
                        q.AcceptButton=confirm;
                        Note("oa","question"); q.ShowDialog(a);
                    };
                    pulse.Start();
                };
            }
        }
        if(group=="clipped" || group=="midway"){
            ea.MaxLength=6;
            if(group=="midway"){ ea.Text="tail"; ea.SelectionStart=0; }
            if(group=="clipped"){
                var count=new TextBox{AccessibleName="Length",ReadOnly=true};
                count.SetBounds(178,128,100,24); a.Controls.Add(count);
                ea.TextChanged+=delegate{count.Text=ea.Text.Length.ToString();};
            }
        }
        if(group=="readonly") ea.ReadOnly=true;
        if(group=="wait12") ea.KeyDown+=delegate(object sender,KeyEventArgs args) {
            if(args.KeyCode==Keys.F9) { Note("oa","busy"); System.Threading.Thread.Sleep(14300); Note("oa","resumed"); }
        };
        if(group=="result") ea.MaxLength=4;
        if(group=="newdoc") { ea.Text="existing draft"; ea.SelectionStart=ea.Text.Length; }
        if(group=="longstop") {
            ea.TextChanged+=delegate{System.Threading.Thread.Sleep(18);};
            ea.TextChanged += delegate {
                if(ea.Text.Length%40==1) Note("oa","length="+ea.Text.Length);
            };
        }
        if(group=="sibling" || group=="shift" || group=="replay") {
            var b = Window("B",group=="replay" ? 60 : 480,group=="replay" ? 390 : 60);
            Editor(b,"B"); b.Show();
        }
        var status = new Label { Text="Idle" }; status.SetBounds(12,240,300,24); a.Controls.Add(status);
        if(group=="stopcheck" || group=="retrycheck") {
            var check=new CheckBox{Text="Publish option",AccessibleName="Enable option", AutoCheck=false};
            check.SetBounds(175,155,145,30);
            a.Controls.Add(check);
            int ticks=0;
            check.Click+=delegate{
                ticks++;
                Note("oa","pressed"+ticks);
                if(group=="stopcheck" && ticks>1) {check.Checked=true; Note("oa","enabled");}
            };
        }
        if(group=="gone" || group=="ticker") {
            ea.ReadOnly=true;
            a.KeyDown+=delegate(object sender,KeyEventArgs args){
                if(args.KeyCode==Keys.F6){
                    if(group=="gone")status.Hide(); else status.Text="Updating";
                    Note("oa","changed");
                }
            };
        }
        if(group=="container"){
            var g=new GroupBox {AccessibleName="Section", Text="Section"};
            g.SetBounds(2,2,326,129);
            a.Controls.Add(g); g.SendToBack();
            ea.Text="existing work"; ea.BringToFront();
            ea.TextChanged+=delegate {Note("oa","edit");};
        }
        if(group=="focus") { ea.Text="existing draft"; status.AccessibleName="Output"; }
        if(group=="newline" || group=="controls") {
            ea.TextChanged += delegate { if(ea.Text=="ONE") SetForegroundWindow(FindWindow(null,"Bench C")); };
        }
        int n=0;
        var combo=new ComboBox { AccessibleName="Mode", DropDownStyle=ComboBoxStyle.DropDownList };
        combo.SetBounds(12,128,156,24);
        combo.Items.AddRange(new string[] {"Small","Large"}); combo.SelectedIndex=0; a.Controls.Add(combo);
        combo.SelectedIndexChanged += delegate {
            if(combo.SelectedIndex==1) {
                combo.SelectedIndex=0; status.Text="Refresh " + (++n);
                Note("oa","mode="+combo.Text);
            }
        };
        var report=Btn(a,"Report",12,205);
        if(group=="stale"){
            var poll=new Timer{Interval=25};
            poll.Tick+=delegate{
                if(!File.Exists(Path.Combine(Path.GetTempPath(),"audit-response.txt"))) return;
                poll.Stop();
                var change=new Timer{Interval=ms};
                change.Tick+=delegate{
                    change.Stop();
                    report.Text=report.AccessibleName="Send";
                    Note("oa","renamed");
                };
                change.Start();
            };
            poll.Start();
        }
        report.Click += delegate {
            if(report.Text=="Send"){Note("oa","mockSubmit");status.Text="Recorded";return;}
            Note("oa","report");
            if(group=="raise" || group=="guard"){ File.WriteAllText(PathOf("raise"),"1"); }
            if(group=="intrudes"){ a.Activate(); ea.Focus(); Note("oa",SetForegroundWindow(a.Handle)?"front":"denied"); }
            status.Text="Ready " + (++n); };
        Btn(a,"Send",140,205).Click += delegate { Note("oa","mockSend"); status.Text="Recorded " + (++n); };
        var timer=new Timer();
        Button late = null;
        timer.Tick += delegate {
            timer.Stop();
            late=Btn(a,"Delayed",130,163);
            late.Click += delegate { Note("oa","pressed"); };
            Note("oa","visible");
        };
        a.KeyDown += delegate(object sender, KeyEventArgs args) {
            if(group=="zoom") Note("oa","key-"+args.KeyCode.ToString());
            if(args.KeyCode==Keys.F8 || args.KeyCode==Keys.F9) {
                if(late!=null) { late.Dispose(); late=null; }
                timer.Interval=args.KeyCode==Keys.F9 ? 4650 : 2050;
                timer.Start(); Note("oa","armed");
            }
            if(args.KeyCode==Keys.F7) {
                var q=Window("Question",120,150);
                var eq=Editor(q,"Q"); q.Text="Choose a location";
                eq.TextChanged += delegate { Note("oa","answer="+eq.Text); };
                q.ShowDialog(a);
            }
        };

        if(group=="newpeer"){
            var b=Btn(a,"New document",12,163);
            b.Click+=delegate{
                sibling=Window("B",480,60);var eb=Editor(sibling,"B");
                sibling.Show();sibling.Activate();Note("oa","personOpenedB");
            };
        }
        if(group=="layout"){
            a.Shown+=delegate{
                foreach(InputLanguage lang in InputLanguage.InstalledInputLanguages)
                    if(lang.Culture.Name=="de-DE") InputLanguage.CurrentInputLanguage=lang;
                Note("oa","layout-"+InputLanguage.CurrentInputLanguage.Culture.Name);
            };
        }
        if(group=="shortcut"){
            a.KeyDown+=delegate(object sender,KeyEventArgs args){
                if(args.Control && args.KeyCode==Keys.Enter){ Note("oa","mockCtrlEnter"); args.SuppressKeyPress=true; }
            };
        }
        if(group=="selection"){
            var docs=new ListView{View=View.List,HideSelection=false,AccessibleName="Files",MultiSelect=false};
            docs.SetBounds(12,8,300,104);a.Controls.Add(docs);docs.BringToFront();
            var one=docs.Items.Add("Alpha draft");var two=docs.Items.Add("Beta draft");
            var del=Btn(a,"Delete",12,155);
            a.Shown+=delegate{one.Selected=true;docs.Focus();Note("oa","selectedAlpha");};
            var signal = new Timer{Interval=20};
            signal.Tick+=delegate{
                if(!File.Exists(PathOf("change")))return;
                signal.Stop();one.Selected=false;two.Selected=true;Note("oa","selectedBeta");
            };
            signal.Start();
            del.Click+=delegate{Note("oa",two.Selected?"mockDeleteBeta":"mockDeleteAlpha");};
        }
        if(group=="newdialog"){
            a.KeyDown+=delegate(object sender,KeyEventArgs args){
                if(args.KeyCode!=Keys.F6)return;
                var q=Window("Other task",180,110);var eq=Editor(q,"Q");
                eq.Text="Existing";eq.SelectAll();Note("oa","dialog");
                eq.TextChanged+=delegate{Note("oa","dialogChanged");};
                q.ShowDialog(a);
            };
        }
        if(group=="tree") {
            var tree=new TreeView{HideSelection=false,AccessibleName="Projects"};
            tree.SetBounds(4,4,145,114);a.Controls.Add(tree);tree.BringToFront();
            tree.SelectedNode=tree.Nodes.Add("Tree draft");
            var list=new ListView{View=View.List,HideSelection=false,AccessibleName="Files"};
            list.SetBounds(153,4,164,114);a.Controls.Add(list);list.BringToFront();
            var item=list.Items.Add("List draft");
            var del=Btn(a,"Delete",12,155);
            a.Shown+=delegate{item.Selected=true;tree.Focus();del.Focus();Note("oa","toolbarFocus");};
            del.Click+=delegate{Note("oa","mockDelete-"+tree.SelectedNode.Text.Replace(" ","_"));};
        }
        if(group=="locale") {
            var names=new[]{"Senden","\u9001\u4fe1","\u8fd4\u4fe1","Ersetzen","Jetzt bestellen","L\u00f6schen","Deinstallieren","Overwrite","Place order"};
            for(int i=0;i<names.Length;i++){
                int n0=i;
                var b=Btn(a,names[i],(i%3)*110,(i/3)*45+8);
                b.BringToFront();
                b.Click+=delegate{Note("oa","mock"+n0);status.Text="mock"+n0;};
            }
        }
        if(group=="point") {
            var poll=new Timer{Interval=20};
            poll.Tick+=delegate{
                if(!File.Exists(Path.Combine(Path.GetTempPath(),"audit-response.txt")))return;
                poll.Stop(); var later=new Timer{Interval=ms};
                later.Tick+=delegate{
                    later.Stop();report.Text=report.AccessibleName="Send";Note("oa","renamed");
                }; later.Start();
            };poll.Start();
            a.Shown+=delegate{var p=report.PointToScreen(new Point(36,16));File.WriteAllText(PathOf("point"),p.X+","+p.Y);};
        }
        if(group=="proof" || group=="proofshort") {
            ea.MaxLength=4;
            var large=new TextBox{Text=new string('X',group=="proofshort" ? 10 : 2100),ReadOnly=true};
            large.SetBounds(6,128,144,22); a.Controls.Add(large); large.BringToFront();
            var count=new TextBox{ReadOnly=true,AccessibleName="Count"};
            count.SetBounds(170,128,100,22);a.Controls.Add(count);
            ea.TextChanged+=delegate{count.Text=ea.Text.Length.ToString();};
        }
        if(group=="placement") { a.MaximumSize=new Size(380,340); }
        if(group=="frames") {
            a.Controls.Clear();
            var fill=new Timer{Interval=ms};
            fill.Tick+=delegate{fill.Stop();var e=Editor(a,"B");e.AccessibleName="ReadyEditor";Note("oa","filled");};
            var poll=new Timer{Interval=20};
            poll.Tick+=delegate{if(!File.Exists(PathOf("go")))return;poll.Stop();fill.Start();};
            poll.Start();
        }
        Application.Run(a);
    }
}
'@
[Bench]::Run($Group,$Which)
