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
    private func tree(_ window:AXUIElement,webOnly:Bool=false)throws->[AXUIElement] {
        var items=[window],i=0,matched=false
        while i<items.count && i<3000 {
            let e=items[i];i+=1
            let role=str(e,"AXRole")
            if role=="AXWebArea" {
                guard str(e,"AXTitle")==row.title else {throw Failure.invalid}
                matched=true
                if webOnly {return [e]}
            }
            if role != "AXTextArea" && role != "AXStaticText" {
                items += attribute(e,"AXChildren") as? [AXUIElement] ?? []
            }
        }
        guard matched,i==items.count else {throw Failure.invalid}
        return items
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
        guard AXIsProcessTrusted(),!row.rawGoal.isEmpty,!row.title.isEmpty,NSEvent.pressedMouseButtons==0,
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
        guard initial.contains(where:{str($0,"AXRole")=="AXButton" && str($0,"AXTitle").contains(compact(row.rawGoal))}) else {throw Failure.invalid}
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
        let field=try unique(tree(w),"AXTextArea","Goal")
        func ready()->Bool {
            WindowInventory.title(w)==row.title &&
            attribute(w,"AXMinimized") as? Bool==false && NSEvent.pressedMouseButtons==0
        }
        let raw=str(field,"AXValue")
        let original=raw.hasSuffix("\n") ? String(raw.dropLast()):raw
        guard ready(),original.isEmpty || compact(original)==compact(expected) || original==edit.text else {throw Failure.invalid}
        if original != edit.text {
            guard reader.verifiedWindow(row) != nil,str(field,"AXValue")==raw,
                  AXUIElementSetAttributeValue(field,kAXValueAttribute as CFString,edit.text as CFString) == .success else {throw Failure.invalid}
        }
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval:0.16)
            guard ready() else {throw Failure.invalid}
            let updated=try tree(w)
            guard CFEqual(field,try unique(updated,"AXTextArea","Goal")) else {throw Failure.invalid}
            if str(field,"AXValue") != edit.text {continue}
            let save=try unique(updated,"AXButton","Save")
            if attribute(save,"AXEnabled") as? Bool != true {continue}
            guard str(field,"AXValue")==edit.text else {throw Failure.invalid}
            guard reader.verifiedWindow(row) != nil,ready(),str(field,"AXValue")==edit.text else {throw Failure.invalid}
            if !foreground() {
                // No cursor or key events in another Space. Only address
                // this exact Save control and independently read back the Goal.
                guard AXUIElementPerformAction(save,kAXPressAction as CFString) == .success else {throw Failure.rejected}
                return
            }
            guard desktopPress(save,w,validate:{ready() && str(field,"AXValue")==edit.text && str(save,"AXTitle")=="Save"}) else {throw Failure.invalid}
            return
        }
        throw Failure.invalid
    }
}
