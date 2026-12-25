import AppKit
import SwiftUI
import CryptoKit

signal(SIGPIPE,SIG_IGN)
if CommandLine.arguments.contains("--permission-request") {exit(0)}
let launchAudit = CommandLine.arguments.contains("--verify-launch")
let bundledThreads = Bundle.main.object(forInfoDictionaryKey:"HuddleThreadIDs") as? String ?? ""
let diagnostic = CommandLine.arguments.contains("--check")
func ids(_ source:String = bundledThreads) -> [String] {
    var result = [String]()
    for part in source.split(whereSeparator:{$0.isWhitespace}) {
        if let id = UUID(uuidString:String(part))?.uuidString.lowercased(), !result.contains(id) { result.append(id) }
    }
    return result
}
func handler(_ row:Chat) -> URL? {
    guard !row.isChatGPT,row.link.lastPathComponent == row.id,
          let url = NSWorkspace.shared.urlForApplication(toOpen:row.link),
          url.path == "/Applications/ChatGPT.app" else { return nil }
    return url
}
func fingerprint(_ text:String) -> String {
    SHA256.hash(data:Data(text.utf8)).prefix(6).map{String(format:"%02x",$0)}.joined()
}

// Only opaque IDs and comparison markers are stored. Dismissal never changes a chat.
struct Dismissal:Codable {
    let id:String
    let turn:String
    let item:String
    let goal:String
    let time:Double
    init(_ row:Chat) {
        id=row.id; turn=row.turnID; item=row.itemID; goal=row.goal
        time=Date().timeIntervalSince1970
    }
    func returned(_ r:Chat) -> Bool {
        if r.isChatGPT {return r.newest>time}
        if r.attention || (r.goal == "Active" && goal != "Active" && goal != "Unavailable" && goal != "Unknown") { return true }
        if !turn.isEmpty && !r.turnID.isEmpty && r.turnID != turn { return true }
        if !item.isEmpty && !r.itemID.isEmpty && r.itemID != item && r.newest > time { return true }
        return turn.isEmpty && !r.turnID.isEmpty && r.newest > time
    }
}

// Only the public releases endpoint is queried. Never transmit a local
// revision, send account credentials or accept an arbitrary download URL.
enum LabUpdates {
    private struct Release:Decodable {
        let tag_name:String
        let draft:Bool,prerelease:Bool
    }
    static func available(after current:String) async throws -> String? {
        let config=URLSessionConfiguration.ephemeral
        config.httpCookieStorage=nil
        config.urlCredentialStorage=nil
        config.timeoutIntervalForResource=10
        let client=URLSession(configuration:config)
        defer {client.finishTasksAndInvalidate()}
        let url=URL(string:"https://api.github.com/repos/fruscai/braiin-lab/releases?per_page=100")!
        var request=URLRequest(url:url)
        request.setValue("Braiin-Lab",forHTTPHeaderField:"User-Agent")
        request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
        let (data,response)=try await client.data(for:request)
        guard response.url==url,(response as? HTTPURLResponse)?.statusCode==200 else {throw Failure.disconnected}
        let entries=try JSONDecoder().decode([Release].self,from:data)
        let versions=entries.filter{!$0.draft && !$0.prerelease}.compactMap{ release -> String? in
            let tag=release.tag_name
            guard tag.range(of:#"^v?[0-9]{1,6}([.][0-9]{1,6}){1,2}$"#,options:.regularExpression) != nil else {return nil}
            return tag.hasPrefix("v") ? String(tag.dropFirst()):tag
        }
        func parts(_ v:String)->[Int] {Array((v.split(separator:".").compactMap{Int($0)}+[0,0]).prefix(3))}
        guard let latest=versions.max(by:{parts($0).lexicographicallyPrecedes(parts($1))}),
              parts(current).lexicographicallyPrecedes(parts(latest)) else {return nil}
        return latest
    }
}

final class Feed:ObservableObject {
    @Published private(set) var updateNotice=""
    @Published private(set) var availableVersion:String?
    @Published private(set) var checkingUpdate=false
    func checkForUpdates() {
        guard !checkingUpdate,!diagnostic,let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String else {return}
        checkingUpdate=true
        updateNotice="Checking for updates…"
        Task { @MainActor [self] in
            do {
                availableVersion=try await LabUpdates.available(after:version)
                updateNotice=availableVersion.map{"Braiin "+$0+" available"} ?? "No newer release"
            } catch {updateNotice="Couldn’t check GitHub"}
            checkingUpdate=false
            onChange?()
            let notice=updateNotice
            try? await Task.sleep(nanoseconds:5_000_000_000)
            if updateNotice==notice {updateNotice=""}
        }
    }
    @Published var rows = [Chat]()
    @Published var recent=[RecentChat]()
    @Published var expanded:String?
    @Published var more=false
    @Published private(set) var folded=false
    var panelWidth:CGFloat { folded ? 216 : large ? 476 : 356 }
    func panelSize(limit:CGFloat,measure:()->CGFloat)->NSSize {
        if folded {return NSSize(width:panelWidth,height:61)}
        return NSSize(width:panelWidth,height:min(limit,max(61,measure())))
    }
    var onPanelSizeChange:(()->Void)?
    func setFolded(_ value:Bool) {
        folded=value
        onPanelSizeChange?()
    }
    func setLarge(_ value:Bool) {
        large=value
        folded=false
        onPanelSizeChange?()
    }
    @Published private(set) var large=UserDefaults.standard.bool(forKey:"largePanel") {didSet{if !diagnostic {UserDefaults.standard.set(large,forKey:"largePanel")}}}
    @Published var note="Connecting…"
    @Published var error=""
    @Published private(set) var connectionHelp=""
    @Published var kept:Set<String> = {
        let d=UserDefaults.standard
        if let manual=d.stringArray(forKey:"manualPins") {return Set(manual)}
        // Preserve the legacy preferences, excluding the four seeded workstreams.
        let legacy=Set(d.stringArray(forKey:"kept") ?? [])
        let seeded=ids(Bundle.main.object(forInfoDictionaryKey:"BraiinTracked") as? String ?? "")
        return legacy.subtracting(seeded)
    }()
    @Published var hidden = (try? JSONDecoder().decode([Dismissal].self,from:UserDefaults.standard.data(forKey:"hiddenRows") ?? Data())) ?? []
    let selectedIDs:[String]? = diagnostic ? ids() : nil
    private let monitorWindows:Bool
    @Published private(set) var needsAccess:Bool
    init(monitorWindows:Bool=true) {
        self.monitorWindows=monitorWindows
        needsAccess = !diagnostic && (!monitorWindows || !AXIsProcessTrusted())
    }
    var appName:String {Bundle.main.bundleURL.deletingPathExtension().lastPathComponent}
    // Check independently of the serial window reader. A blocked scan must
    // not block setup, and no OS prompt is raised on startup or by a timer.
    @discardableResult
    func checkWindowAccess()->Bool {
        let missing = !diagnostic && (!monitorWindows || !AXIsProcessTrusted())
        if missing != needsAccess {
            needsAccess=missing
            if busy {again=true}
            onChange?()
        }
        return !missing && !diagnostic
    }
    func openAccessibility() {
        guard !diagnostic else {return}
        if checkWindowAccess() {refresh();return}
        if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
           NSWorkspace.shared.open(url) {return}
        error="Open System Settings → Privacy & Security → Accessibility."
        onChange?()
    }
    private let reader=Reader()
    private let queue=DispatchQueue(label:"braiin.read",qos:.utility)
    var onChange:(()->Void)?
    var busy=false, again=false
    var lastSuccess=Date.distantPast
    var shown:[Chat] {
        let result = rows.filter{ r in
            diagnostic || r.windowOpen || r.attention || kept.contains(r.id) ||
            (!r.isChatGPT && r.live=="Running")
        }
        return result.sorted { a,b in
            if a.attention != b.attention {return a.attention}
            if a.section != b.section { return a.section < b.section }
            if (a.live=="Running") != (b.live=="Running") {return a.live=="Running"}
            let activeA=a.goal=="Active" || a.live=="Running"
            let activeB=b.goal=="Active" || b.live=="Running"
            if activeA != activeB {return activeA}
            if kept.contains(a.id) != kept.contains(b.id) { return kept.contains(a.id) }
            return a.updated != b.updated ? a.updated > b.updated : a.id < b.id
        }
    }
    var visible:[Chat] {
        let all=shown
        if more { return all }
        let urgent=all.filter{$0.attention || $0.live=="Running"}
        let rest=all.filter{!$0.attention && $0.live != "Running"}
        let priority=rest.filter{changed.contains($0.id) || kept.contains($0.id)}
        let other=rest.filter{!changed.contains($0.id) && !kept.contains($0.id)}
        let selected=Set((urgent+priority+other).prefix(5).map{$0.id})
        var top=all.filter{selected.contains($0.id)}
        if let id=expanded, !top.contains(where:{$0.id==id}),let row=all.first(where:{$0.id==id}),top.last?.attention == false {
            top.removeLast();top.append(row)
        }
        return top
    }
    func persist() {
        guard !diagnostic else {return}
        let defaults=UserDefaults.standard
        defaults.set(Array(kept),forKey:"manualPins")
        defaults.set(try? JSONEncoder().encode(hidden),forKey:"hiddenRows")
    }
    func toggle(_ row:Chat){
        changed.remove(row.id)
        expanded = expanded == row.id ? nil : row.id
        onChange?()
        if expanded != nil { refresh() }
    }
    func addPin(_ chat:RecentChat) {
        guard recent.contains(chat),!diagnostic else {return}
        kept.insert(chat.id)
        hidden.removeAll{$0.id==chat.id}
        persist();more=kept.count>5;onChange?();refresh()
    }
    func pin(_ row:Chat){
        if !kept.insert(row.id).inserted { kept.remove(row.id) }
        persist();onChange?();refresh()
    }
    @Published var closing=false
    func closeChat(_ row:Chat){
        guard !diagnostic,!closing,!sending,!saving,!row.attention,row.windowOpen,expanded==row.id else{return}
        closing=true;error=""
        queue.async { [self] in
            let closed=reader.closeChat(row)
            DispatchQueue.main.async { [self] in
                closing=false
                if closed {
                    if expanded==row.id {expanded=nil}
                } else {error="Couldn’t confirm that this chat closed. Check its window."}
                refresh();onChange?()
            }
        }
    }
    func undo(){
        guard let last=hidden.popLast() else {return}
        persist()
        if shown.firstIndex(where:{$0.id==last.id}) ?? 0 >= 5 {more=true}
        onChange?();refresh()
    }
    @Published private(set) var reloading=false
    @Published private(set) var reloadFeedback=""
    private var reloadQueued:Int?
    private var reloadNumber=0

    func reload() {
        checkWindowAccess()
        guard !reloading else {return}
        reloadNumber+=1
        let number=reloadNumber
        reloadQueued=number
        reloading=true
        reloadFeedback="Refreshing…"
        onChange?()
        DispatchQueue.main.asyncAfter(deadline:.now()+6) { [weak self] in
            guard let self,self.reloading,self.reloadNumber==number else {return}
            self.reloadQueued=nil
            self.finishReload(number,"Still checking…")
        }
        refresh()
    }
    private func finishReload(_ number:Int,_ message:String) {
        guard number==reloadNumber else {return}
        reloading=false
        reloadFeedback=message
        onChange?()
        DispatchQueue.main.asyncAfter(deadline:.now()+3) { [weak self] in
            guard let self,self.reloadNumber==number,self.reloadFeedback==message else {return}
            self.reloadFeedback=""
            self.onChange?()
        }
    }
    private(set) var windowScanFailed=false
    private var readingActivity=false
    private var seen=[String:Int64]()
    private(set) var changed=Set<String>()
    private func publish(_ batch:[Chat]) {
        let ids=Set(batch.map{$0.id})
        seen=seen.filter{ids.contains($0.key)}
        changed.formIntersection(ids)
        for row in batch {
            if row.id.hasPrefix("chatgpt:"),row.newest>0 {
                if let old=rows.first(where:{$0.id==row.id}),old.newest>0,row.newest>old.newest,
                   expanded != row.id || (old.steps.map{$0.fullText}==row.steps.map{$0.fullText}) {
                    changed.insert(row.id)
                }
                if expanded==row.id,!row.steps.isEmpty,
                   let old=rows.first(where:{$0.id==row.id}),old.steps.map({$0.fullText}) != row.steps.map({$0.fullText}) {
                    changed.remove(row.id)
                }
                continue
            }
            guard let cursor=row.messageOrdinal else {continue}
            if let previous=seen[row.id],cursor>previous,expanded != row.id {changed.insert(row.id)}
            seen[row.id]=max(seen[row.id] ?? cursor,cursor)
        }
        rows=batch
    }
    // A slow window scan or a control waiting for Desktop must not block
    // existing Codex rows. Only read local history. Never retry a write.
    func readActivity() {
        guard !diagnostic,!readingActivity else {return}
        let discover=windowScanFailed || Date().timeIntervalSince(lastSuccess)>3
        let snapshot=rows.filter{!$0.windowOnly && !$0.activityOnly}
        guard discover || !snapshot.isEmpty else {return}
        let pending=snapshot.compactMap{$0.live=="Question" ? $0.question?.key:nil}
        let selected=expanded, generation=lastSuccess
        readingActivity=true
        DispatchQueue.global(qos:.utility).async { [self] in
            let answered=pending.filter{DesktopActivity()?.questionAnswers($0)?.isEmpty==false}
            var sample=snapshot.filter{!$0.isChatGPT}.map{Chat(id:$0.id,title:$0.title,project:$0.project)}
            let chats=Set(snapshot.filter{$0.isChatGPT}.map{$0.id})
            let catalog=DesktopActivity()?.chatGPT(titles:[],keeping:chats) ?? []
            let details=Set([selected].compactMap{$0})
            let running=discover ? (DesktopActivity()?.runningRows(details:details) ?? []):[]
            DesktopActivity()?.apply(to:&sample,details:details)
            let updates=sample
            DispatchQueue.main.async { [self] in
                readingActivity=false
                guard generation==lastSuccess,selected==expanded else {return}
                var next=rows.filter{!$0.activityOnly}
                if discover {
                    if windowScanFailed {
                        let refreshed=Set(running.map{$0.id})
                        next.removeAll{refreshed.contains($0.id)}
                    }
                    let known=Set(next.map{$0.id})
                    next+=running.filter{!known.contains($0.id)}
                }
                for i in next.indices {
                    if next[i].isChatGPT {
                        if let chat=catalog.first(where:{$0.id==next[i].id}),chat.newest>next[i].newest {
                            next[i].newest=chat.newest
                            next[i].updated=chat.updated
                        }
                        continue
                    }
                    guard !next[i].activityOnly,let fresh=updates.first(where:{$0.id==next[i].id}) else {continue}
                    guard fresh.observedAt>next[i].observedAt else {continue}
                    next[i].observedAt=fresh.observedAt
                    next[i].messageOrdinal=fresh.messageOrdinal ?? next[i].messageOrdinal
                    next[i].eventLabel=fresh.eventLabel
                    if next[i].live=="Question",let key=next[i].question?.key,answered.contains(key) {
                        next[i].question=nil
                        next[i].live=nil
                    }
                    if !next[i].attention,let status=fresh.live {
                        next[i].live=status
                        next[i].turnID=fresh.turnID
                        next[i].turn=fresh.turn
                        next[i].completedTurn=fresh.completedTurn
                    }
                    if fresh.id==selected,let date=fresh.steps.first?.date,date >= (next[i].steps.first?.date ?? .distantPast) {
                        next[i].steps=fresh.steps
                        next[i].historyRead=true
                    }
                }
                publish(next)
                onChange?()
            }
        }
    }
    func refresh(){
        if Date().timeIntervalSince(lastSuccess)>25 && rows.contains(where:{!$0.activityOnly}) {
            recent=[];rows.removeAll{!$0.activityOnly};note="Reconnecting to ChatGPT…";onChange?()
        }
        if lastSuccess == .distantPast || windowScanFailed {readActivity()}
        guard !busy else {again=true;return}
        let openOnly=checkWindowAccess()
        busy=true
        let manual=reloadQueued
        reloadQueued=nil
        let selection=selectedIDs,pins=kept
        var details=Set(hidden.map{$0.id})
        if let id=expanded {details.insert(id)}
        if diagnostic {details.formUnion(ids())}
        let requested=details
        queue.async { [self] in
            if manual != nil {reader.reconnect()}
            let result=try? reader.snapshot(selection,keeping:pins,details:requested,windows:openOnly)
            let candidates=reader.recent
            let windowsUnavailable=reader.windowsUnavailable
            let desktopOpen=NSRunningApplication.runningApplications(withBundleIdentifier:"com.openai.codex")
                .contains{$0.bundleURL?.path=="/Applications/ChatGPT.app" && !$0.isTerminated}
            let hasReader=FileManager.default.isExecutableFile(atPath:Connection.binary)
            DispatchQueue.main.async { [self] in
                busy=false
                defer { if again {again=false;refresh()} }
                guard selection==selectedIDs,pins==kept,openOnly==checkWindowAccess() else {
                    if let manual,manual==reloadNumber,reloading {reloadQueued=manual}
                    again=true;return
                }
                guard let result else {
                    windowScanFailed=true
                    if !hasReader {
                        connectionHelp="Install or update ChatGPT in Applications. Braiin will reconnect automatically."
                    } else if !desktopOpen {
                        connectionHelp="Open ChatGPT to reconnect. Braiin will keep checking."
                    } else {
                        connectionHelp="Braiin is reconnecting. If this continues, check that you’re signed in to ChatGPT, then click Reload."
                    }
                    recent=[]
                    if Date().timeIntervalSince(lastSuccess)<25 {
                        // Keep IDs for the independent reader during a transient
                        // failure. Discard controls and any unverified request.
                        var prior=rows
                        for i in prior.indices where !prior[i].activityOnly {
                            prior[i].desktopWindow=nil
                            prior[i].menuWindow=nil
                            prior[i].question=nil
                            prior[i].live=nil
                            prior[i].ownerReady=false
                            prior[i].eventLabel=nil
                        }
                        rows=prior
                    } else {rows.removeAll{!$0.activityOnly}}
                    note="Reconnecting to ChatGPT…"
                    readActivity()
                    if let manual {finishReload(manual,"Retrying…")}
                    onChange?();return
                }
                for r in result {
                    if let draft=unsaved[r.id],editableGoal(r.rawGoal)==draft.text,r.rawState==draft.state,r.budget==draft.row.budget {
                        unsaved[r.id]=nil
                    }
                }
                if recent != candidates {recent=candidates}
                windowScanFailed=false
                connectionHelp=windowsUnavailable ? "Braiin can’t read open windows yet. Keep ChatGPT open while Braiin reconnects." :
                    (desktopOpen ? "" : "Open ChatGPT to see live activity. Your pins stay here.")
                var reconciled=result
                for i in reconciled.indices where reconciled[i].isChatGPT {
                    if let prior=rows.first(where:{$0.id==reconciled[i].id}),prior.newest>reconciled[i].newest {
                        reconciled[i].newest=prior.newest
                        reconciled[i].updated=prior.updated
                    }
                }
                // A window scan may finish after a newer history event.
                for i in reconciled.indices where !reconciled[i].isChatGPT && !reconciled[i].attention {
                    guard let prior=rows.first(where:{$0.id==reconciled[i].id}),
                          !prior.attention,prior.observedAt>reconciled[i].observedAt else {continue}
                    reconciled[i].messageOrdinal=prior.messageOrdinal
                    reconciled[i].eventLabel=prior.eventLabel
                    reconciled[i].observedAt=prior.observedAt
                    reconciled[i].live=prior.live
                    reconciled[i].turn=prior.turn
                    reconciled[i].turnID=prior.turnID
                    reconciled[i].completedTurn=prior.completedTurn
                    if expanded==prior.id,!prior.steps.isEmpty {reconciled[i].steps=prior.steps}
                }
                publish(reconciled)
                lastSuccess=Date()
                note=windowsUnavailable ? "Rechecking windows…" : "Checked " + lastSuccess.formatted(date:.omitted,time:.standard)
                if !diagnostic {
                    let n=hidden.count
                    hidden.removeAll{ d in result.contains{r in r.id==d.id && d.returned(r)} }
                    if n != hidden.count {persist()}
                }
                if let id=expanded,!shown.contains(where:{$0.id==id}) {expanded=nil}
                if shown.count<=5 {more=false}
                if let manual {finishReload(manual,windowsUnavailable ? note : "Updated · "+String(shown.count)+" watched")}
                onChange?()
            }
        }
    }
    @Published var saving=false
    private var unsaved=[String:GoalChange]()
    func edit(_ row:Chat) {
        guard !row.isChatGPT,!row.activityOnly,!saving,!diagnostic else {return}
        let draft=unsaved[row.id]
        let same=draft?.row.rawGoal==row.rawGoal && draft?.row.goalCreated==row.goalCreated
        guard let edit=GoalChange.review(row,draft:same ? draft?.text : nil) else {return}
        save(edit)
    }
    func removeGoal(_ row:Chat) {
        guard !row.isChatGPT,!saving,!diagnostic,!row.rawGoal.isEmpty,
              ["paused","blocked","complete"].contains(row.rawState) else {return}
        save(GoalChange(row:row,text:editableGoal(row.rawGoal),state:row.rawState,removing:true))
    }
    func toggleGoal(_ row:Chat) {
        guard !row.isChatGPT,!saving,!diagnostic,!row.rawGoal.isEmpty,
              ["active","paused","blocked","complete"].contains(row.rawState) else {return}
        save(GoalChange(row:row,text:editableGoal(row.rawGoal),state:row.rawState=="active" ? "paused":"active"))
    }
    private func save(_ edit:GoalChange){
        let row=edit.row
        saving=true;error=""
        queue.async { [self] in
            let message:String
            do { message=try edit.commit(reader:reader) }
            catch let e as GoalRejection {
                message=e.message.contains("active writer") ? "Desktop is managing this chat. Goal not saved." : "Codex declined this Goal edit. Check the original chat."
            }
            catch Failure.rejected {message="Codex rejected the change. Check the Goal in the chat."}
            catch {message="Save unconfirmed. Check the Goal in Codex."}
            DispatchQueue.main.async { [self] in
                if edit.removing && message.isEmpty {unsaved[row.id]=nil}
                if edit.replace {unsaved[row.id]=message.isEmpty ? nil : edit}
                saving=false;error=message;refresh();onChange?()
            }
        }
    }
    @Published var sending=false
    @Published var replies=[String:String]()
    func respond(_ row:Chat,_ text:String,choice:Bool) {
        guard !diagnostic,!sending,!saving,expanded==row.id,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return}
        sending=true;error=""
        queue.async { [self] in
            let result=DesktopReply.send(text,row:row,choice:choice,reader:reader)
            DispatchQueue.main.async { [self] in
                self.sending=false
                switch result {
                case .submitted:
                    if !choice && self.replies[row.id]==text {self.replies.removeValue(forKey:row.id)}
                case .needsChat:self.error="Selection unconfirmed. Use Reply in Codex."
                case .unavailable:self.error="Can’t send in the background. Your draft is here."
                case .changed:self.error="The conversation changed. Reopen its row."
                case .draft:self.error="There’s already a draft in the chat. Your message is still here."
                case .notRunning:self.error="Steer is available while Codex is working."
                case .noInput:self.error="The chat didn’t accept the text. Your draft is still here."
                case .check:self.error=choice ? "Answer unconfirmed. Check the question in Codex." : "Check the original chat before trying again."
                }
                self.refresh();self.onChange?()
            }
        }
    }
    func open(_ row:Chat){
        if row.isChatGPT {
            error=showChatWindow(row) ? "" : "Couldn’t find a unique ChatGPT window. Reopen the chat in ChatGPT."
            onChange?();return
        }
        guard handler(row) != nil,NSWorkspace.shared.open(row.link) else {
            error="Couldn’t open this chat";onChange?();return
        }
        error="";onChange?()
    }
}

final class LabPanel:NSPanel {override var canBecomeKey:Bool {true}}

final class App:NSObject,NSApplicationDelegate,NSWindowDelegate {
    let feed=Feed()
    var panel:NSPanel!
    var host:NSHostingView<PanelView>!
    var timer:Timer?
    private var activityWatch:ActivityWatch?
    var icon:NSStatusItem!
    var checks=0
    var previousWaits=Set<String>()
    private var explicitlyHidden=CommandLine.arguments.contains("--start-hidden")
    var anchor:NSPoint?
    private var moving=false
    private var dragGeneration=0
    var sizing=false
    var layoutOrigin:NSPoint?
    var limit:CGFloat=580
    func applicationDidFinishLaunching(_ notification:Notification) {
        guard let screen=NSScreen.screens.first else {exit(2)}
        if !diagnostic,let value=UserDefaults.standard.string(forKey:"position") {anchor=NSPointFromString(value)}
        panel=LabPanel(contentRect:.zero,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
        panel.isOpaque=false;panel.backgroundColor = .clear;panel.hasShadow=true
        panel.level = .floating;panel.hidesOnDeactivate=false;panel.isMovable=true
        panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        panel.sharingType = .none
        panel.appearance=NSAppearance(named:.aqua)
        panel.delegate=self
        limit=min(870,screen.visibleFrame.height-28)
        host=NSHostingView(rootView:PanelView(feed:feed,limit:limit))
        host.sizingOptions=[.intrinsicContentSize]
        panel.contentView=host
        if !diagnostic {
            let menu=NSMenu(), edit=NSMenu(title:"Edit")
            let item=menu.addItem(withTitle:"Edit",action:nil,keyEquivalent:"")
            item.submenu=edit
            for (title,key,action) in [("Undo","z","undo:"),("Cut","x","cut:"),("Copy","c","copy:"),("Paste","v","paste:"),("Select All","a","selectAll:")] {
                edit.addItem(withTitle:title,action:NSSelectorFromString(action),keyEquivalent:key)
            }
            NSApp.mainMenu=menu
            icon=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
            icon.button?.target=self;icon.button?.action = #selector(toggle)
            icon.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
            icon.button?.toolTip=feed.appName+" · Click to show or hide · Right-click for window controls"
        }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(spaceChanged),name:NSWorkspace.activeSpaceDidChangeNotification,object:nil)
        feed.onPanelSizeChange={ [weak self] in
            guard let self else {return}
            self.finishDrag()
            self.host.invalidateIntrinsicContentSize()
            self.layout()
            DispatchQueue.main.async { [weak self] in self?.layout() }
        }
        feed.onChange={ [weak self] in DispatchQueue.main.async {self?.layout()} }
        layout()
        if !diagnostic && !CommandLine.arguments.contains("--start-hidden") {panel.orderFrontRegardless()}
        feed.refresh()
        if !diagnostic {
            activityWatch=ActivityWatch { [weak self] in
                DispatchQueue.main.async {self?.feed.readActivity()}
            }
        }
        let poll=Timer(timeInterval:diagnostic ? 3 : 2,repeats:true){[weak self] _ in
            guard let self else {return}
            feed.checkWindowAccess()
            if !feed.busy {feed.refresh()}
        }
        poll.fireDate=Date().addingTimeInterval(poll.timeInterval)
        poll.tolerance=0.1
        RunLoop.main.add(poll,forMode:.common)
        RunLoop.main.add(poll,forMode:.modalPanel)
        timer=poll
        if diagnostic {DispatchQueue.main.asyncAfter(deadline:.now()+35){exit(3)}}
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        guard !diagnostic, panel != nil else {return false}
        explicitlyHidden=false
        feed.setFolded(false)
        panel.orderFrontRegardless()
        feed.refresh()
        return false
    }
    @objc func spaceChanged(){DispatchQueue.main.asyncAfter(deadline:.now()+0.25){self.feed.refresh()}}
    @objc func toggle(){
        if NSApp.currentEvent?.type == .rightMouseUp,let button=icon.button {
            let menu=NSMenu()
            func item(_ name:String,_ action:Selector) {
                menu.addItem(withTitle:name,action:action,keyEquivalent:"").target=self
            }
            item(panel.isVisible ? "Hide Braiin" : "Show Braiin",#selector(toggleVisibility))
            item(feed.folded ? "Restore" : "Minimize",#selector(toggleFold))
            item("Compact Size",#selector(compactPanel))
            menu.addItem(.separator())
            item("Quit Braiin Lab",#selector(quitLab))
            menu.popUp(positioning:nil,at:NSPoint(x:0,y:button.bounds.minY),in:button)
            return
        }
        toggleVisibility()
    }
    @objc private func toggleVisibility(){
        if panel.isVisible && panel.isOnActiveSpace {
            explicitlyHidden=true
            panel.orderOut(nil)
            return
        }
        explicitlyHidden=false
        layout();panel.orderFrontRegardless();feed.refresh()
    }
    @objc private func toggleFold(){
        feed.setFolded(!feed.folded)
        explicitlyHidden=false
        panel.orderFrontRegardless()
    }
    @objc private func compactPanel(){
        feed.setLarge(false)
        explicitlyHidden=false
        panel.orderFrontRegardless()
    }
    @objc private func quitLab(){NSApp.terminate(nil)}
    func applicationDidChangeScreenParameters(_ n:Notification){ if host != nil {layout()} }
    func windowDidMove(_ n:Notification){
        guard !sizing,!diagnostic,let panel else {return}
        if moving {scheduleDragEnd();return}
        guard panel.frame.origin != layoutOrigin else {return}
        layoutOrigin=panel.frame.origin
        remember(panel.frame)
    }
    private func remember(_ frame:NSRect) {
        anchor=NSPoint(x:frame.maxX,y:frame.maxY)
        UserDefaults.standard.set(NSStringFromPoint(anchor!),forKey:"position")
    }
    private func finishDrag() {
        guard moving else {return}
        dragGeneration+=1
        layoutOrigin=panel.frame.origin
        remember(panel.frame)
        moving=false
    }
    func drag(_ event:NSEvent){
        moving=true
        panel.performDrag(with:event)
        scheduleDragEnd()
    }
    private func scheduleDragEnd(){
        dragGeneration+=1
        let generation=dragGeneration
        // Avoid locking panel controls to global button state in other apps.
        // Further moves still update the saved anchor in windowDidMove.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [weak self] in
            guard let self,self.dragGeneration==generation else {return}
            self.finishDrag()
            self.layout()
        }
    }
    func layout(){
        guard !moving,let primary=NSScreen.screens.first else {return}
        let point=anchor ?? NSPoint(x:primary.visibleFrame.maxX-14,y:primary.visibleFrame.maxY-12)
        let display=NSScreen.screens.first{$0.frame.contains(NSPoint(x:point.x-2,y:point.y-2))} ?? primary
        let frame=display.visibleFrame
        let newLimit=min(870,frame.height-28)
        if newLimit != limit {limit=newLimit;host.rootView=PanelView(feed:feed,limit:limit)}
        // Minimize without laying out a potentially long conversation.
        let size=feed.panelSize(limit:limit) {
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let x=min(max(frame.minX,point.x-size.width),frame.maxX-size.width)
        let y=min(max(frame.minY,point.y-size.height),frame.maxY-size.height)
        let dest=NSRect(x:x,y:y,width:size.width,height:size.height)
        if panel.frame != dest {
            sizing=true
            layoutOrigin=dest.origin
            panel.setFrame(dest,display:true)
            sizing=false
        }
        let waits=Set(feed.rows.filter{$0.attention}.map{$0.id})
        let attention = !waits.isEmpty
        if !diagnostic && !explicitlyHidden && !waits.subtracting(previousWaits).isEmpty && !panel.isVisible && panel.isOnActiveSpace {
            panel.orderFrontRegardless()
        }
        previousWaits=waits
        icon?.button?.image=NSImage(systemSymbolName:attention ? "bell.badge.fill" : "flask",accessibilityDescription:"Braiin Lab")
        if (diagnostic || launchAudit) && !feed.busy && checks<3 && feed.note.hasPrefix("Checked") {
            checks+=1
            if CommandLine.arguments.contains("--compare-sidebar") {
                print("unconfirmed sidebar hints",feed.rows.filter{$0.sidebarInputReported}.count)
            }
            print("sample",checks,feed.lastSuccess.timeIntervalSince1970,AXIsProcessTrusted(),"visible",panel.isVisible,"frame",panel.frame,"active",NSApp.isActive,"rows",feed.rows.count,"shown",feed.visible.count,"allSpaces",panel.collectionBehavior.contains(.canJoinAllSpaces))
            for r in feed.rows {
                print(fingerprint(r.id),fingerprint(r.title),r.goal,fingerprint(r.objective),r.steps.count,fingerprint(r.itemID),r.live ?? "unavailable",handler(r) != nil)
            }
            fflush(stdout)
            if diagnostic {
                if feed.rows.count != ids().count || !frame.contains(panel.frame) || size.width<300 || size.height<100
                    || feed.rows.contains(where:{handler($0)==nil || $0.goal=="Unavailable" || $0.steps.isEmpty}) {exit(1)}
                if checks==2 {exit(0)}
            }
        }
    }
}
#if BRAIIN_PANEL_CHECK
// Exercise production size transitions without constructing a window,
// opening a conversation, writing preferences or posting an input event.
precondition(diagnostic)
let checkFeed=Feed()
var invalidations=0
checkFeed.onPanelSizeChange={invalidations+=1}
for large in [false,true] {
    checkFeed.setLarge(large)
    let width:CGFloat=large ? 476:356
    precondition(!checkFeed.folded && checkFeed.panelWidth==width)
    checkFeed.setFolded(true)
    let compact=checkFeed.panelSize(limit:870){fatalError("Minimize measured the chat")}
    precondition(compact==NSSize(width:216,height:61))
    checkFeed.setFolded(false)
    precondition(checkFeed.panelWidth==width && checkFeed.large==large)
}
checkFeed.setFolded(true)
checkFeed.setLarge(false)
precondition(!checkFeed.folded && !checkFeed.large && checkFeed.panelWidth==356)
precondition(invalidations==8)
print("Panel size transitions passed without UI")
#else
let app=NSApplication.shared
let delegate=App()
app.setActivationPolicy(.accessory)
app.delegate=delegate
app.run()
#endif
