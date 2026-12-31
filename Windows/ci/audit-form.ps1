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
        if(which=="C") {
            var c = Window("C", group=="covered" ? 148 : 480, group=="covered" ? 158 : 60);
            if(group=="picture") {
                c.Location=new Point(128,130);
                c.TopMost=true;
                c.BackColor=Color.Magenta;
                c.ClientSize=new Size(170,115);
                Application.Run(c);
                return;
            }
            var ec = Editor(c,"C");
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
        if(group=="result") ea.MaxLength=4;
        if(group=="newdoc") { ea.Text="existing draft"; ea.SelectionStart=ea.Text.Length; }
        if(group=="longstop") {
            ea.TextChanged += delegate {
                if(ea.Text.Length%40==1) Note("oa","length="+ea.Text.Length);
            };
        }
        if(group=="sibling" || group=="shift" || group=="replay") {
            var b = Window("B",group=="replay" ? 60 : 480,group=="replay" ? 390 : 60);
            Editor(b,"B"); b.Show();
        }
        var status = new Label { Text="Idle" }; status.SetBounds(12,240,300,24); a.Controls.Add(status);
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
        Btn(a,"Report",12,205).Click += delegate { Note("oa","report"); status.Text="Ready " + (++n); };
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
        Application.Run(a);
    }
}
'@
[Bench]::Run($Group,$Which)
