import Foundation
import CryptoKit
import AppKit
import ApplicationServices

// Use the current web title. initialRoute can still refer to the previous chat.
func chatWindows(includeMinimized:Bool=false) throws -> [(String,AXUIElement,NSRunningApplication)] {
    try WindowInventory().read().filter{includeMinimized || ax($0.1,"AXMinimized") as? Bool==false}
}
func openChatTitles() throws -> Set<String> {
    Set(try chatWindows().map{$0.0})
}
// Check only control roles and button labels for windows missing from the index.
// A blank composer or a Dot workspace is not evidence of a conversation.
func ax(_ e:AXUIElement,_ key:String)->AnyObject? {
    var out:CFTypeRef?
    AXUIElementCopyAttributeValue(e,key as CFString,&out)
    return out
}
func children(_ e:AXUIElement)->[AXUIElement] {
    ax(e,"AXChildren") as? [AXUIElement] ?? []
}
// Traverse by accessible region, not by node count. Never read conversation text.
func hasChatControls(_ window:AXUIElement)->Bool {
    var stack=[window],share=false,newChat=false
    let until=ProcessInfo.processInfo.systemUptime+0.4
    while let e=stack.popLast(),ProcessInfo.processInfo.systemUptime<until {
        guard let role=ax(e,"AXRole") as? String else {continue}
        if role=="AXButton" {
            let label=ax(e,"AXDescription") as? String ?? ""
            if label.hasPrefix("Jump to user message ") || label=="Copy message" {return true}
            if label=="Share" {share=true}
            if label=="New chat" {newChat=true}
            if share && newChat {return true}
        } else if ["AXWindow","AXWebArea","AXGroup","AXToolbar","AXSplitGroup","AXScrollArea"].contains(role) {
            if ["AXLandmarkNavigation","AXLandmarkComplementary"].contains(ax(e,"AXSubrole") as? String ?? "") {continue}
            stack+=children(e).reversed()
        }
    }
    return false
}

// Only an interactive question form in the main region of the exact
// conversation is evidence. Never read answers, message text or sidebar badges.
func pendingQuestion(_ window:AXUIElement,title:String)->LiveQuestion? {
    var stack=[(window,false,false)]
    let until=ProcessInfo.processInfo.systemUptime+0.38
    while let (node,inWeb,inMain)=stack.popLast(), ProcessInfo.processInfo.systemUptime<until {
        let role=ax(node,"AXRole") as? String ?? ""
        guard ["AXWindow","AXGroup","AXWebArea","AXScrollArea","AXSplitGroup"].contains(role) else {continue}
        if role=="AXWebArea" && (inWeb || ax(node,"AXTitle") as? String != title) {continue}
        let web=inWeb || role=="AXWebArea"
        let sub=ax(node,"AXSubrole") as? String ?? ""
        if ["AXLandmarkNavigation","AXLandmarkComplementary","AXLandmarkBanner","AXTabPanel"].contains(sub) {continue}
        let main=web && (inMain || sub=="AXLandmarkMain")
        let kids=children(node)
        if main && kids.count>=5 && kids.count<=32 {
            var buttons=Set<String>(),field=false,question=false,enabledSkip=false
            for kid in kids {
                switch ax(kid,"AXRole") as? String {
                case "AXButton":
                    let name=ax(kid,"AXTitle") as? String ?? ""
                    buttons.insert(name)
                    if name=="Skip" && ax(kid,"AXEnabled") as? Bool==true {enabledSkip=true}
                case "AXRadioGroup","AXTextArea": field=true
                case "AXStaticText":
                    if buttons.isEmpty && ax(kid,"AXValue") as? String=="Question" {question=true}
                default:break
                }
            }
            if field && question && enabledSkip && buttons.isSuperset(of:["Dismiss","Send"]) {
                // Read the prompt between the form heading and first answer control.
                // Buttons, answer choices and the editable answer are never traversed.
                var fragments=[String]()
                func collect(_ child:AXUIElement,depth:Int) {
                    guard depth<6,fragments.count<32,ProcessInfo.processInfo.systemUptime<until else {return}
                    switch ax(child,"AXRole") as? String {
                    case "AXStaticText":
                        if let value=ax(child,"AXValue") as? String,!value.isEmpty,value != "Question" {fragments.append(value)}
                    case "AXGroup","AXHeading","AXParagraph":
                        for part in children(child) {collect(part,depth:depth+1)}
                    default:break
                    }
                }
                for kid in kids {
                    if ["AXRadioGroup","AXTextArea"].contains(ax(kid,"AXRole") as? String ?? "") {break}
                    collect(kid,depth:0)
                }
                return LiveQuestion(node,fragments.joined(separator:" "))
            }
        }
        stack+=kids.map{($0,web,main)}
    }
    return nil
}

// A standalone Page has no conversation controls. Check the actual editor
// before filtering unidentified windows. Never read its contents.
private func pageEditor(_ window:AXUIElement,title:String)->Bool {
    var queue=[window],i=0
    let until=ProcessInfo.processInfo.systemUptime+0.28
    while i<queue.count && i<450 && ProcessInfo.processInfo.systemUptime<until {
        let e=queue[i];i+=1
        guard let role=ax(e,"AXRole") as? String else {continue}
        if role=="AXWebArea",ax(e,"AXTitle") as? String != title {continue}
        if role=="AXTextArea" {
            if ax(e,"AXTitle") as? String=="Page document" {return true}
            continue
        }
        if ["AXButton","AXStaticText","AXLink","AXHeading"].contains(role) {continue}
        if ["AXLandmarkNavigation","AXLandmarkComplementary"].contains(ax(e,"AXSubrole") as? String ?? "") {continue}
        queue+=children(e)
    }
    return false
}

private struct WebSignals {
    var pages=Set<String>()
    var running=false,document=false,composer=false
    init(_ window:AXUIElement,title:String) {
        var stack=[window]
        let until=ProcessInfo.processInfo.systemUptime+0.32
        var stop=false
        while let e=stack.popLast(),ProcessInfo.processInfo.systemUptime<until {
            guard let role=ax(e,"AXRole") as? String else {continue}
            if role=="AXWebArea",ax(e,"AXTitle") as? String != title {return}
            if role=="AXLink" || role=="AXButton" {
                let label=(ax(e,"AXTitle") as? String).flatMap{$0.isEmpty ? nil:$0} ?? ax(e,"AXDescription") as? String ?? ""
                if role=="AXLink",label.hasPrefix("Open "),label.hasSuffix(" beside chat"),
                   let url=ax(e,"AXURL") as? URL,url.host=="chatgpt.com",url.path.hasPrefix("/space/page_") {
                    pages.insert(String(label.dropFirst(5).dropLast(" beside chat".count)))
                }
                if role=="AXButton" {
                    if label.hasPrefix("Jump to heading 1: ") {document=true}
                    if ["Dictate","Start Voice"].contains(label) {composer=true}
                    if ["Stop","Stop generating","Stop response","Stop streaming","Stop research"].contains(label), ax(e,"AXEnabled") as? Bool==true {
                        if label=="Stop" {stop=true} else {running=true}
                    }
                }
            } else if ["AXWindow","AXGroup","AXWebArea","AXScrollArea","AXList","AXSplitGroup","AXToolbar","AXGenericElement"].contains(role) {
                if ["AXLandmarkNavigation","AXLandmarkBanner"].contains(ax(e,"AXSubrole") as? String ?? "") {continue}
                stack+=children(e)
            }
        }
        running = running || (stop && composer)
    }
}

// Desktop's sidebar exposes Needs input as a direct status child of the
// thread button, even when the running server has no activeFlags.
private func sidebarInput(_ windows:[AXUIElement],titles:Set<String>)->Set<String> {
    guard !titles.isEmpty else {return []}
    var result=Set<String>()
    let until=ProcessInfo.processInfo.systemUptime+0.5
    for window in windows {
        var stack=[window]
        while let node=stack.popLast(),ProcessInfo.processInfo.systemUptime<until {
            let sub=ax(node,"AXSubrole") as? String ?? ""
            if sub=="AXLandmarkNavigation" {
                var buttons=children(node),seen=Set<String>(),duplicates=Set<String>(),waiting=Set<String>()
                while let item=buttons.popLast(),ProcessInfo.processInfo.systemUptime<until {
                    let role=ax(item,"AXRole") as? String ?? ""
                    if role=="AXButton" {
                        guard let title=ax(item,"AXTitle") as? String,titles.contains(title) else {continue}
                        if !seen.insert(title).inserted {duplicates.insert(title)}
                        if children(item).contains(where:{
                            ax($0,"AXRole") as? String=="AXStaticText" && ax($0,"AXValue") as? String=="Needs input"
                        }) {waiting.insert(title)}
                    } else if ["AXGroup","AXList","AXScrollArea"].contains(role) {buttons+=children(item)}
                }
                if buttons.isEmpty {result.formUnion(waiting.subtracting(duplicates))}
                break
            }
            if ["AXLandmarkMain","AXLandmarkBanner"].contains(sub) {continue}
            if ["AXWindow","AXGroup","AXWebArea","AXSplitGroup","AXScrollArea"].contains(ax(node,"AXRole") as? String ?? "") {stack+=children(node)}
        }
    }
    return result
}

func showChatWindow(_ row:Chat)->Bool {
    if let menu=row.menuWindow {
        guard let current=desktopMenuWindows()[row.title],CFEqual(current,menu) else{return false}
        return AXUIElementPerformAction(current,kAXPressAction as CFString) == .success
    }
    if let w=row.desktopWindow,row.isChatGPT,WindowInventory.title(w)==row.title {
        if let url=row.previewURL,WindowInventory.preview(w,title:row.title) != url {return false}
        var pid:pid_t=0
        guard AXUIElementGetPid(w,&pid) == .success,let app=NSRunningApplication(processIdentifier:pid),
              app.bundleURL?.path=="/Applications/ChatGPT.app" else {return false}
        _=app.activate(options:[])
        return AXUIElementPerformAction(w,kAXRaiseAction as CFString) == .success
    }
    guard row.previewURL==nil,row.isChatGPT,let matches=try? chatWindows(includeMinimized:true).filter({$0.0==row.title}),
          let (_,window,app)=matches.first else {return false}
    if row.windowOnly {
        guard matches.count==1,hasChatControls(window) else {return false}
    } else {
        guard DesktopActivity()?.chatGPT(titles:[row.title],keeping:[]).map({$0.id})==[row.id],
              DesktopActivity()?.candidates([row.title])?.isEmpty==true else {return false}
    }
    _=AXUIElementSetAttributeValue(window,"AXMinimized" as CFString,kCFBooleanFalse)
    _=app.activate(options:[])
    return AXUIElementPerformAction(window,kAXRaiseAction as CFString) == .success
}

typealias Object = [String: Any]
struct GoalRejection:Error {let message:String}
enum Failure: Error { case disconnected, invalid, rejected }

// Only GoalChange.commit sends setGoal after explicit review.
enum Query: String {
    case steer = "turn/steer"
    case list = "thread/list", hello = "initialize", loaded = "thread/loaded/list", read = "thread/read"
    case clearGoal = "thread/goal/clear", setGoal = "thread/goal/set", goal = "thread/goal/get", turns = "thread/turns/list", items = "thread/items/list"
}

final class Connection {
    private let task = Process(), input = Pipe(), output = Pipe()
    private var sequence = 0, pending = Data()
    static let binary = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"

    init(socket: String? = nil) throws {
        task.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        if let path = socket {
            task.executableURL = URL(fileURLWithPath: Self.binary)
            task.arguments = ["app-server","proxy","--sock",path]
        } else {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            task.arguments = ["-p","(version 1) (allow default) (deny network*)",Self.binary,"app-server","--listen","stdio://"]
        }
        try task.run()
        do {
            _ = try ask(.hello, ["clientInfo":["name":"braiin_lab","version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.4.5"],"capabilities":["experimentalApi":true]])
            try send(["method":"initialized"])
        } catch { stop(); throw error }
    }
    func stop() {
        try? input.fileHandleForWriting.close()
        if task.isRunning { task.terminate() }
    }
    deinit { stop() }
    private func send(_ message: Object) throws {
        guard task.isRunning else { throw Failure.disconnected }
        var bytes = try JSONSerialization.data(withJSONObject: message)
        bytes.append(10)
        try input.fileHandleForWriting.write(contentsOf: bytes)
    }
    func ask(_ method: Query, _ params: Object) throws -> Object {
        sequence += 1
        try send(["id":sequence,"method":method.rawValue,"params":params])
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        let handle = output.fileHandleForReading
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let end = pending.firstIndex(of: 10) {
                let line = pending.prefix(upTo:end)
                pending.removeSubrange(...end)
                guard let msg = try JSONSerialization.jsonObject(with: line) as? Object,
                      msg["method"] == nil, msg["id"] as? Int == sequence else { continue }
                guard let result = msg["result"] as? Object else {
                    if method == .setGoal || method == .clearGoal,let reason=(msg["error"] as? Object)?["message"] as? String {
                        throw GoalRejection(message:reason)
                    }
                    throw Failure.rejected
                }
                return result
            }
            var fd = pollfd(fd:handle.fileDescriptor,events:Int16(POLLIN),revents:0)
            let rc = poll(&fd,1,250)
            if rc == 0 { continue }
            guard rc > 0, pending.count < 8*1024*1024 else { throw Failure.disconnected }
            let bytes = handle.availableData
            guard !bytes.isEmpty else { throw Failure.disconnected }
            pending.append(bytes)
        }
        throw Failure.disconnected
    }
    static func desktopOwner(for thread:String)->Connection? {
        guard let path=ownerSocket(),let c=try? Connection(socket:path),
              let loaded=try? c.loadedIDs(),loaded.contains(thread) else {return nil}
        return c
    }

    // Read-only until the explicit user action. Reject a stale row even
    // when the same chat has started another turn in the meantime.
    func canSteer(_ row:Chat)throws->Bool {
        guard !row.isChatGPT,row.parent==nil,!row.attention,row.live=="Running",
              row.turn=="inProgress",!row.turnID.isEmpty else{return false}
        let meta=try metadata(row.id)
        guard meta["name"] as? String==row.title,meta["canAcceptDirectInput"] as? Bool != false,let status=meta["status"] as? Object,
              status["type"] as? String=="active",let flags=status["activeFlags"] as? [String],flags.isEmpty else{return false}
        let page=try ask(.turns,["threadId":row.id,"limit":1,"sortDirection":"desc","itemsView":"notLoaded"])
        guard let turn=(page["data"] as? [Object])?.first else{return false}
        return turn["id"] as? String==row.turnID && turn["status"] as? String=="inProgress"
    }

    func loadedIDs() throws -> Set<String> {
        var result = Set<String>(), params:Object = [:]
        for _ in 0..<32 {
            let page = try ask(.loaded, params)
            guard let ids = page["data"] as? [String] else { throw Failure.invalid }
            result.formUnion(ids)
            if page["nextCursor"] is NSNull { return result }
            guard let cursor = page["nextCursor"] as? String else { throw Failure.invalid }
            params["cursor"] = cursor
        }
        throw Failure.invalid
    }
    func metadata(_ id:String) throws -> Object {
        guard let t = try ask(.read, ["threadId":id,"includeTurns":false])["thread"] as? Object,
              t["id"] as? String == id, let origin = t["originator"] as? String,
              ["Codex Desktop","codex_work_desktop"].contains(origin) else { throw Failure.invalid }
        return t
    }
}

// Desktop may pass global configuration flags before the subcommand.
func isDesktopServer(_ executable:String, _ command:String, _ parent:String) -> Bool {
    guard executable == Connection.binary, command.hasPrefix(executable + " "),
          parent.hasPrefix("/Applications/ChatGPT.app/Contents/") else { return false }
    let args = command.dropFirst(executable.count).split(separator:" ")
    guard let index = args.firstIndex(of:"app-server") else { return false }
    let next = args.dropFirst(index+1).first
    return next?.hasPrefix("-") ?? true
}

// Only consider a private socket held by the bundled Desktop server itself.
func ownerSocket() -> String? {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let dir = URL(fileURLWithPath:"/private/tmp/codex-daemon-\(geteuid())")
    let standard = home.appendingPathComponent(".codex/app-server-control/app-server-control.sock")
    let candidates = [standard] + ((try? fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)) ?? []).filter {
        $0.lastPathComponent.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil
    }
    func owned(_ url:URL, _ type:FileAttributeType) -> Bool {
        guard let a = try? fm.attributesOfItem(atPath:url.path) else { return false }
        return a[.type] as? FileAttributeType == type && a[.ownerAccountID] as? UInt32 == geteuid()
            && (a[.posixPermissions] as? Int ?? 511) & 0o077 == 0
    }
    func lines(_ tool:String,_ args:[String]) -> [String] {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath:tool); p.arguments = args
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding:data,as:UTF8.self).split(separator:"\n").map(String.init)
    }
    for path in Set(candidates.map({$0.resolvingSymlinksInPath()})) {
        guard owned(path,.typeSocket),owned(path.deletingLastPathComponent(),.typeDirectory) else { continue }
        let pids = lines("/usr/sbin/lsof",["-nP","-t",path.path])
        guard pids.count == 1, let pid = pids.first, Int(pid) != nil,
              let executable = lines("/bin/ps",["-p",pid,"-o","comm="]).first,
              let command = lines("/bin/ps",["-ww","-p",pid,"-o","args="]).first,
              let parent = lines("/bin/ps",["-p",pid,"-o","ppid="]).first?.trimmingCharacters(in:.whitespaces),
              let parentPath = lines("/bin/ps",["-p",parent,"-o","comm="]).first,
              isDesktopServer(executable,command,parentPath)
        else { continue }
        return path.path
    }
    return nil
}

struct SavedStep {
    let text:String
    let fullText:String
    let date:Date?
    let symbol:String
    let speaker:String
    private static func preview(_ body:String,line:String)->String {
        guard line.count>320 else {return body}
        var sentences=[String]()
        line.enumerateSubstrings(in:line.startIndex..<line.endIndex,options:.bySentences){part,_,_,_ in
            if let part {sentences.append(part.trimmingCharacters(in:.whitespacesAndNewlines))}
        }
        let lead=sentences.first ?? line
        let first=lead.prefix(135)
        let start=lead.count<=135 ? lead:String(first.prefix(upTo:first.lastIndex(of:" ") ?? first.endIndex))
        let action=sentences.dropFirst().last(where:{$0.contains("?") || $0.range(of:#"(?i)\b(next|please|need you|click|choose|confirm|approve|reply|open|try)\b"#,options:.regularExpression) != nil})
        let end=action ?? sentences.last ?? line
        let tail=end.suffix(145)
        let last=end.count<=145 ? end:String(tail.drop(while:{$0 != " "}).dropFirst())
        return start+" …"+(last.isEmpty ? "":" "+last)+(action != nil && action != sentences.last ? " …":"")
    }
    init(_ summary:String,entry:Object,item:Object) {
        let pair=summary.components(separatedBy:" · ")
        let label=pair.first ?? ""
        speaker=label=="You" ? "You" : label=="Update" ? "Codex" : label
        let body=pair.count>1 ? pair.dropFirst().joined(separator:" · ") : summary
        fullText=body
        let line=body.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
        text=Self.preview(body,line:line)
        switch label {
        case "You":symbol="person.fill"
        case "Update":symbol="bubble.left.fill"
        case "Asked":symbol="bubble.left"
        case "Next":symbol="arrow.right.circle"
        case "Blocker":symbol="exclamationmark.circle"
        case "Changed":symbol="square.and.pencil"
        case "Read":symbol="chevron.right"
        default:symbol="checkmark.circle"
        }
        let ms=(entry["startedAtMs"] as? Double) ?? (item["startedAtMs"] as? Double) ?? (item["completedAtMs"] as? Double)
        date=ms.flatMap{$0>0 ? Date(timeIntervalSince1970:$0/1000) : nil}
    }
}

struct ThreadLink:Hashable {let id:String,title:String}
struct Chat: Identifiable {
    var parent:ThreadLink?
    var desktopWindow:AXUIElement?
    var menuWindow:AXUIElement?
    var previewURL:URL?
    var document=false
    var question:LiveQuestion?
    var prompt:String? {question?.text}
    let id:String, title:String, project:String
    var goal = "Unavailable", objective = "", turn = "", itemID = ""
    var rawGoal="",rawState=""
    var budget:Int?,goalCreated:Int?
    var windowOnly:Bool {id.hasPrefix("window:")}
    var isChatGPT:Bool {windowOnly || id.hasPrefix("chatgpt:")}
    // The integration identifies the source, independently of Goal state or folder.
    var sourceName:String {isChatGPT ? "ChatGPT" : "Codex"}
    var windowOpen=false
    var live:String?
    var updated = 0
    var steps = [SavedStep]()
    var messageOrdinal:Int64?
    var eventLabel:String?
    var observedAt:TimeInterval=0
    var turnID = ""
    var newest:Double = 0
    var historyRead = false
    var completedTurn = false
    var ownerReady=false
    var activityOnly=false
    static func goalLabel(_ state:String)->String {
        switch state {
        case "active":return "Active"
        case "complete":return "Complete"
        case "paused":return "Paused"
        case "blocked":return "Blocked"
        case "budgetLimited","budget_limited":return "Budget limit"
        case "usageLimited","usage_limited":return "Usage limit"
        default:return "Unknown"
        }
    }
    var sidebarInputReported=false
    var attention:Bool { live?.contains("Approval") == true || live?.contains("Question") == true }
    var link:URL { URL(string:"codex://threads/" + id)! }
}

func editableGoal(_ raw:String)->String {
    guard raw.contains("\\\n") || raw.contains("&#x20;") || raw.contains("&amp;#x20;") else {return raw}
    if (try? JSONSerialization.jsonObject(with:Data(raw.utf8))) is Object {return raw}
    return raw.replacingOccurrences(of:"\\\n",with:"\n")
        .replacingOccurrences(of:"(?m)^(&amp;#x20;|&#x20;)",with:" ",options:.regularExpression)
}
func summary(_ raw:String) -> String {
    let clean=editableGoal(raw)
    var value = clean
    if let obj = try? JSONSerialization.jsonObject(with:Data(clean.utf8)) as? Object,
       let v = obj.first(where:{$0.key.lowercased()=="outcome"})?.value {
        value = (v as? [String])?.joined(separator:" ") ?? v as? String ?? clean
    }
    return value.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
}

func questionReplies(_ raw:String)->[Object]? {
    let start="<send_user_message_question_reply>",end="</send_user_message_question_reply>"
    let text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
    guard text.hasPrefix(start),text.hasSuffix(end) else {return nil}
    let payload=text.dropFirst(start.count).dropLast(end.count)
    return try? JSONSerialization.jsonObject(with:Data(payload.utf8)) as? [Object]
}

// Only public messages, in their saved order. Never turn a historical
// question into a pending request or rank a sentence by keywords.
func messageExcerpt(_ raw:String, user:Bool)->String? {
    var body=raw
    if user,let replies=questionReplies(raw) {
        body=replies.compactMap{$0["answer"] as? String}.joined(separator:"\n")
    }
    if user,let header=raw.range(of:"## My request:") {body=String(raw[header.upperBound...])}
    if !user,let start=raw.range(of:"<message>") {
        let rest=raw[start.upperBound...]
        body=String(rest.prefix(upTo:rest.range(of:"</message>")?.lowerBound ?? rest.endIndex))
    } else if raw.contains("<heartbeat>") {return nil}
    let cleaned=body
        .replacingOccurrences(of:#"(?is)<(style|script|pre|code)\b[^>]*>.*?(?:</\1\s*>|\z)"#,with:" ",options:.regularExpression)
        .replacingOccurrences(of:#"(?ms)^\h*(`{3,}|~{3,})[^\n]*\n.*?(?:^\h*\1\h*$|\z)"#,with:" ",options:.regularExpression)
        .replacingOccurrences(of:#"(?i)</?(?:message|heartbeat|automation_id|decision|div|p|br|li|span|strong|b|em|i|a|ul|ol|h[1-6])\b[^>]*>"#,with:" ",options:.regularExpression)
        .replacingOccurrences(of:#"(?m)^\h*[-*•]\h+"#,with:"",options:.regularExpression)
        .replacingOccurrences(of:"**",with:"").replacingOccurrences(of:"`",with:"")
        .replacingOccurrences(of:#"\[([^\]]+)\]\([^)]+\)"#,with:"$1",options:.regularExpression)
    let text=cleaned.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !text.isEmpty,!text.hasPrefix("<"),!text.hasPrefix("::") else {return nil}
    return text
}

func messageStep(_ item:Object,entry:Object)->SavedStep? {
    let kind=item["type"] as? String
    guard kind=="userMessage" || kind=="agentMessage" else {return nil}
    let user=kind=="userMessage"
    let raw=user ? (item["content"] as? [Object])?.compactMap{$0["text"] as? String}.joined(separator:" ") : item["text"] as? String
    guard let raw,let excerpt=messageExcerpt(raw,user:user) else {return nil}
    return SavedStep((user ? "You" : "Update")+" · "+excerpt,entry:entry,item:item)
}

struct RecentChat:Identifiable,Equatable {
    let id:String,title:String
}

final class Reader {
    private let inventory=WindowInventory()
    func verifiedWindow(_ row:Chat)->AXUIElement? {
        guard let prior=row.desktopWindow,!row.windowOnly,row.parent==nil,
              let candidates=try? inventory.read().filter({$0.0==row.title && ax($0.1,"AXMinimized") as? Bool==false}),
              candidates.count==1,CFEqual(prior,candidates[0].1),
              let db=DesktopActivity(),let ids=db.candidates([row.title]) else {return nil}
        let empty=db.emptyCompanions()
        let codex=ids.filter{!empty.contains($0)}
        let ordinary=db.chatGPT(titles:[row.title],keeping:[]).map{$0.id}
        guard row.isChatGPT ? ordinary==[row.id] && codex.isEmpty : codex==[row.id] && ordinary.isEmpty else {return nil}
        return prior
    }
    private(set) var recent=[RecentChat]()
    private(set) var windowsUnavailable=false
    // Called only from the serial read queue. The Desktop owner and writer are separate.
    func reconnect() {
        saved=nil
        recent=[]
        matchingCodexTitles=[]
        verifiedWindows=[:]
    }
    private var saved:Connection?
    private var matchingCodexTitles=Set<String>()
    private var openChildren=Set<String>()
    private var ambiguousTitles=Set<String>()
    private var verifiedWindows=[String:AXUIElement]()
    // Open windows can be older than the cutoff. Check uniqueness across the local index.
    private func indexed(_ connection:Connection, keeping:Set<String>, titles:Set<String>?, catalogTitles:Set<String>,tabs:[String:Set<String>]) throws -> [Object] {
        let cutoff = Int(Date().timeIntervalSince1970) - 72*3600
        let base:Object = ["currentAccountOnly":true,"archived":false,"useStateDbOnly":true,
                           "sortKey":"updated_at","sortDirection":"desc","limit":50]
        var rows = [Object](), seen = Set<String>()
        let index=DesktopActivity()
        let candidates=index?.candidates(titles ?? [])
        let empty=index?.emptyCompanions() ?? []
        func collect(_ page:Object, pinned:Bool) throws -> Bool {
            guard let data = page["data"] as? [Object] else { throw Failure.invalid }
            for t in data {
                guard let time = t["updatedAt"] as? Int else { throw Failure.invalid }
                if candidates != nil && !pinned && time < cutoff { return false }
                guard let id = t["id"] as? String, UUID(uuidString:id) != nil,
                      ["Codex Desktop","codex_work_desktop"].contains(t["originator"] as? String ?? ""),
                      !(t["parentThreadId"] is String),
                      !empty.contains(id),
                      seen.insert(id).inserted else { continue }
                rows.append(t)
            }
            return true
        }
        var args = base
        for index in 0..<32 {
            let page = try connection.ask(.list,args)
            guard try collect(page,pinned:false), let cursor = page["nextCursor"] as? String else { break }
            if index==31 && titles != nil { throw Failure.invalid }
            args["cursor"] = cursor
        }
        let tabIDs=index?.candidates(Set(tabs.values.flatMap{$0})) ?? []
        let parents=index?.attachmentParents(keeping.union(candidates ?? []).union(tabIDs)) ?? []
        for parent in parents {
            var request=base
            request["attachedToThreadId"]=parent
            if let page=try? connection.ask(.list,request) {_ = try? collect(page,pinned:true)}
        }
        // Reuse the index page. No extra Goal or history reads for the pin chooser.
        recent=rows.compactMap { t in
            guard let id=t["id"] as? String,let name=t["name"] as? String,!name.isEmpty,
                  let updated=t["updatedAt"] as? Int,updated>=cutoff else {return nil}
            return RecentChat(id:id,title:name)
        }
        let extra = Array(keeping.union(candidates ?? []).subtracting(seen))
        for index in stride(from:0,to:extra.count,by:50) {
            var request = base
            request["includedThreadIds"] = Array(extra.dropFirst(index).prefix(50))
            _ = try collect(connection.ask(.list,request),pinned:true)
        }
        if let titles {
            let matches=rows.filter { titles.contains($0["name"] as? String ?? "") }
            let groups=Dictionary(grouping:matches){$0["name"] as? String ?? ""}
            matchingCodexTitles=Set(groups.filter{$0.value.count==1 && !catalogTitles.contains($0.key)}.keys)
            ambiguousTitles=Set(groups.keys).subtracting(matchingCodexTitles)
            let unique=Set(groups.filter{!catalogTitles.contains($0.key)}.values.compactMap { $0.count==1 ? $0.first?["id"] as? String : nil })
            let parentsByID=Dictionary(uniqueKeysWithValues:matches.compactMap{t -> (String,String)? in
                guard let id=t["id"] as? String,unique.contains(id),let name=t["name"] as? String else{return nil}
                return (id,name)
            })
            let attached=rows.filter{t in
                guard let pid=t["attachedToThreadId"] as? String,let parent=parentsByID[pid],let child=t["name"] as? String else {return false}
                return tabs[parent]?.contains(child)==true
            }
            let keyed=Dictionary(grouping:attached){ ($0["attachedToThreadId"] as? String ?? "")+"|"+($0["name"] as? String ?? "") }
            openChildren=Set(keyed.values.compactMap{$0.count==1 ? $0.first?["id"] as? String:nil})
            return rows.filter { guard let id=$0["id"] as? String else {return false}
                return unique.contains(id) || keeping.contains(id) || openChildren.contains(id) }
        }
        return rows.filter{keeping.contains($0["id"] as? String ?? "")}
    }
    func snapshot(_ selection:[String]?, keeping:Set<String>, details:Set<String>, windows:Bool=false) throws -> [Chat] {
        do {
            recent=[]
            windowsUnavailable=false
            openChildren=[]
            if saved == nil { saved = try Connection() }
            guard let c = saved else { throw Failure.disconnected }
            var rows = [Chat]()
            let records:[Object]
            var ordinary=[Chat]()
            var inputTitles=Set<String>()
            var observedWindows=[(String,AXUIElement,NSRunningApplication)]()
            if let selection {
                records = selection.compactMap { try? c.metadata($0) }
            } else {
                var available=[DesktopWindow]()
                if windows {
                    do {available=try inventory.read()}
                    catch {windowsUnavailable=true}
                }
                let open=available.filter{ax($0.1,"AXMinimized") as? Bool==false}
                observedWindows=open
                let titles=Set(open.map{$0.0})
                let catalog=DesktopActivity()?.chatGPT(titles:Set(available.map{$0.0}),keeping:keeping) ?? []
                let groups=Dictionary(grouping:catalog,by:{$0.title})
                // The sidebar is a diagnostic comparison only. It is never
                // authoritative for a request, activity, sorting or dismissal.
                if CommandLine.arguments.contains("--compare-sidebar") {
                    inputTitles=sidebarInput(open.map{$0.1},titles:titles)
                }
                matchingCodexTitles=[]
                let active=DesktopActivity()?.activeCandidates() ?? []
                var tabs=[String:Set<String>]()
                for (title,window,_) in open where groups[title]==nil && open.filter({$0.0==title}).count==1 {
                    let names=openSideTabs(window,parentTitle:title)
                    if !names.isEmpty {tabs[title]=names}
                }
                records = try indexed(c,keeping:keeping.filter{!$0.hasPrefix("chatgpt:")}.union(active),
                                      titles:windows ? titles:nil,catalogTitles:Set(groups.keys),tabs:tabs)
                // Window-only identity is temporary. Do not guess an ID, Goal or activity.
                // A unique saved match automatically takes its place on the next poll.
                let unknown=titles.subtracting(groups.keys).subtracting(matchingCodexTitles).subtracting(ambiguousTitles)
                verifiedWindows=verifiedWindows.filter{unknown.contains($0.key)}
                for title in unknown {
                    guard !["ChatGPT","New chat"].contains(title),
                          let window=open.first(where:{$0.0==title})?.1 else {continue}
                    let preview=WindowInventory.preview(window,title:title)
                    let page=preview==nil && pageEditor(window,title:title)
                    if !page && preview==nil && verifiedWindows[title].map({CFEqual($0,window)}) != true {
                        guard hasChatControls(window) else {continue}
                        verifiedWindows[title]=window
                    }
                    let key=SHA256.hash(data:Data(title.utf8)).prefix(16).map{String(format:"%02x",$0)}.joined()
                    var pending=Chat(id:"window:"+key,title:title,project:"ChatGPT")
                    pending.previewURL=preview
                    pending.document=page || preview != nil
                    pending.goal="None"
                    pending.windowOpen=true
                    ordinary.append(pending)
                }
                for var chat in catalog {
                    chat.windowOpen=titles.contains(chat.title) && !ambiguousTitles.contains(chat.title) && groups[chat.title]?.count==1 && !matchingCodexTitles.contains(chat.title)
                    if !chat.windowOpen,groups[chat.title]?.count==1,!ambiguousTitles.contains(chat.title),
                       let w=available.first(where:{$0.0==chat.title}),WebSignals(w.1,title:chat.title).running {
                        chat.live="Running"
                    }
                    if chat.windowOpen || keeping.contains(chat.id) || chat.live=="Running" {
                        ordinary.append(chat)
                        recent.append(RecentChat(id:chat.id,title:chat.title))
                    }
                }
            }
            // Use a named window only for navigation until its editor or
            // conversation can be inspected. Never infer a Goal or request.
            if windows && !windowsUnavailable && selection==nil {
                let known=Set(observedWindows.map{ title,_,_ in
                    title.hasSuffix(" - ChatGPT") ? String(title.dropLast(" - ChatGPT".count)):title
                })
                let savedTitles=Set(records.compactMap{$0["name"] as? String}).union(ordinary.map{$0.title})
                for (name,menu) in desktopMenuWindows() where !known.contains(name) && !savedTitles.contains(name) {
                    let key=SHA256.hash(data:Data(name.utf8)).prefix(16).map{String(format:"%02x",$0)}.joined()
                    var pending=Chat(id:"window:"+key,title:name,project:"ChatGPT")
                    pending.windowOpen=true;pending.menuWindow=menu;pending.goal="None"
                    ordinary.append(pending)
                }
            }
            var owners=[String:Set<ThreadLink>]()
            for i in ordinary.indices where ordinary[i].windowOpen {
                let item=ordinary[i],matches=observedWindows.filter{$0.0==item.title}
                guard matches.count==1 else {continue}
                ordinary[i].desktopWindow=matches[0].1
                if ordinary[i].document {continue}
                let signals=WebSignals(matches[0].1,title:item.title)
                if signals.running {ordinary[i].live="Running"}
                ordinary[i].document=signals.document && item.windowOnly
                if details.contains(item.id),!ordinary[i].document {
                    ordinary[i].steps=visibleMessages(matches[0].1,title:item.title)
                }
                for page in signals.pages {owners[page,default:[]].insert(ThreadLink(id:item.id,title:item.title))}
            }
            for i in ordinary.indices where ordinary[i].windowOnly {
                let title=ordinary[i].title
                let key=title.hasSuffix(" - ChatGPT") ? String(title.dropLast(" - ChatGPT".count)):title
                if let links=owners[key],links.count==1,let parent=links.first,parent.id != ordinary[i].id {
                    ordinary[i].parent=parent
                    ordinary[i].document=true
                }
            }
            for t in records {
                guard let id = t["id"] as? String else { continue }
                do {
                    var row=try read(id,c,t,details.contains(id))
                    if let parent=t["attachedToThreadId"] as? String,UUID(uuidString:parent) != nil,
                       let name=try? c.metadata(parent)["name"] as? String {
                        row.parent=ThreadLink(id:parent,title:name)
                    }
                    if openChildren.contains(id) {row.windowOpen=true}
                    rows.append(row)
                }
                catch Failure.rejected { continue }
                catch Failure.invalid { continue }
            }
            DesktopActivity()?.apply(to:&rows,details:details)
            if let socket = ownerSocket(), let owner = try? Connection(socket:socket),
               let loaded = try? owner.loadedIDs() {
                for i in rows.indices where loaded.contains(rows[i].id) {
                    let id = rows[i].id
                    guard let t = try? owner.metadata(id), let s = t["status"] as? Object else { continue }
                    rows[i].live=nil
                    switch s["type"] as? String {
                    case "active":
                        guard let flags = s["activeFlags"] as? [String] else { continue }
                        rows[i].ownerReady=flags.isEmpty && t["canAcceptDirectInput"] as? Bool != false &&
                            rows[i].turn=="inProgress" && !rows[i].turnID.isEmpty
                        var waits = [String]()
                        if flags.contains("waitingOnApproval") { waits.append("Approval") }
                        if flags.contains("waitingOnUserInput") { waits.append("Question") }
                        rows[i].live = flags.isEmpty ? "Running" : waits.isEmpty ? nil : waits.joined(separator:" + ")
                    case "idle": rows[i].live = "Idle"
                    case "systemError": rows[i].live = "Error"
                    default: break
                    }
                }
            }
            if selection==nil {
                rows.removeAll{!$0.windowOpen && !keeping.contains($0.id) && !matchingCodexTitles.contains($0.title) && !$0.attention && $0.live != "Running"}
            }
            for i in rows.indices where matchingCodexTitles.contains(rows[i].title) {
                let title=rows[i].title
                rows[i].windowOpen=true
                let unique=observedWindows.filter{$0.0==title}
                if unique.count==1 {rows[i].desktopWindow=unique[0].1}
                for (name,window,_) in observedWindows where name==title {
                    guard var prompt=pendingQuestion(window,title:title) else {continue}
                    if unique.count==1,let key=DesktopActivity()?.questionKey(thread:rows[i].id,title:prompt.text,choices:prompt.choices),
                       let answers=DesktopActivity()?.questionAnswers(key) {
                        guard answers.isEmpty else {continue}
                        if rows[i].parent==nil {prompt.key=key}
                    }
                    if rows[i].live?.contains("Approval")==true {continue}
                    rows[i].live="Question"
                    if unique.count==1 {rows[i].question=prompt}
                    break
                }
            }
            for i in ordinary.indices {
                guard let url=ordinary[i].previewURL else {continue}
                ordinary[i].parent=DesktopActivity()?.previewOwner(url,among:rows)
            }
            if inputTitles.isEmpty {return rows+ordinary}
            var all=rows+ordinary
            let counts=Dictionary(grouping:all,by:{$0.title})
            for i in all.indices where inputTitles.contains(all[i].title) && counts[all[i].title]?.count==1 && !all[i].attention {
                all[i].sidebarInputReported=true
            }
            return all
        } catch { saved = nil; throw error }
    }
    private func read(_ id:String,_ c:Connection,_ t:Object,_ detailed:Bool) throws -> Chat {
        guard let cwd = t["cwd"] as? String else { throw Failure.invalid }
        var row = Chat(id:id,title:t["name"] as? String ?? String(id.prefix(8)),project:URL(fileURLWithPath:cwd).lastPathComponent)
        row.updated = t["updatedAt"] as? Int ?? 0
        let response:Object
        do { response = try c.ask(.goal,["threadId":id]) }
        catch Failure.rejected { response=[:] }
        if response["goal"] is NSNull { row.goal = "None" }
        if let g = response["goal"] as? Object, g["threadId"] as? String == id,
           let state = g["status"] as? String, let raw = g["objective"] as? String {
            row.goal=Chat.goalLabel(state)
            row.goalCreated=g["createdAt"] as? Int;row.rawGoal=raw;row.rawState=state;row.budget=g["tokenBudget"] as? Int
            row.objective = summary(raw)
        }
        guard detailed else { return row }
        do {
            let result = try c.ask(.turns,["threadId":id,"limit":5,"sortDirection":"desc","itemsView":"notLoaded"])
            guard let turns = result["data"] as? [Object] else { return row }
            row.historyRead = turns.isEmpty
            for turn in turns {
                guard let tid = turn["id"] as? String else { break }
                if row.turnID.isEmpty {
                    row.turnID = tid
                    row.turn = turn["status"] as? String ?? ""
                    row.completedTurn = row.turn == "completed" && turn["completedAt"] is NSNumber
                }
                var request:Object = ["threadId":id,"turnId":tid,"limit":12,"sortDirection":"desc",
                                     "deferImages":true,"deferOutput":["commandExecution":true,"mcpToolCall":true]]
                for part in 0..<3 {
                    let page = try c.ask(.items,request)
                    for entry in page["data"] as? [Object] ?? [] {
                        guard entry["turnId"] as? String == tid, let item = entry["item"] as? Object, item["type"] as? String != "reasoning" else {continue}
                        if row.itemID.isEmpty {
                            row.historyRead = true
                            row.newest = (entry["startedAtMs"] as? Double ?? item["startedAtMs"] as? Double ?? 0) / 1000
                            row.itemID = item["id"] as? String ?? ""
                        }
                        guard let step=messageStep(item,entry:entry) else {continue}
                        row.steps.append(step)
                        if row.steps.count == 2 { return row }
                    }
                    guard let next = page["nextCursor"] as? String else { break }
                    if part == 2 { break }
                    request["cursor"] = next
                }
            }
            row.historyRead = true
        } catch Failure.rejected { }
        return row
    }
}
