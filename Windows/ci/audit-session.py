"""Exercise in-flight session transitions in an ephemeral copy of the Windows Rust unit-test crate."""
from pathlib import Path
import os, subprocess, sys, tempfile, tarfile
base = sys.argv[1] if len(sys.argv)>1 else 'HEAD'
with tempfile.TemporaryDirectory() as tmp:
    crate = Path(tmp)/'Windows'
    with subprocess.Popen(['git','archive',base,'Windows/src','Windows/Cargo.toml','Windows/Cargo.lock','Windows/build.rs','Windows/res','Windows/ci/recovery.json','Windows/ci/several.json'],stdout=subprocess.PIPE) as proc:
        with tarfile.open(fileobj=proc.stdout,mode='r|') as archive:
            archive.extractall(tmp, filter='data')
    source=crate/'src/agent.rs'
    marker='    #[test]\n    fn claude_is_started_while_the_request_is_still_being_written()'
    extra=r'''
    #[test]
    fn audit_busy_preparation() {
        let mut b = Bench::new();
        b.s.provider = "claude".into();
        b.s.model = "claude-sonnet".into();
        b.s.command(Command::Ahead);
        let initial = b.call("thread/start");
        b.s.command(Command::Ahead);
        let another = b.sent();
        println!("ROW repeated-ahead thread-starts={}", 1 + another.iter().filter(|m| m["method"]=="thread/start").count());

        let mut b = Bench::new();
        b.s.provider = "claude".into();
        b.s.model = "claude-sonnet".into();
        b.s.command(Command::Ahead);
        let old = b.call("thread/start");
        b.s.command(Command::Configure { model:"claude-opus".into(), fast:false, effort:3 });
        b.answer(&old, json!({"thread":{"id":"old-sonnet"}}));
        b.submit("Read Bench");
        let calls=b.sent();
        let used = calls.iter().find(|m| m["method"]=="turn/start").map(|m| &m["params"]["threadId"]);
        println!("ROW late-spare original-model={} prepared-effort={} requested-model={} reused={:?} new-threads={}", initial["params"]["model"], old["params"]["effort"], b.s.model, used, calls.iter().filter(|m| m["method"]=="thread/start").count());
        for focus in ["Button","TreeItem","Tree"] {
            let view=format!("# window Bench A\n# focus: e4 {focus} \"Delete\"\ne1 TreeItem \"Tree draft\" (selected)\ne2 ListItem \"List draft\" (selected)\ne4 Button \"Delete\"");
            println!("ROW tree focus={focus} named={} alternatives={:?}", crate::safety::named("Delete",&view), crate::safety::several("delete List draft","Delete",&view));
        }
        for label in ["Löschen","Deinstallieren","Uninstall","Senden","返信","送信","Ersetzen","Jetzt bestellen","Place order","Overwrite"] {
            println!("ROW label {label} risky={} memory={:?}",crate::safety::risky(label),crate::safety::memory(label,"Bench A"));
        }
        for (button, text) in [("Ja","Möchten Sie die Datei löschen?"), ("Ersetzen","Die Datei ist bereits vorhanden."), ("はい","このファイルを上書きしますか？"), ("はい","このメールを送信しますか？")] {
            let view=format!("# window Bench A (dialog)\ne1 Text \"{text}\"\ne2 Button \"{button}\"");
            println!("ROW modal {button} text={text} confirmation={:?}", crate::safety::agreed(button,&view));
        }
        for mode in ["revoke","allow","only-look","other"] {
            let mut b=Bench::new();
            let mut r=b.ask("Press Report");
            b.s.command(Command::Early(7,r.clone()));
            b.begun("th","tu");
            b.tool("th","act",json!({"app":"Bench A","steps":[{"click":"Report"}]}));
            let before=b.ran().len();
            match mode {
                "revoke"=>b.s.command(Command::Settle(7,None)),
                "only-look"=>{ r.look_only=true; b.s.command(Command::Settle(7,Some(r))); },
                "other"=>b.s.command(Command::Submit(b.ask("Look at something else"))),
                _=>b.s.command(Command::Settle(7,Some(r))),
            }
            println!("ROW early {mode} dispatched-before={before} dispatched-after={}", b.ran().len());
        }
    }
'''
    text=source.read_text()
    assert text.count(marker)==1
    source.write_text(text.replace(marker,extra+marker))
    subprocess.run(['cargo','test','--locked','audit_busy_preparation','--','--nocapture'],cwd=crate,check=True)
