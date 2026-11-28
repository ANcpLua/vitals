import AppKit
import SQLite3
import VitalsCore
import VitalsKernel

@MainActor
enum IdleAdviceChecks {
    static func run(directory: URL) throws {
        let root = directory.appendingPathComponent("idle-adviser")
        let fm = FileManager.default
        let projects = root.appendingPathComponent("projects")
        let sessions = root.appendingPathComponent("sessions")
        let transcripts = projects.appendingPathComponent("-fixture")
        let catalogFolder = root.appendingPathComponent(".codex")
        for folder in [sessions, transcripts, catalogFolder] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let storage = root.appendingPathComponent("polls.json")
        let saved = #"""
        [{"poll":{"question":{"id":{"address":"asker","harness":"claude","session":"source","call":"use","index":0},"header":"Style","prompt":"Accent?","options":[{"label":"Amber"},{"label":"Blue"}]},"accepted":{"voter":{"requestID":"ticket"}}},"targets":[{"name":"voter","label":"voter","harness":"codex","session":"original","live":true,"cwd":"/fixture"}],"failures":{}}]
        """#
        let opened = #"""
        {"type":"assistant","sessionId":"source","message":{"content":[{"type":"text","text":"UNRELATED_CANARY"},{"type":"tool_use","name":"AskUserQuestion","id":"use","input":{"questions":[{"header":"Style","question":"Accent?","options":[{"label":"Amber"},{"label":"Blue"}]}]}}]}}
        """# + "\n"
        let transcript = transcripts.appendingPathComponent("source.jsonl")
        try opened.write(to: transcript, atomically: true, encoding: .utf8)
        try saved.write(to: storage, atomically: true, encoding: .utf8)
        try #"{"models":[{"slug":"gpt-6.2-sol","supported_reasoning_levels":[{"effort":"high"}],"service_tiers":[{"id":"ultrafast"}]}]}"#
            .write(to: catalogFolder.appendingPathComponent("models_cache.json"), atomically: true, encoding: .utf8)
        let db = root.appendingPathComponent("mail.sqlite")
        func execute(_ sql: String) throws {
            var c: OpaquePointer?
            guard sqlite3_open(db.path, &c) == SQLITE_OK else { throw CommandError.failure("Idle advice fixture DB") }
            defer { sqlite3_close(c) }
            sqlite3_busy_timeout(c, 3000)
            guard sqlite3_exec(c, sql, nil, nil, nil) == SQLITE_OK else { throw CommandError.failure("Idle advice fixture SQL") }
        }
        try execute("""
            CREATE TABLE peers(id TEXT,name TEXT,label TEXT,cwd TEXT,active INTEGER,until REAL);
            CREATE TABLE mail(tag TEXT,recipient TEXT,seen INTEGER,reply_to TEXT,timestamp REAL);
            INSERT INTO peers VALUES('claude:source','asker','asker','/fixture',0,4000000000);
            """)
        let mail = root.appendingPathComponent("fixture-mail")
        try #"""
        #!/usr/bin/python3
        import json,pathlib,sqlite3,sys
        root=pathlib.Path(__file__).parent
        if sys.argv[1:]==['list','--json','--snapshot']:
            with sqlite3.connect(root/'mail.sqlite') as c:
                out=[dict(name=n,label=n,harness=i.split(':')[0],session=i.split(':')[1],cwd='/fixture',live=bool(a))
                     for i,n,a in c.execute('select id,name,active from peers')]
            if any(p['name']=='voter' and p['live'] for p in out): (root/'observed-working').touch()
        elif sys.argv[1:]==['--human','read','--replies-only']:
            out=[dict(text='Amber', **{'from':'voter','in_reply_to':'ticket'})] if (root/'voted').exists() else []
        else: sys.exit(5)
        print(json.dumps(out))
        """#.write(to: mail, atomically: true, encoding: .utf8)
        let codex = root.appendingPathComponent("fixture-codex")
        try #"""
        #!/usr/bin/python3
        import json,os,pathlib,signal,sys,time
        root=pathlib.Path(__file__).parent
        assert signal.SIGCHLD not in signal.pthread_sigmask(signal.SIG_BLOCK, [])
        assert not any(k.startswith(('OPENAI_', 'ANTHROPIC_')) or k in ('CODEX_API_KEY','CODEX_ACCESS_TOKEN') for k in os.environ)
        if sys.argv[1:]==['login','status']:
            print('Logged in using API key' if (root/'api-login').exists() else 'Logged in using ChatGPT',file=sys.stderr)
            sys.exit(0)
        args=sys.argv[1:]
        assert args[args.index('-m')+1]=='gpt-6.2-sol'
        assert all(k in args for k in ['--ephemeral','--ignore-user-config','--no-daemon','forced_login_method="chatgpt"','model_reasoning_effort="high"','service_tier="ultrafast"'])
        config=next(s for s in args if s.startswith('model_catalog_json=')).split('=',1)[1]
        assert '\\/' not in config and json.loads(pathlib.Path(json.loads(config)).read_text())['models'][0]['slug']=='gpt-6.2-sol'
        excerpt=sys.stdin.read()
        q=json.loads(excerpt.splitlines()[-1]); assert q['prompt']=='Accent?' and 'UNRELATED_CANARY' not in excerpt
        ballot,=json.loads((root/'polls.json').read_text())
        assert ballot['advice']['voter']['state']=='running' and ballot['advice']['voter']['requestID']=='ticket'
        with (root/'invocations').open('a') as f: print(os.getpid(),file=f)
        if (root/'answer-during-run').exists(): (root/'voted').touch()
        time.sleep(.15)
        print(json.dumps({'choice':'2','reason':'Cool accent.','call':q['id']['call']}))
        """#.write(to: codex, atomically: true, encoding: .utf8)
        for exe in [mail,codex] { try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path) }

        let client = AgentMailClient(executable: mail)
        // The installed executable owns its defaults domain. A suite with that same
        // name returns nil. Exercise the production lookup without touching saved settings.
        if Bundle.main.bundleIdentifier == "dev.ancplua.vitals" {
            let defaults = UserDefaults.standard
            let domain = UserDefaults.argumentDomain
            let original = defaults.volatileDomain(forName: domain)
            var temporary = original
            temporary[AgentQuestionsModel.advicePreference] = true
            defaults.setVolatileDomain(temporary, forName: domain)
            defer { defaults.setVolatileDomain(original, forName: domain) }
            guard AgentQuestionsModel(client: client).automaticAdvice else {
                throw CommandError.failure("Bundled Vitals ignored its automatic advice preference")
            }
        }
        func create() -> AgentMailModel {
            let questions = AgentQuestionsModel(client: client, storage: storage, projects: projects, sessions: sessions,
                                                adviser: IdleVoterAdviser(executable: codex, home: root, timeout: 3), automaticAdvice: true)
            return AgentMailModel(client: client, database: MailDatabase(url: db), questions: questions)
        }
        func start(_ model: AgentMailModel) {
            Task { await model.questions.recoverSavedVotes(); model.questions.scheduleHandoffs() }
        }
        func wait(_ description: String, _ predicate: () -> Bool) throws {
            let limit = Date().addingTimeInterval(7)
            while !predicate(), Date()<limit { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.025)) }
            if !predicate() { throw CommandError.failure("Idle advice: "+description) }
        }
        func attempts() -> Int {
            ((try? String(contentsOf: root.appendingPathComponent("invocations"), encoding: .utf8)) ?? "").split(separator:"\n").count
        }
        func ballot(_ model: AgentMailModel) -> AgentQuestionsModel.Ballot? { model.questions.ballots.values.first }
        let first = create()
        start(first)
        try wait("watch for the missing registration") { first.questions.needsHandoffWatch }
        guard attempts()==0 else { throw CommandError.failure("An unknown voter launched advice") }
        try execute("INSERT INTO peers VALUES('codex:original','voter','voter','/fixture',1,4000000000)")
        try wait("observe a working voter without launching") { fm.fileExists(atPath: root.appendingPathComponent("observed-working").path) }
        guard attempts()==0 else { throw CommandError.failure("A working voter launched advice") }
        // The DB file event after the working-to-idle transition is sufficient even with the menu closed.
        try execute("UPDATE peers SET active=0 WHERE name='voter'")
        try wait("advice after idle transition") { ballot(first)?.advice?["voter"]?.state == .answered }
        guard attempts()==1, ballot(first)?.advice?["voter"]?.choice=="Blue",
              ballot(first)?.poll.count(for: 1)==0, ballot(first)?.poll.accepted.count==1 else {
            throw CommandError.failure("Advice changed votes or ran twice")
        }
        first.questions.setAutomaticAdvice(false)
        let restarted = create()
        start(restarted)
        try wait("persisted separate answer") { ballot(restarted)?.advice?["voter"]?.choice=="Blue" }
        try wait("watch for the original vote after relaunch") { restarted.questions.needsHandoffWatch }
        try Data().write(to: root.appendingPathComponent("voted"))
        try execute("INSERT INTO mail VALUES('late','human:local',0,NULL,strftime('%s','now'))")
        try wait("original voter can still vote") { ballot(restarted)?.poll.count(for:0)==1 }
        guard attempts()==1, ballot(restarted)?.advice?["voter"]?.choice=="Blue" else { throw CommandError.failure("Superseded original voter identity") }
        restarted.questions.setAutomaticAdvice(false)

        try fm.removeItem(at: root.appendingPathComponent("voted"))
        try Data().write(to: root.appendingPathComponent("api-login"))
        try saved.write(to: storage, atomically: true, encoding: .utf8)
        let wrongLogin=create()
        start(wrongLogin)
        try wait("reject API-key login") { ballot(wrongLogin)?.advice?["voter"]?.state == .failed }
        guard attempts()==1 else { throw CommandError.failure("Unexpected API-backed inference") }
        try fm.removeItem(at: root.appendingPathComponent("api-login"))
        var retryAccepted: Bool?
        Task {
            let unrelated = await wrongLogin.questions.retryAdvice(requestID: "unrelated")
            let requested = await wrongLogin.questions.retryAdvice(requestID: "ticket")
            retryAccepted = !unrelated && requested
        }
        try wait("retry the one eligible failure with the panel closed") {
            retryAccepted == true && ballot(wrongLogin)?.advice?["voter"]?.state == .answered
        }
        guard attempts()==2 else { throw CommandError.failure("Failed handoff retry count") }
        wrongLogin.questions.setAutomaticAdvice(false)
        guard var reserved = try JSONSerialization.jsonObject(with: Data(saved.utf8)) as? [[String:Any]] else {
            throw CommandError.failure("Invalid idle advice fixture")
        }
        reserved[0]["advice"] = ["voter":["requestID":"ticket","state":"running"]]
        try JSONSerialization.data(withJSONObject: reserved).write(to: storage, options:.atomic)
        let interrupted = create()
        start(interrupted)
        try wait("recover interrupted reservation") { ballot(interrupted)?.advice?["voter"]?.state == .failed }
        guard attempts()==2 else { throw CommandError.failure("Reran interrupted adviser") }
        interrupted.questions.setAutomaticAdvice(false)
        try saved.write(to: storage, atomically:true, encoding:.utf8)
        try (opened + #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"use"}]}}"# + "\n")
            .write(to: transcript, atomically: true, encoding: .utf8)
        let closed=create()
        var checkedClosed = false
        Task {
            await closed.questions.recoverSavedVotes()
            await closed.questions.scheduleHandoffs()?.value
            checkedClosed = true
        }
        try wait("closed ballot checked") { checkedClosed }
        guard attempts()==2, ballot(closed)?.advice==nil else { throw CommandError.failure("Adviser launched for resolved poll") }
        try opened.write(to: transcript, atomically: true, encoding: .utf8)
        try Data().write(to: root.appendingPathComponent("answer-during-run"))
        let racing = create()
        start(racing)
        try wait("real reply arriving during inference") { ballot(racing)?.advice?["voter"]?.state == .superseded }
        guard attempts()==3, ballot(racing)?.poll.count(for:0)==1, ballot(racing)?.poll.count(for:1)==0 else {
            throw CommandError.failure("Adviser race: \(attempts()) invocations; votes \(ballot(racing)?.poll.count(for:0) ?? -1), \(ballot(racing)?.poll.count(for:1) ?? -1)")
        }
    }
}
