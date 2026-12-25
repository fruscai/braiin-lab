import AppKit
import SwiftUI

extension Chat {
    var section:Int {
        if document {return 2}
        if parent != nil {return 1}
        return ["None","Unknown","Unavailable"].contains(goal) ? 1 : 0
    }
    static let headings=["Agents","Threads","Documents"]
}

enum SixPointGoal {
    static let fields=["outcome","verification_layer","conditions","boundaries","stop_conditions","systematic_stepwise_procedure"]
    static func draft(_ input:String, existing:String) throws -> String {
        let prompt=input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !prompt.isEmpty else {throw Failure.invalid}
        if prompt.hasPrefix("{") || prompt.hasPrefix("[") {
            guard let supplied=try JSONSerialization.jsonObject(with:Data(prompt.utf8)) as? Object,
                  fields.allSatisfy({supplied[$0] != nil}) else {throw Failure.invalid}
            return input
        }
        var obj:Object=[
            "verification_layer":"Check the requested outcome against real evidence and report any gaps.",
            "conditions":["Meet the stated requirements and verify each one before marking the Goal complete."],
            "boundaries":"Stay within the requested scope and existing permissions. Ask before irreversible or external actions.",
            "stop_conditions":"Stop when the outcome is verified. If blocked, explain the missing decision or access and leave the Goal incomplete.",
            "systematic_stepwise_procedure":["Check the starting state and requirements.","Carry out the work in small steps.","Verify the result, correct issues and report what remains."]]
        if let previous=try? JSONSerialization.jsonObject(with:Data(existing.utf8)) as? Object {
            // A replacement sentence starts a fresh objective. Retain safety
            // boundaries without inheriting obsolete success criteria.
            if let boundaries=previous["boundaries"] {obj["boundaries"]=boundaries}
        }
        obj["outcome"]=prompt
        let keys=fields+obj.keys.filter{!fields.contains($0)}.sorted()
        func encode(_ value:Any)throws->String {
            let data=try JSONSerialization.data(withJSONObject:value,options:[.fragmentsAllowed,.withoutEscapingSlashes,.sortedKeys])
            return String(decoding:data,as:UTF8.self)
        }
        let lines=try keys.map{ key in try "  "+encode(key)+": "+encode(obj[key] as Any)}
        return "{\n"+lines.joined(separator:",\n")+"\n}"
    }
}

private final class GoalWindow:NSPanel,NSWindowDelegate,NSTextViewDelegate {
    var result:GoalChange?
    private let row:Chat
    private let saved:String
    private let originalWording:String?
    private var wording:String
    private let editor=NSTextView()
    private let mode=NSSegmentedControl(labels:["My text","Six points"],trackingMode:.selectOne,target:nil,action:nil)
    private let framework=NSButton(checkboxWithTitle:"Use six-point framework",target:nil,action:nil)
    private let saveButton=NSButton(title:"Save & Start",target:nil,action:nil)
    private let notice=NSTextField(labelWithString:"")
    private var preview=false
    private var updating=false
    private var output:String? {
        let text=preview ? wording:editor.string
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return nil}
        if framework.state == .on,originalWording==text {return saved}
        return framework.state == .on ? try? SixPointGoal.draft(text,existing:saved):text
    }
    init(row:Chat,draft:String?) {
        self.row=row
        saved=editableGoal(row.rawGoal)
        let base=draft ?? saved
        let parsed=(try? JSONSerialization.jsonObject(with:Data(base.utf8))) as? Object
        originalWording = draft==nil && SixPointGoal.fields.allSatisfy({parsed?[$0] != nil}) ? parsed?["outcome"] as? String:nil
        wording=parsed?["outcome"] as? String ?? base
        super.init(contentRect:NSRect(x:0,y:0,width:680,height:505),styleMask:[.nonactivatingPanel,.titled,.closable,.resizable],backing:.buffered,defer:false)
        title="Edit Goal";level = .floating;delegate=self;isReleasedWhenClosed=false
        appearance=NSAppearance(named:.aqua);sharingType = .none;backgroundColor = .white
        let image=NSImageView()
        image.image=logo;image.imageScaling = .scaleProportionallyUpOrDown
        image.widthAnchor.constraint(equalToConstant:86).isActive=true
        image.heightAnchor.constraint(equalToConstant:38).isActive=true
        let heading=NSTextField(labelWithString:row.title)
        heading.font = .systemFont(ofSize:14,weight:.semibold)
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let header=NSStackView(views:[image,heading,NSView()])
        header.spacing=14
        framework.state=UserDefaults.standard.object(forKey:"sixPoint") as? Bool == false ? .off:.on
        framework.target=self;framework.action=#selector(toggle)
        mode.target=self;mode.action=#selector(changeGoalView);mode.selectedSegment=0;mode.isHidden=framework.state == .off
        let bar=NSStackView(views:[framework,NSView(),mode])
        let scroll=NSScrollView()
        scroll.hasVerticalScroller=true;scroll.borderType = .noBorder
        scroll.wantsLayer=true;scroll.layer?.cornerRadius=10;scroll.layer?.borderWidth=1
        scroll.layer?.borderColor=NSColor(white:0.88,alpha:1).cgColor
        editor.isRichText=false;editor.isAutomaticQuoteSubstitutionEnabled=false
        editor.isAutomaticDashSubstitutionEnabled=false;editor.isAutomaticTextReplacementEnabled=false
        editor.isAutomaticSpellingCorrectionEnabled=false;editor.allowsUndo=true
        editor.isVerticallyResizable=true;editor.isHorizontallyResizable=false
        editor.autoresizingMask=[.width];editor.textContainer?.widthTracksTextView=true
        editor.textContainerInset=NSSize(width:9,height:12)
        editor.font = .systemFont(ofSize:14);editor.string=wording
        editor.setAccessibilityLabel("Goal wording")
        scroll.documentView=editor;editor.delegate=self
        let cancel=NSButton(title:"Cancel",target:self,action:#selector(cancelEdit))
        cancel.keyEquivalent="\u{1b}"
        saveButton.target=self;saveButton.action=#selector(saveEdit)
        saveButton.bezelColor=NSColor(violet)
        notice.textColor = .secondaryLabelColor;notice.font = .systemFont(ofSize:11)
        notice.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let footer=NSStackView(views:[notice,NSView(),cancel,saveButton])
        let stack=NSStackView(views:[header,bar,scroll,footer])
        stack.orientation = .vertical;stack.spacing=12;stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints=false
        let root=contentView!
        root.addSubview(stack)
        for v in [header,bar,scroll,footer] {v.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true}
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:20),
            stack.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-20),
            stack.topAnchor.constraint(equalTo:root.topAnchor,constant:14),
            stack.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-16),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:130)])
        contentMinSize=NSSize(width:520,height:330)
        center();setFrameAutosaveName("LabGoalEditor");initialFirstResponder=editor
        editor.selectAll(nil);validateText()
    }
    private func validateText(){
        let value=output,count=value?.unicodeScalars.count ?? 0
        let unchanged=value==saved
        let resume=unchanged && ["paused","blocked","complete"].contains(row.rawState)
        saveButton.title=resume ? "Resume Goal":"Save & Start"
        saveButton.isEnabled=value != nil && (resume || (!unchanged && count<=4000))
        if value==nil {notice.stringValue="Enter a sentence or a complete six-point Goal."}
        else if unchanged && !resume {notice.stringValue="Edit your text to save a change."}
        else if count>4000 && !resume {notice.stringValue="Shorten by "+String(count-4000)+" characters"}
        else {notice.stringValue=""}
    }
    func textDidChange(_ notification:Notification){
        if !preview && !updating {wording=editor.string;validateText()}
    }
    private func display(_ show:Bool){
        if !preview {wording=editor.string}
        let generated=output
        updating=true
        preview=show;mode.selectedSegment=show ? 1:0
        editor.isEditable = !show
        editor.string=show ? (generated ?? "Enter a goal in My text."):wording
        editor.scrollRangeToVisible(NSRange(location:0,length:0))
        updating=false;validateText()
    }
    @objc private func toggle(){mode.isHidden=framework.state == .off;display(!mode.isHidden && !editor.string.isEmpty)}
    @objc private func changeGoalView(){display(mode.selectedSegment==1)}
    @objc private func saveEdit(){
        if !preview {wording=editor.string}
        validateText()
        guard saveButton.isEnabled,let value=output else {return}
        UserDefaults.standard.set(framework.state == .on,forKey:"sixPoint")
        result=GoalChange(row:row,text:value,state:"active")
        NSApp.stopModal()
    }
    @objc private func cancelEdit(){NSApp.abortModal()}
    func windowShouldClose(_ sender:NSWindow)->Bool {NSApp.abortModal();return false}
    override func cancelOperation(_ sender:Any?) {NSApp.abortModal()}
}

struct GoalChange {
    let row:Chat, text:String, state:String
    var removing=false
    var replace:Bool {text != editableGoal(row.rawGoal)}
    static func review(_ row:Chat, draft:String?=nil) -> GoalChange? {
        let panel=GoalWindow(row:row,draft:draft)
        panel.hidesOnDeactivate=false;panel.makeKeyAndOrderFront(nil)
        NSApp.runModal(for:panel)
        panel.orderOut(nil)
        return panel.result
    }

    func commit(reader:Reader) throws -> String {
        let c:Connection, direct:Bool
        if let owner=Connection.desktopOwner(for:row.id) {
            c=owner;direct=true
        } else {
            c=try Connection();direct=false
        }
        let meta=try c.metadata(row.id)
        guard meta["name"] as? String == row.title else {return "Thread changed. Reopen the Goal."}
        let key:Object=["threadId":row.id]
        let old=try c.ask(.goal,key)["goal"]
        if let g=old as? Object {
            guard g["threadId"] as? String==row.id, g["objective"] as? String==row.rawGoal,
                  g["createdAt"] as? Int==row.goalCreated, g["status"] as? String==row.rawState, g["tokenBudget"] as? Int==row.budget else {
                return "Goal changed. Reopen it before saving."
            }
        } else if !(old is NSNull && row.goal=="None") {return "Could not verify the current Goal."}
        if removing && (row.rawGoal.isEmpty || !["paused","blocked","complete"].contains(row.rawState) || replace) {
            return "The Goal changed. Check its current state."
        }
        var params:Object=["threadId":row.id,"origin":"user","status":state]
        if replace {
            params["objective"]=text
            if let budget=row.budget {params["tokenBudget"]=budget}
        }
        // Use the owning connection if available. A separate writer can be
        // rejected while Desktop keeps an idle thread loaded. Never retry an
        // uncertain write. Only an explicit refusal permits a native handoff.
        var native=false
        do {
            if removing {
                let result=try c.ask(.clearGoal,["threadId":row.id,"origin":"user"])
                guard result["cleared"] as? Bool==true else {return "Couldn’t remove the Goal."}
            } else { _ = try c.ask(.setGoal,params) }
        }
        catch let refusal as GoalRejection {
            guard !direct,refusal.message.lowercased().contains("active writer") else {throw refusal}
            guard !row.rawGoal.isEmpty else {
                return "Desktop holds this chat. New Goal not saved. Your draft is in Add Goal."
            }
            native=true
        }
        if native {
            guard row.windowOpen else {return "Goal unchanged. Desktop needs the chat open."}
            guard AXIsProcessTrusted() else {return "Allow Braiin in Accessibility to update this open Goal."}
            do {try DesktopGoal(edit:self).submit(reader:reader)}
            catch Failure.rejected {return "Desktop couldn’t update this Goal in the background."}
            catch {return "Couldn’t confirm the change. Check the Goal in ChatGPT."}
        }
        let independent=try Connection()
        for attempt in 0..<8 {
            if attempt>0 {Thread.sleep(forTimeInterval:0.35)}
            let current=try independent.ask(.goal,key)["goal"]
            if removing {
                if current is NSNull {return ""}
                continue
            }
            if let saved=current as? Object,
               saved["threadId"] as? String==row.id, editableGoal(saved["objective"] as? String ?? "")==text,
               saved["status"] as? String==state,saved["tokenBudget"] as? Int==row.budget {return ""}
        }
        if let stored=try independent.ask(.goal,key)["goal"] as? Object,stored["threadId"] as? String==row.id {
            if stored["objective"] as? String==row.rawGoal && stored["status"] as? String==row.rawState {
                return "Goal unchanged. Your draft is in Edit Goal."
            }
            if stored["objective"] as? String==text && stored["status"] as? String=="paused" {
                return "Goal saved. Still paused."
            }
        }
        return "Couldn’t verify the update. Check the Goal in ChatGPT."
    }
}
