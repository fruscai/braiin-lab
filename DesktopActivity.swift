import AppKit
import SQLite3

struct QuestionKey:Equatable {
    let thread:String,call:String,index:Int,ordinal:Int64,title:String
}

struct QuestionAnswer:Equatable {
    let ordinal:Int64,text:String
}

// Optional local Desktop metadata. No transcript columns, writes or cached status.
final class DesktopActivity {
    private var db:OpaquePointer?
    private let home=FileManager.default.homeDirectoryForCurrentUser
    init?() {
        let flags=SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(home.appendingPathComponent(".codex/state_5.sqlite").path,&db,flags,nil)==SQLITE_OK else {return nil}
        sqlite3_busy_timeout(db,30)
        guard sqlite3_exec(db,"PRAGMA query_only=ON",nil,nil,nil)==SQLITE_OK else {return nil}
    }
    deinit {sqlite3_close(db)}
    private func query(_ sql:String,_ args:[String],_ accept:(OpaquePointer)->Void)->Bool {
        var stmt:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK,let stmt else {return false}
        defer {sqlite3_finalize(stmt)}
        for (i,arg) in args.enumerated() {
            guard sqlite3_bind_text(stmt,Int32(i+1),arg,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))==SQLITE_OK else {return false}
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: accept(stmt)
            case SQLITE_DONE: return true
            default: return false
            }
        }
    }
    // Narrow the official current-account list request before loading any rows.
    func candidates(_ titles:Set<String>)->[String]? {
        guard !titles.isEmpty else {return []}
        let marks=Array(repeating:"?",count:titles.count).joined(separator:",")
        var ids=[String]()
        guard query("SELECT id FROM threads WHERE archived=0 AND name IN ("+marks+")",Array(titles),{s in
            if let p=sqlite3_column_text(s,0) {ids.append(String(cString:p))}
        }) else {return nil}
        return ids
    }
    func activeCandidates()->Set<String> {
        let uri=home.appendingPathComponent(".codex/sqlite/codex.db").absoluteString+"?mode=ro"
        guard query("ATTACH DATABASE ? AS desktop",[uri],{_ in}) else {return []}
        var ids=Set<String>()
        let sql="""
        SELECT t.id FROM threads t JOIN desktop.active_chat_turns a ON t.id=a.thread_id
          AND a.account_id=t.creator_account_id AND a.user_id=t.creator_user_id
        WHERE t.archived=0 AND a.profile=?
        """
        _=query(sql,[home.appendingPathComponent("Library/Application Support/Codex").path]){s in
            if let p=sqlite3_column_text(s,0) {ids.insert(String(cString:p))}
        }
        return ids
    }
    func runningRows(details:Set<String>)->[Chat] {
        guard let launched=NSRunningApplication.runningApplications(withBundleIdentifier:"com.openai.codex")
            .first(where:{$0.bundleURL?.path=="/Applications/ChatGPT.app" && !$0.isTerminated})?.launchDate else {return []}
        let uri=home.appendingPathComponent(".codex/sqlite/codex.db").absoluteString+"?mode=ro"
        guard query("ATTACH DATABASE ? AS catalog",[uri],{_ in}) else {return []}
        let sql="""
        WITH current AS (
          SELECT * FROM catalog.active_chat_turns
          WHERE profile=? AND observed_at_ms>=CAST(? AS INTEGER)
        )
        SELECT t.id,t.name,t.updated_at
        FROM current a JOIN threads t ON t.id=a.thread_id
          AND a.account_id=t.creator_account_id AND a.user_id=t.creator_user_id
        JOIN catalog.local_thread_catalog c ON c.thread_id=t.id
          AND c.host_id=(SELECT min(host_id) FROM catalog.local_thread_catalog_hosts
                         WHERE host_kind='local' HAVING count(*)=1)
        WHERE t.archived=0 AND t.source='vscode' AND t.attached_thread_parent_id IS NULL
          AND t.originator IN ('Codex Desktop','codex_work_desktop')
          AND length(t.name)>0 AND t.name=c.display_title
          AND c.missing_candidate=0 AND c.pending_observed_title=0
          AND NOT EXISTS (SELECT 1 FROM current b
            WHERE b.user_id<>a.user_id OR b.account_id<>a.account_id)
        """
        let profile=home.appendingPathComponent("Library/Application Support/Codex").path
        var rows=[Chat]()
        guard query(sql,[profile,String(Int64(launched.timeIntervalSince1970*1000))],{s in
            guard let id=sqlite3_column_text(s,0),let title=sqlite3_column_text(s,1),
                  UUID(uuidString:String(cString:id)) != nil else {return}
            var row=Chat(id:String(cString:id),title:String(cString:title),project:"")
            row.updated=Int(sqlite3_column_int64(s,2))
            row.activityOnly=true
            rows.append(row)
        }),!rows.isEmpty else {return []}
        apply(to:&rows,details:details)
        rows.removeAll{$0.live != "Running" || $0.turnID.isEmpty}
        let goals=home.appendingPathComponent(".codex/goals_1.sqlite").absoluteString+"?mode=ro"
        if !rows.isEmpty,query("ATTACH DATABASE ? AS goals",[goals],{_ in}) {
            for i in rows.indices {
                let id=rows[i].id
                var label="None",outcome=""
                if query("SELECT status,CASE WHEN ?='1' THEN objective END FROM goals.thread_goals WHERE thread_id=?",
                         [details.contains(id) ? "1":"0",id],{s in
                    if let state=sqlite3_column_text(s,0) {label=Chat.goalLabel(String(cString:state))}
                    if let raw=sqlite3_column_text(s,1) {outcome=summary(String(cString:raw))}
                }) {
                    rows[i].goal=label
                    rows[i].objective=outcome
                }
            }
        }
        return rows
    }
    // Empty companion windows inherit a parent's name and even its preview.
    // Only a saved child with its own user input is a separate conversation.
    func emptyCompanions()->Set<String> {
        var ids=Set<String>()
        _=query("SELECT id FROM threads WHERE archived=0 AND attached_thread_parent_id IS NOT NULL AND COALESCE(first_user_message,'')='' AND COALESCE(title,'')=''",[]){s in
            if let p=sqlite3_column_text(s,0) {ids.insert(String(cString:p))}
        }
        return ids
    }
    func attachmentParents(_ wanted:Set<String>)->[String] {
        var ids=[String]()
        let marks=wanted.isEmpty ? "NULL":Array(repeating:"?",count:wanted.count).joined(separator:",")
        _=query("SELECT DISTINCT attached_thread_parent_id FROM threads WHERE archived=0 AND attached_thread_parent_id IS NOT NULL AND length(first_user_message)>0 AND length(name)>0 AND (updated_at>=unixepoch()-259200 OR id IN ("+marks+"))",Array(wanted)){s in
            if let p=sqlite3_column_text(s,0) {ids.append(String(cString:p))}
        }
        return ids
    }
    // Desktop keeps ordinary and research conversations in a separate catalog.
    // Only fetch matching titles and explicit pins. Never read transcript payloads.
    func chatGPT(titles:Set<String>, keeping:Set<String>)->[Chat] {
        let pins=keeping.filter{$0.hasPrefix("chatgpt:")}.map{String($0.dropFirst(8))}
        guard !titles.isEmpty || !pins.isEmpty else {return []}
        let uri=home.appendingPathComponent(".codex/sqlite/codex.db").absoluteString+"?mode=ro"
        guard query("ATTACH DATABASE ? AS catalog",[uri],{_ in}) else {return []}
        func marks(_ n:Int)->String { n==0 ? "NULL" : Array(repeating:"?",count:n).joined(separator:",") }
        let sql="""
        SELECT thread_id,display_title,source_updated_at FROM catalog.local_thread_catalog
        WHERE source_kind='chatgpt' AND missing_candidate=0
        AND host_id=(SELECT min(host_id) FROM catalog.local_thread_catalog_hosts
                     WHERE host_kind='chatgpt' HAVING count(*)=1)
        AND (display_title IN (\(marks(titles.count))) OR thread_id IN (\(marks(pins.count))))
        """
        var result=[Chat]()
        guard query(sql,Array(titles)+pins,{s in
            guard let key=sqlite3_column_text(s,0),let name=sqlite3_column_text(s,1) else {return}
            let uuid=String(cString:key),title=String(cString:name)
            guard UUID(uuidString:uuid) != nil,!title.isEmpty else {return}
            var row=Chat(id:"chatgpt:"+uuid,title:title,project:"ChatGPT")
            row.goal="None"
            row.newest=sqlite3_column_double(s,2)
            row.updated=Int(sqlite3_column_int64(s,2))
            result.append(row)
        }) else {return []}
        return result
    }
    // A loopback port alone is not a relationship. Require the full link
    // in one recent assistant message from an already verified open chat.
    func previewOwner(_ url:URL,among rows:[Chat])->ThreadLink? {
        guard url.query==nil,url.fragment==nil,url.user==nil,url.password==nil,url.port != nil,
              !rows.isEmpty else {return nil}
        let file=home.appendingPathComponent(".codex/thread_history_1.sqlite").absoluteString+"?mode=ro"
        guard query("ATTACH DATABASE ? AS history",[file],{_ in}) else {return nil}
        let sql="""
        SELECT EXISTS(SELECT 1 FROM history.thread_items WHERE thread_id=? AND item_type='agentMessage'
        AND created_at_ms>=(unixepoch()-259200)*1000 AND instr(json_extract(item_json,'$.text'),?)>0)
        """
        var owners=[ThreadLink]()
        for row in rows where row.windowOpen && !row.isChatGPT {
            guard query(sql,[row.id,"]("+url.absoluteString+")"],{s in
                if sqlite3_column_int(s,0)==1 {owners.append(ThreadLink(id:row.id,title:row.title))}
            }) else {return nil}
        }
        return owners.count==1 ? owners.first:nil
    }
    // The composer can survive a turn change. Re-read the current turn at
    // the point of action rather than trusting the row that opened it.
    func confirmsRunningTurn(_ row:Chat)->Bool {
        guard !row.isChatGPT,row.parent==nil,!row.attention,row.live=="Running",
              row.turn=="inProgress",!row.turnID.isEmpty else {return false}
        var current=[Chat(id:row.id,title:row.title,project:row.project)]
        apply(to:&current,details:[])
        return current[0].live=="Running" && current[0].turnID==row.turnID
    }

    // Inspect only a newly appended user item in the exact expected turn.
    // Never treat a cleared editor or matching old message as delivery.
    func messageOrdinal(_ row:Chat,text:String?=nil,clientID:String?=nil)->Int64? {
        guard !row.turnID.isEmpty else{return nil}
        let uri=home.appendingPathComponent(".codex/thread_history_1.sqlite").absoluteString+"?mode=ro"
        guard query("ATTACH DATABASE ? AS delivery",[uri],{_ in}) else{return nil}
        var sql="SELECT MAX(rollout_ordinal) FROM delivery.thread_items WHERE thread_id=? AND turn_id=?"
        var args=[row.id,row.turnID]
        if let text {
            sql+="""
             AND item_type='userMessage' AND json_array_length(item_json,'$.content')=1
             AND json_extract(item_json,'$.content[0].type')='text'
             AND json_extract(item_json,'$.content[0].text')=?
             AND coalesce(json_array_length(item_json,'$.content[0].text_elements'),0)=0
            """
            args.append(text)
        }
        if let clientID {
            guard text != nil,!clientID.isEmpty else {return nil}
            sql+=" AND json_extract(item_json,'$.clientId')=?"
            args.append(clientID)
        }
        var result:Int64?
        guard query(sql,args,{ s in
            if sqlite3_column_type(s,0) != SQLITE_NULL {result=sqlite3_column_int64(s,0)}
        }) else{return nil}
        return result
    }

    func questionKey(thread:String,title:String,choices:[String])->QuestionKey? {
        guard !title.isEmpty,!choices.isEmpty else {return nil}
        let uri=home.appendingPathComponent(".codex/thread_history_1.sqlite").absoluteString+"?mode=ro"
        guard query("ATTACH DATABASE ? AS questions",[uri],{_ in}) else {return nil}
        let sql="""
        SELECT item_id,rollout_ordinal,json_extract(item_json,'$.questions[0].title'),
               json_extract(item_json,'$.questions[0].options'),json_array_length(item_json,'$.questions')
        FROM questions.thread_items
        WHERE thread_id=? AND item_type='agentMessage'
          AND json_extract(item_json,'$.delivery')='async'
          AND json_array_length(item_json,'$.questions')>0
        ORDER BY rollout_ordinal DESC LIMIT 1
        """
        var match:QuestionKey?
        func words(_ s:String)->String {s.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")}
        guard query(sql,[thread],{s in
            guard sqlite3_column_int(s,4)==1,let key=sqlite3_column_text(s,0),let text=sqlite3_column_text(s,2),
                  let options=sqlite3_column_text(s,3),words(String(cString:text))==words(title),
                  let labels=try? JSONDecoder().decode([String].self,from:Data(String(cString:options).utf8)),
                  labels==choices else {return}
            match=QuestionKey(thread:thread,call:String(cString:key),index:0,
                              ordinal:sqlite3_column_int64(s,1),title:String(cString:text))
        }) else {return nil}
        return match
    }

    func questionAnswers(_ key:QuestionKey)->[QuestionAnswer]? {
        let uri=home.appendingPathComponent(".codex/thread_history_1.sqlite").absoluteString+"?mode=ro"
        guard query("ATTACH DATABASE ? AS answers",[uri],{_ in}) else {return nil}
        let sql="""
        SELECT rollout_ordinal,json_extract(item_json,'$.content[0].text')
        FROM answers.thread_items
        WHERE thread_id=? AND rollout_ordinal>CAST(? AS INTEGER) AND item_type='userMessage'
          AND instr(json_extract(item_json,'$.content[0].text'),?)>0
        """
        var answers=[QuestionAnswer]()
        guard query(sql,[key.thread,String(key.ordinal),key.call],{s in
            guard let raw=sqlite3_column_text(s,1),
                  let replies=questionReplies(String(cString:raw)) else {return}
            for reply in replies {
                guard let encoded=reply["questionItemId"] as? String,
                      let fields=try? JSONSerialization.jsonObject(with:Data(encoded.utf8)) as? [Any],
                      fields.count==3,fields[0] as? String=="request_user_input_async",
                      fields[1] as? String==key.call,fields[2] as? Int==key.index,
                      reply["question"] as? String==key.title,let text=reply["answer"] as? String else {continue}
                answers.append(QuestionAnswer(ordinal:sqlite3_column_int64(s,0),text:text))
            }
        }) else {return nil}
        return answers
    }

    // One ordered query across both speakers, with a stable tie-breaker.
    private func latest(_ row:inout Chat) {
        let sql="""
        SELECT created_at_ms,item_type,CASE item_type
          WHEN 'agentMessage' THEN json_extract(item_json,'$.text')
          WHEN 'userMessage' THEN (SELECT group_concat(json_extract(value,'$.text'),' ')
            FROM json_each(item_json,'$.content') WHERE json_extract(value,'$.type')='text') END
        FROM history.thread_items WHERE thread_id=? AND item_type IN ('agentMessage','userMessage')
        ORDER BY rollout_ordinal DESC LIMIT 12
        """
        var updates=[SavedStep]()
        let ok=query(sql,[row.id]) {s in
            guard updates.count<2,let k=sqlite3_column_text(s,1),let t=sqlite3_column_text(s,2),
                  sqlite3_column_int64(s,0)>0 else {return}
            let user=String(cString:k)=="userMessage"
            guard let text=messageExcerpt(String(cString:t),user:user) else {return}
            updates.append(SavedStep((user ? "You" : "Update")+" · "+text,
                entry:["startedAtMs":sqlite3_column_double(s,0)],item:[:]))
        }
        if ok,let first=updates.first?.date,first >= (row.steps.first?.date ?? .distantPast) {
            row.steps=updates
            row.historyRead=true
        }
    }
    // A cursor for each conversation, independent of its window. Read only
    // metadata for collapsed rows. A tool event is never a reply or approval.
    private func activity(_ row:inout Chat) {
        let sql="""
        SELECT rollout_ordinal,item_type FROM history.thread_items
        WHERE thread_id=? AND item_type IN ('userMessage','agentMessage')
        ORDER BY rollout_ordinal DESC LIMIT 1
        """
        _=query(sql,[row.id]) { s in
            row.messageOrdinal=sqlite3_column_int64(s,0)
        }
        guard row.live=="Running",!row.turnID.isEmpty else {return}
        let work="""
        SELECT item_type FROM history.thread_items WHERE thread_id=? AND turn_id=?
        AND item_type IN ('commandExecution','fileChange','webSearch','mcpToolCall','agentMessage','userMessage')
        ORDER BY rollout_ordinal DESC LIMIT 1
        """
        _=query(work,[row.id,row.turnID]) { s in
            guard let p=sqlite3_column_text(s,0) else {return}
            row.eventLabel=["commandExecution":"Command","fileChange":"File edit",
                "webSearch":"Web search","mcpToolCall":"Tool call","agentMessage":"Reply",
                "userMessage":"Message"][String(cString:p)]
        }
    }
    func apply(to rows:inout [Chat],details:Set<String>) {
        guard !rows.isEmpty,let launched=NSRunningApplication.runningApplications(withBundleIdentifier:"com.openai.codex")
            .first(where:{$0.bundleURL?.path=="/Applications/ChatGPT.app" && !$0.isTerminated})?.launchDate else {return}
        for (file,alias) in [("sqlite/codex.db","desktop"),("thread_history_1.sqlite","history")] {
            let uri=home.appendingPathComponent(".codex/"+file).absoluteString+"?mode=ro"
            guard query("ATTACH DATABASE ? AS "+alias,[uri],{_ in}) else {return}
        }
        let sql="""
        SELECT a.observed_at_ms,h.status,h.started_at,h.completed_at,h.turn_id
        FROM threads t JOIN history.thread_turns h ON h.thread_id=t.id
        LEFT JOIN desktop.active_chat_turns a ON a.thread_id=t.id
          AND a.account_id=t.creator_account_id AND a.user_id=t.creator_user_id AND a.profile=?
        WHERE t.id=? AND t.archived=0 AND length(t.creator_account_id)>0 AND length(t.creator_user_id)>0
        ORDER BY h.rollout_ordinal DESC LIMIT 1
        """
        let profile=home.appendingPathComponent("Library/Application Support/Codex").path
        for i in rows.indices where !rows[i].isChatGPT {
            if details.contains(rows[i].id) {latest(&rows[i])}
            defer {
                activity(&rows[i])
                rows[i].observedAt=ProcessInfo.processInfo.systemUptime
            }
            guard rows[i].live==nil else {continue}
            var result:String?
            if query(sql,[profile,rows[i].id],{s in
                guard let p=sqlite3_column_text(s,1) else {return}
                let status=String(cString:p), seen=sqlite3_column_double(s,0)/1000
                let ended=sqlite3_column_type(s,3) != SQLITE_NULL
                if status=="inProgress",!ended,seen>=launched.timeIntervalSince1970,
                   seen+1>=sqlite3_column_double(s,2),let turn=sqlite3_column_text(s,4) {
                    // Keep the live turn and the status from the very same record.
                    // The separate history server may still end at an older turn.
                    rows[i].turnID=String(cString:turn)
                    rows[i].turn=status
                    rows[i].completedTurn=false
                    result="Running"
                }
                if sqlite3_column_type(s,0)==SQLITE_NULL,ended,["completed","failed","interrupted"].contains(status) {result="Idle"}
            }) {rows[i].live=result}
        }
    }
}

// Subscribe to local Desktop changes without starting or attaching a turn.
// Coalesce bursts and reopen rotated files. The timer covers missed events.
final class ActivityWatch {
    private let queue=DispatchQueue(label:"braiin.activity",qos:.utility)
    private var sources=[String:DispatchSourceFileSystemObject]()
    private let timer:DispatchSourceTimer
    private var scheduled=false
    private let notify:()->Void
    init(_ notify:@escaping ()->Void) {
        self.notify=notify
        timer=DispatchSource.makeTimerSource(queue:queue)
        timer.schedule(deadline:.now(),repeating:.seconds(2),leeway:.milliseconds(80))
        timer.setEventHandler { [weak self] in self?.connect();self?.schedule() }
        timer.resume()
    }
    private func schedule() {
        guard !scheduled else {return}
        scheduled=true
        queue.asyncAfter(deadline:.now()+0.25) { [weak self] in
            self?.scheduled=false
            self?.notify()
        }
    }
    private func connect() {
        let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        for file in ["thread_history_1.sqlite-wal","sqlite/codex.db-wal"] where sources[file]==nil {
            let fd=open(root.appendingPathComponent(file).path,O_EVTONLY|O_CLOEXEC)
            guard fd>=0 else {continue}
            let stream=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete,.revoke],queue:queue)
            stream.setCancelHandler {Darwin.close(fd)}
            stream.setEventHandler { [weak self] in
                guard let self,let current=self.sources[file] else {return}
                if !current.data.intersection([.rename,.delete,.revoke]).isEmpty {
                    current.cancel();self.sources[file]=nil
                }
                self.schedule()
            }
            sources[file]=stream
            stream.resume()
        }
    }
    deinit {timer.cancel();for source in sources.values {source.cancel()}}
}
