import AppKit
import ApplicationServices

private func role(_ e:AXUIElement)->String {ax(e,"AXRole") as? String ?? ""}
private func title(_ e:AXUIElement)->String {ax(e,"AXTitle") as? String ?? ""}
private func enabled(_ e:AXUIElement)->Bool {ax(e,"AXEnabled") as? Bool==true}
private func fieldValue(_ e:AXUIElement)->String? {
    guard let value=ax(e,"AXValue") as? String else {return nil}
    return value.hasSuffix("\n") ? String(value.dropLast()):value
}
struct LiveQuestion {
    let node:AXUIElement
    let text:String
    let choices:[String]
    var key:QuestionKey?
    init(_ group:AXUIElement,_ text:String) {
        self.node=group;self.text=text
        let radios=children(group).filter{role($0)=="AXRadioGroup"}.flatMap(children)
        let labels=radios.filter{role($0)=="AXRadioButton" && enabled($0)}.map(title)
        choices=Set(labels).count==labels.count && !labels.contains("") && !text.isEmpty ? labels:[]
    }
}

enum ReplyResult {case submitted,needsChat,unavailable,changed,check,draft,notRunning,noInput}
enum DesktopReply {
    // Only inspect the exact primary conversation. Ignore editors, side chats
    // and embedded pages, even if they use identical composer controls.
    static func composer(_ window:AXUIElement,chatTitle:String)->AXUIElement? {
        var stack=[(window,false,false)],matches=[AXUIElement]()
        let deadline=ProcessInfo.processInfo.systemUptime+1.2
        while let (e,main,conversation)=stack.popLast(){
            if ProcessInfo.processInfo.systemUptime>deadline {return nil}
            guard let node=ControlNode(e) else {return nil}
            let r=node.role
            if r=="AXWebArea" && node.title != chatTitle {continue}
            if r=="AXTextArea",main,conversation,["Work with ChatGPT","Work with Codex"].contains(node.title),enabled(e) {
                matches.append(e);continue
            }
            guard ["AXWindow","AXWebArea","AXGroup","AXScrollArea","AXSplitGroup"].contains(r) else {continue}
            let sub=node.subrole
            if ["AXLandmarkNavigation","AXLandmarkComplementary","AXTabPanel","AXLandmarkBanner"].contains(sub){continue}
            let inside=main || sub=="AXLandmarkMain"
            let region=conversation || (sub=="AXLandmarkRegion" && node.title=="Conversation")
            stack+=node.parts.map{($0,inside,region)}
        }
        return matches.count==1 ? matches.first:nil
    }
    // An option is a radio control, not text to paste into the custom answer.
    // Bind both selection and submission to the same question and window.
    private static func answer(_ text:String,row:Chat,window:AXUIElement,reader:Reader)->ReplyResult {
        guard let expected=row.question,expected.choices.contains(text),row.live=="Question",
              let key=expected.key,key.thread==row.id else{return .changed}
        func stillOpen()->Bool {
            DesktopActivity()?.questionKey(thread:row.id,title:expected.text,choices:expected.choices)==key &&
                DesktopActivity()?.questionAnswers(key)?.isEmpty==true
        }
        func controlsForQuestion()->(radio:AXUIElement,send:AXUIElement)? {
            guard WindowInventory.title(window)==row.title,
                  let form=pendingQuestion(window,title:row.title),CFEqual(form.node,expected.node),
                  form.text==expected.text,form.choices==expected.choices else{return nil}
            let parts=children(form.node)
            guard parts.filter({role($0)=="AXTextArea"}).allSatisfy({fieldValue($0)==""}) else{return nil}
            let radios=parts.filter{role($0)=="AXRadioGroup"}.flatMap(children)
                .filter{role($0)=="AXRadioButton" && title($0)==text && enabled($0)}
            let send=parts.filter{role($0)=="AXButton" && title($0)=="Send"}
            guard radios.count==1,send.count==1 else{return nil}
            return (radios[0],send[0])
        }
        func selected(_ radio:AXUIElement)->Bool {
            (ax(radio,"AXValue") as? NSNumber)?.boolValue==true || ax(radio,"AXSelected") as? Bool==true
        }
        guard let controls=controlsForQuestion(),stillOpen() else{return .changed}
        if !selected(controls.radio) {
            guard desktopPress(controls.radio,window,validate:{
                controlsForQuestion().map{CFEqual($0.radio,controls.radio)} ?? false
            }) else{return .needsChat}
        }
        for _ in 0..<12 {
            Thread.sleep(forTimeInterval:0.09)
            guard let current=controlsForQuestion() else{return .check}
            guard selected(current.radio),enabled(current.send) else{continue}
            guard reader.verifiedWindow(row) != nil,desktopPress(current.send,window,validate:{
                guard let checked=controlsForQuestion() else{return false}
                return CFEqual(checked.send,current.send) && selected(checked.radio) && enabled(checked.send) && stillOpen()
            }) else{return .needsChat}
            for _ in 0..<24 {
                Thread.sleep(forTimeInterval:0.15)
                guard let answers=DesktopActivity()?.questionAnswers(key),!answers.isEmpty else {continue}
                return answers.count==1 && answers[0].text==text ? .submitted:.check
            }
            return .check
        }
        return .needsChat
    }

    static func send(_ text:String,row:Chat,choice:Bool,reader:Reader)->ReplyResult {
        guard !text.isEmpty,
              !text.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("/") else {return .changed}
        if !choice,!row.isChatGPT,row.parent==nil,let owner=Connection.desktopOwner(for:row.id) {
            guard (try? owner.canSteer(row))==true else{return .changed}
            let input:Object=["type":"text","text":text,"text_elements":[]]
            let clientID=UUID().uuidString.lowercased()
            do {
                let receipt=try owner.ask(.steer,["threadId":row.id,"expectedTurnId":row.turnID,
                    "clientUserMessageId":clientID,"input":[input]])
                guard receipt["turnId"] as? String==row.turnID else {return .check}
            } catch Failure.rejected {return .changed}
            catch { /* A lost acknowledgment can still have a saved receipt. */ }
            // Same identity check as the original BRAIIN. A turn ID alone
            // does not establish that this particular message was applied.
            for attempt in 0..<24 {
                if attempt>0 {Thread.sleep(forTimeInterval:0.15)}
                if DesktopActivity()?.messageOrdinal(row,text:text,clientID:clientID) != nil {return .submitted}
            }
            return .check // Never send a second copy after a lost response.
        }
        guard let window=reader.verifiedWindow(row) else{return .changed}
        if choice {return answer(text,row:row,window:window,reader:reader)}
        func target()->AXUIElement? {
            guard WindowInventory.title(window)==row.title,ax(window,"AXMinimized") as? Bool==false else {return nil}
            let form=pendingQuestion(window,title:row.title)
            guard form==nil,!row.attention else {return nil}
            return composer(window,chatTitle:row.title)
        }
        func controls(_ field:AXUIElement)->[AXUIElement] {
            guard let p=ax(field,"AXParent") else{return []}
            return children(p as! AXUIElement)
        }
        guard let field=target(),enabled(field),let initial=fieldValue(field) else {return .changed}
        let steer = !row.isChatGPT
        if steer && (row.live != "Running" || row.turn != "inProgress" || row.turnID.isEmpty) {return .notRunning}
        func currentTurn()->Bool { !steer || DesktopActivity()?.confirmsRunningTurn(row)==true }
        let action=steer ? "Steer":"Send"
        let before=controls(field)
        func has(_ label:String)->Bool {before.contains{role($0)=="AXButton" && title($0)==label}}
        guard initial.isEmpty || initial==text else {return .draft}
        if initial.isEmpty {
            if steer && !has("Stop") && !has("Steer") {return .notRunning}
            guard !before.contains(where:{role($0)=="AXButton" && ["Send","Steer"].contains(title($0)) && enabled($0)}),
                  fieldValue(field)=="" else {return .changed}
            // One field-scoped write. No keystrokes, clipboard, Space switch or focus change.
            guard reader.verifiedWindow(row) != nil,currentTurn() else {return .changed}
            guard let fresh=target(),CFEqual(fresh,field),fieldValue(fresh)=="",
                  AXUIElementSetAttributeValue(fresh,kAXValueAttribute as CFString,text as CFString) == .success else{return .noInput}
        }
        for _ in 0..<12 {
            Thread.sleep(forTimeInterval:0.09)
            guard WindowInventory.title(window)==row.title else {return .check}
            guard fieldValue(field)==text else {continue}
            let candidates=controls(field).filter{role($0)=="AXButton" && title($0)==action && enabled($0)}
            guard candidates.count==1 else {continue}
            guard reader.verifiedWindow(row) != nil,let current=target(),CFEqual(current,field),fieldValue(current)==text,
                  controls(current).contains(where:{CFEqual($0,candidates[0]) && title($0)==action && enabled($0)}) else {return .check}
            let baseline=steer ? DesktopActivity()?.messageOrdinal(row):nil
            if steer && (baseline==nil || !currentTurn()) {return .changed}
            func words(_ s:String)->String {s.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")}
            func containsReply(_ messages:[SavedStep])->Bool {
                messages.contains{$0.speaker=="You" && words($0.fullText)==words(text)}
            }
            let prior=steer ? [] : visibleMessages(window,title:row.title)
            // Exactly one press. Do not click screen coordinates for a control
            // that can turn into Stop between observation and delivery.
            guard desktopPress(candidates[0],window,validate:{
                WindowInventory.title(window)==row.title && fieldValue(current)==text &&
                title(candidates[0])==action
            }) else{return .check}
            for _ in 0..<20 {
                Thread.sleep(forTimeInterval:0.15)
                if let baseline {
                    if let ordinal=DesktopActivity()?.messageOrdinal(row,text:text),ordinal>baseline {return .submitted}
                } else if WindowInventory.title(window)==row.title,fieldValue(field)=="" {
                    guard !prior.isEmpty,!containsReply(prior) else {return .check}
                    let latest=visibleMessages(window,title:row.title)
                    if containsReply(latest),reader.verifiedWindow(row) != nil {return .submitted}
                }
            }
            return .check
        }
        return fieldValue(field)=="" ? .noInput:.check
    }
}
