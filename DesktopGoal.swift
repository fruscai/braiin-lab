import AppKit
import ApplicationServices

// Only after an explicit Save & Start or play/pause. Never type in the composer.
// A changed or ambiguous UI stops the operation. Never submit an unverified edit.
struct DesktopGoal {
    let edit:GoalChange
    private var row:Chat {edit.row}
    private func attribute(_ e:AXUIElement,_ key:String)->AnyObject? {
        var result:CFTypeRef?
        AXUIElementCopyAttributeValue(e,key as CFString,&result)
        return result
    }
    private func str(_ e:AXUIElement,_ key:String)->String {attribute(e,key) as? String ?? ""}
    private func tree(_ window:AXUIElement)throws->[AXUIElement] {
        var pending=[(window,false)],controls=[AXUIElement](),matched=false
        let deadline=ProcessInfo.processInfo.systemUptime+2
        while let (element,inside)=pending.popLast() {
            guard ProcessInfo.processInfo.systemUptime<deadline,let node=ControlNode(element) else {throw Failure.invalid}
            let web=node.role=="AXWebArea"
            if web {
                // Never target an embedded preview, even if it has a Save button.
                if inside {continue}
                guard node.title==row.title,!matched else {throw Failure.invalid}
                matched=true
            }
            if inside,["AXButton","AXTextArea"].contains(node.role) {
                controls.append(element)
                continue
            }
            if ["AXLandmarkNavigation","AXLandmarkComplementary","AXTabPanel"].contains(node.subrole)
                || ["AXStaticText","AXLink","AXImage","AXHeading","AXTable","AXParagraph","AXListItem"].contains(node.role) {continue}
            pending+=node.parts.map{($0,inside || web)}
        }
        guard matched else {throw Failure.invalid}
        return controls
    }
    private func unique(_ list:[AXUIElement],_ role:String,_ label:String)throws->AXUIElement {
        let found=list.filter{str($0,"AXRole")==role && str($0,"AXTitle")==label}
        guard found.count==1 else {throw Failure.invalid}
        return found[0]
    }
    private func click(_ control:AXUIElement,_ window:AXUIElement,_ pid:pid_t)throws {
        let expected=str(control,"AXTitle")
        guard desktopPress(control,window,validate:{
            WindowInventory.title(window)==row.title && str(control,"AXTitle")==expected
        }) else {throw Failure.invalid}
        Thread.sleep(forTimeInterval:0.4)
    }
    func submit(reader:Reader)throws {
        guard AXIsProcessTrusted(),!row.rawGoal.isEmpty,!row.title.isEmpty,
              let app=NSRunningApplication.runningApplications(withBundleIdentifier:"com.openai.codex").first(where:{$0.bundleURL?.path=="/Applications/ChatGPT.app"}) else {throw Failure.invalid}
        // Keep the same live window across Spaces. A fresh AXWindows list
        // may omit it. Never substitute a different same-title window.
        guard let w=reader.verifiedWindow(row) else {throw Failure.rejected}
        func foreground()->Bool {
            app.isActive && attribute(w,"AXMain") as? Bool==true &&
            ((attribute(AXUIElementCreateApplication(app.processIdentifier),"AXWindows") as? [AXUIElement])?.contains{CFEqual($0,w)}==true)
        }
        let initial=try tree(w)
        let expected=editableGoal(row.rawGoal)
        func compact(_ text:String)->String{text.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")}
        let matchesHeader=initial.contains{str($0,"AXRole")=="AXButton" && compact(str($0,"AXTitle")).contains(compact(row.rawGoal))}
        // Desktop may truncate a long objective in the header. An edit can
        // still prove its identity from the complete field before writing.
        guard matchesHeader || edit.replace else {throw Failure.invalid}
        if edit.removing {
            try click(unique(initial,"AXButton","Clear goal"),w,app.processIdentifier)
            return
        }
        if !edit.replace {
            guard edit.state=="active" || edit.state=="paused" else {throw Failure.invalid}
            try click(unique(initial,"AXButton",edit.state=="active" ? "Resume goal":"Pause goal"),w,app.processIdentifier)
            return
        }
        guard edit.state=="active" else {throw Failure.invalid}
        if !initial.contains(where:{str($0,"AXRole")=="AXTextArea" && str($0,"AXTitle")=="Goal"}) {
            let editButton=try unique(initial,"AXButton","Edit goal")
            if foreground() {try click(editButton,w,app.processIdentifier)}
            else {
                guard AXUIElementPerformAction(editButton,kAXPressAction as CFString) == .success else {throw Failure.rejected}
                Thread.sleep(forTimeInterval:0.45)
            }
        }
        var opened:AXUIElement?
        for attempt in 0..<8 {
            if attempt>0 {Thread.sleep(forTimeInterval:0.14)}
            if let candidate=try? unique(tree(w),"AXTextArea","Goal") {opened=candidate;break}
        }
        guard let field=opened else {throw Failure.invalid}
        func ready()->Bool {
            WindowInventory.title(w)==row.title &&
            attribute(w,"AXMinimized") as? Bool==false && (!foreground() || NSEvent.pressedMouseButtons==0)
        }
        func value()->String? {
            guard let raw=attribute(field,"AXValue") as? String else {return nil}
            return raw.hasSuffix("\n") && raw != edit.text ? String(raw.dropLast()):raw
        }
        guard ready(),let original=value(),
              original==expected || original==row.rawGoal ||
              (matchesHeader && (original.isEmpty || compact(original)==compact(expected) || original==edit.text)) else {throw Failure.invalid}
        if original != edit.text {
            guard reader.verifiedWindow(row) != nil,value()==original,
                  AXUIElementSetAttributeValue(field,kAXValueAttribute as CFString,edit.text as CFString) == .success else {throw Failure.invalid}
        }
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval:0.16)
            guard ready() else {throw Failure.invalid}
            let updated=try tree(w)
            guard CFEqual(field,try unique(updated,"AXTextArea","Goal")) else {throw Failure.invalid}
            if value() != edit.text {continue}
            guard let save=try? unique(updated,"AXButton","Save") else {continue}
            if attribute(save,"AXEnabled") as? Bool != true {continue}
            guard value()==edit.text else {throw Failure.invalid}
            guard reader.verifiedWindow(row) != nil,ready(),value()==edit.text else {throw Failure.invalid}
            if !foreground() {
                // No cursor or key events in another Space. Only address
                // this exact Save control and independently read back the Goal.
                guard AXUIElementPerformAction(save,kAXPressAction as CFString) == .success else {throw Failure.rejected}
                return
            }
            guard desktopPress(save,w,validate:{ready() && value()==edit.text && str(save,"AXTitle")=="Save"}) else {throw Failure.invalid}
            return
        }
        throw Failure.invalid
    }
}
