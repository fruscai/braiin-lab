import AppKit
import ApplicationServices

typealias DesktopWindow=(String,AXUIElement,NSRunningApplication)

// Batch only the attributes needed to find controls. Never read AXValue
// from an arbitrary node while locating a composer or the Goal editor.
struct ControlNode {
    private static let keys=["AXRole","AXSubrole","AXTitle","AXChildren"]
    let role:String, subrole:String, title:String, parts:[AXUIElement]
    init?(_ element:AXUIElement) {
        var result:CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element,Self.keys as CFArray,[],&result) == .success,
              let values=result as? [Any],values.count==Self.keys.count,
              let role=values[0] as? String else {return nil}
        self.role=role
        subrole=values[1] as? String ?? ""
        title=values[2] as? String ?? ""
        parts=values[3] as? [AXUIElement] ?? []
    }
}

// AXWindows can omit other Spaces. Retain only live handles for this app
// process. Read the title and minimized flag again on every pass.
final class WindowInventory {
    private var known=[AXUIElement]()
    private var pid:pid_t?
    func read() throws -> [DesktopWindow] {
        guard AXIsProcessTrusted() else {known=[];throw Failure.rejected}
        var found=[DesktopWindow]()
        for app in NSRunningApplication.runningApplications(withBundleIdentifier:"com.openai.codex")
        where app.bundleURL?.path=="/Applications/ChatGPT.app" {
            if pid != app.processIdentifier {known=[];pid=app.processIdentifier}
            let root=AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root,0.25)
            guard let listed=ax(root,"AXWindows") as? [AXUIElement] else {throw Failure.disconnected}
            known=listed+known.filter{old in
                guard !listed.contains(where:{CFEqual(old,$0)}) else {return false}
                // A temporary timeout during a Space change is not a close.
                // Retain the handle for retry only. Never reuse a cached title.
                var role:CFTypeRef?
                let status=AXUIElementCopyAttributeValue(old,"AXRole" as CFString,&role)
                return status == .cannotComplete || (status == .success && role as? String=="AXWindow")
            }
            for window in known {
                AXUIElementSetMessagingTimeout(window,0.25)
                if let title=Self.title(window){found.append((title,window,app))}
            }
        }
        if let pid, NSRunningApplication(processIdentifier:pid)?.isTerminated != false {known=[];self.pid=nil}
        return found
    }
    static func title(_ window:AXUIElement)->String? {
        var queue=[window],i=0,outer:String?
        while i<queue.count && i<180 {
            let e=queue[i];i+=1
            guard let role=ax(e,"AXRole") as? String else {continue}
            if role=="AXWebArea" {
                let title=ax(e,"AXTitle") as? String ?? ""
                if outer==nil {
                    outer=title
                    if !["","ChatGPT"].contains(title) {return title}
                } else if let url=ax(e,"AXURL") as? URL,["http","https"].contains(url.scheme ?? ""),
                          ["127.0.0.1","localhost","::1","[::1]"].contains(url.host ?? ""),
                          !title.isEmpty,title != "ChatGPT" {return title}
            }
            if !["AXStaticText","AXTextArea","AXButton","AXLink"].contains(role) {queue+=children(e)}
        }
        return outer
    }
    static func preview(_ window:AXUIElement,title:String)->URL? {
        var q=[window],i=0
        while i<q.count && i<180 {
            let e=q[i];i+=1
            let role=ax(e,"AXRole") as? String ?? ""
            if role=="AXWebArea",ax(e,"AXTitle") as? String==title,
               let url=ax(e,"AXURL") as? URL,["http","https"].contains(url.scheme ?? ""),
               ["127.0.0.1","localhost","::1","[::1]"].contains(url.host ?? "") {return url}
            if !["AXStaticText","AXTextArea","AXButton","AXLink"].contains(role) {q+=children(e)}
        }
        return nil
    }
}

// Extract only rendered message bodies paired with Desktop's speaker headings.
// Ignore sidebars, questions, tool controls and draft fields.
func visibleMessages(_ window:AXUIElement,title:String)->[SavedStep] {
    let deadline=ProcessInfo.processInfo.systemUptime+0.55
    var stack=[(window,false)],result=[SavedStep]()
    while let (node,inMain)=stack.popLast(),ProcessInfo.processInfo.systemUptime<deadline {
        let role=ax(node,"AXRole") as? String ?? ""
        guard ["AXWindow","AXWebArea","AXGroup","AXScrollArea","AXSplitGroup"].contains(role) else {continue}
        if role=="AXWebArea",ax(node,"AXTitle") as? String != title {continue}
        let sub=ax(node,"AXSubrole") as? String ?? ""
        guard !["AXLandmarkNavigation","AXLandmarkComplementary","AXTabPanel","AXLandmarkBanner"].contains(sub) else {continue}
        let main=inMain || sub=="AXLandmarkMain"
        let parts=children(node)
        if main && sub=="AXLandmarkRegion" && ax(node,"AXTitle") as? String=="Conversation" {
            var groups=parts
            while let parent=groups.popLast(),ProcessInfo.processInfo.systemUptime<deadline {
                if ax(parent,"AXRole") as? String != "AXGroup" {continue}
                let items=children(parent)
                // Read the tail first. Scanning every earlier heading can exhaust
                // the deadline before reaching the latest response.
                var paired=false
                for i in items.indices.dropLast().reversed() {
                    guard ProcessInfo.processInfo.systemUptime<deadline else {return []}
                    let heading=items[i]
                    guard ax(heading,"AXRole") as? String=="AXHeading",
                          let label=ax(heading,"AXTitle") as? String,
                          ["You said:","ChatGPT said:"].contains(label),
                          ax(items[i+1],"AXRole") as? String=="AXGroup" else {continue}
                    paired=true
                    let speaker=label,body=items[i+1]
                    var pending=[body],pieces=[String]()
                    while let child=pending.popLast(){
                        guard ProcessInfo.processInfo.systemUptime<deadline else {return []}
                        switch ax(child,"AXRole") as? String {
                        case "AXStaticText":
                            if let value=ax(child,"AXValue") as? String,!value.isEmpty {pieces.append(value)}
                        case "AXTable":
                            pending+=children(child).filter{ax($0,"AXRole") as? String=="AXRow"}.reversed()
                        case "AXGroup","AXHeading","AXList","AXLink","AXListItem","AXParagraph","AXRow","AXCell":
                            pending+=children(child).reversed()
                        default:break
                        }
                    }
                    let user=speaker=="You said:"
                    guard let text=messageExcerpt(pieces.joined(separator:" "),user:user) else {continue}
                    result.append(SavedStep((user ? "You":"ChatGPT")+" · "+text,entry:[:],item:[:]))
                    if result.count==2 {return WindowInventory.title(window)==title ? result:[]}
                }
                if !paired {groups+=items}
            }
        }
        if !result.isEmpty {return WindowInventory.title(window)==title ? result:[]}
        stack+=parts.map{($0,main)}
    }
    return []
}

// Include inactive tabs in Desktop's Chat tabs strip, but never infer a
// conversation from a tab alone. Reader checks the parent and child IDs.
func openSideTabs(_ window:AXUIElement,parentTitle:String)->Set<String> {
    var stack=[(window,false)],seen=Set<String>(),duplicates=Set<String>()
    let deadline=ProcessInfo.processInfo.systemUptime+0.22
    while let (node,strip)=stack.popLast() {
        if ProcessInfo.processInfo.systemUptime>deadline {return []}
        let role=ax(node,"AXRole") as? String ?? ""
        if role=="AXWebArea",ax(node,"AXTitle") as? String != parentTitle {continue}
        if strip,role=="AXRadioButton",ax(node,"AXSubrole") as? String=="AXTabButton",
           let name=ax(node,"AXTitle") as? String,!name.isEmpty {
            if !seen.insert(name).inserted {duplicates.insert(name)}
            continue
        }
        guard ["AXWindow","AXWebArea","AXGroup","AXTabGroup","AXScrollArea","AXSplitGroup","AXToolbar"].contains(role) else {continue}
        let sub=ax(node,"AXSubrole") as? String ?? ""
        if ["AXLandmarkNavigation","AXTabPanel"].contains(sub) || (sub=="AXLandmarkRegion" && ax(node,"AXTitle") as? String=="Conversation") {continue}
        let inside=strip || (role=="AXTabGroup" && ax(node,"AXTitle") as? String=="Chat tabs")
        stack+=children(node).map{($0,inside)}
    }
    return seen.subtracting(duplicates)
}

// The tab's close button is a sibling of the tab strip in Desktop's banner.
private func sideCloseButton(_ window:AXUIElement,_ parent:String,_ name:String)->AXUIElement? {
    guard openSideTabs(window,parentTitle:parent).contains(name) else{return nil}
    var stack=[(window,false)],matches=[AXUIElement]()
    let deadline=ProcessInfo.processInfo.systemUptime+0.6
    while let (e,banner)=stack.popLast() {
        guard ProcessInfo.processInfo.systemUptime<deadline else{return nil}
        let role=ax(e,"AXRole") as? String ?? "",sub=ax(e,"AXSubrole") as? String ?? ""
        if role=="AXWebArea",ax(e,"AXTitle") as? String != parent {continue}
        if banner,role=="AXButton",ax(e,"AXTitle") as? String=="Close "+name+" tab" {matches.append(e)}
        guard ["AXWindow","AXWebArea","AXGroup","AXScrollArea","AXSplitGroup","AXToolbar","AXTabGroup"].contains(role),
              !["AXLandmarkNavigation","AXTabPanel","AXLandmarkMain"].contains(sub) else{continue}
        stack+=children(e).map{($0,banner || sub=="AXLandmarkBanner")}
    }
    return matches.count==1 ? matches.first:nil
}

extension Reader {
    func closeChat(_ row:Chat)->Bool {
        guard row.windowOpen,!row.attention,!row.document,
              let now=try? snapshot(nil,keeping:[],details:[],windows:true),
              let current=now.first(where:{$0.id==row.id}),current.windowOpen,!current.attention,
              current.title==row.title,current.parent?.id==row.parent?.id else{return false}
        let button:AXUIElement,window:AXUIElement
        if let parent=current.parent {
            guard current.desktopWindow==nil,let owner=now.first(where:{$0.id==parent.id && $0.title==parent.title}),
                  let w=verifiedWindow(owner),let b=sideCloseButton(w,parent.title,current.title),
                  WindowInventory.title(w)==parent.title else{return false}
            window=w;button=b
        } else {
            guard let w=verifiedWindow(row),let raw=ax(w,"AXCloseButton"),CFGetTypeID(raw)==AXUIElementGetTypeID(),
                  WindowInventory.title(w)==row.title else{return false}
            window=w;button=raw as! AXUIElement
        }
        guard desktopPress(button,window,validate:{
            WindowInventory.title(window)==(current.parent?.title ?? current.title) &&
            (current.parent==nil || ax(button,"AXTitle") as? String=="Close "+current.title+" tab")
        }) else{return false}
        for _ in 0..<14 {
            Thread.sleep(forTimeInterval:0.12)
            if let parent=current.parent {
                if WindowInventory.title(window)==parent.title,ax(button,"AXRole")==nil,
                   !openSideTabs(window,parentTitle:parent.title).contains(row.title) {return true}
            } else {
                var result:CFTypeRef?
                if AXUIElementCopyAttributeValue(window,"AXRole" as CFString,&result) == .invalidUIElement {return true}
            }
        }
        return false
    }
}

// Some Electron controls have no AXPress action. Never raise Desktop or
// click through another app. Check the exact control again after hover.
func desktopPress(_ button:AXUIElement,_ window:AXUIElement,validate:()->Bool)->Bool {
    var pid:pid_t=0
    guard AXUIElementGetPid(window,&pid) == .success,
          ax(button,"AXEnabled") as? Bool==true,validate() else{return false}
    var actions:CFArray?
    guard AXUIElementCopyActionNames(button,&actions) == .success else{return false}
    if (actions as? [String])?.contains("AXPress")==true {
        return AXUIElementPerformAction(button,kAXPressAction as CFString) == .success
    }
    func ready()->Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier==pid &&
        ax(window,"AXMain") as? Bool==true && NSEvent.pressedMouseButtons==0
    }
    var pos=CGPoint.zero,size=CGSize.zero
    guard ready(),let p=ax(button,"AXPosition"),let s=ax(button,"AXSize"),
          AXValueGetValue(p as! AXValue,.cgPoint,&pos),AXValueGetValue(s as! AXValue,.cgSize,&size),
          size.width>1,size.height>1,let old=CGEvent(source:nil)?.location else{return false}
    let point=CGPoint(x:floor(pos.x+size.width/2),y:floor(pos.y+size.height/2))
    func event(_ type:CGEventType)->CGEvent? {
        CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.left)
    }
    guard let move=event(.mouseMoved),let down=event(.leftMouseDown),let up=event(.leftMouseUp) else{return false}
    move.post(tap:.cghidEventTap)
    defer {if CGEvent(source:nil)?.location==point {CGWarpMouseCursorPosition(old)}}
    Thread.sleep(forTimeInterval:0.24)
    var hit:AXUIElement?
    guard ready(),validate(),ax(button,"AXEnabled") as? Bool==true,
          AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,
          let hit,CFEqual(hit,button) || (ax(hit,"AXRole") as? String=="AXStaticText" && (ax(hit,"AXParent").map{CFEqual($0,button)} ?? false)),CGEvent(source:nil)?.location==point,ready() else{return false}
    down.post(tap:.cghidEventTap)
    Thread.sleep(forTimeInterval:0.05)
    up.post(tap:.cghidEventTap)
    Thread.sleep(forTimeInterval:0.1)
    return true
}

// Desktop's Window menu can list named windows omitted by AXWindows on
// other Spaces. A diamond marks a minimized window. No menu is opened.
func desktopMenuWindows()->[String:AXUIElement] {
    guard let app=NSRunningApplication.runningApplications(withBundleIdentifier:"com.openai.codex")
        .first(where:{$0.bundleURL?.path=="/Applications/ChatGPT.app"}),
        let menu=ax(AXUIElementCreateApplication(app.processIdentifier),"AXMenuBar"),
        CFGetTypeID(menu)==AXUIElementGetTypeID(),
        let group=children(menu as! AXUIElement).first(where:{ax($0,"AXTitle") as? String=="Window"}) else{return [:]}
    var windows=[String:AXUIElement](),duplicates=Set<String>()
    for entry in children(group).flatMap(children) {
        guard ax(entry,"AXIdentifier") as? String=="makeKeyAndOrderFront:",
              let title=ax(entry,"AXTitle") as? String,!["","ChatGPT","New chat","Dot"].contains(title),
              ["","✓"].contains(ax(entry,"AXMenuItemMarkChar") as? String ?? ""),
              ax(entry,"AXEnabled") as? Bool==true else {continue}
        if windows.updateValue(entry,forKey:title) != nil {duplicates.insert(title)}
    }
    return windows.filter{!duplicates.contains($0.key)}
}
