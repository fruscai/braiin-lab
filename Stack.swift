import AppKit
import SwiftUI
import CoreImage

private let ink=Color(red:23/255,green:26/255,blue:40/255)
private let edge=Color(red:233/255,green:235/255,blue:240/255)
private let selectedFill=Color(red:249/255,green:248/255,blue:254/255)
private let warning=Color(red:151/255,green:85/255,blue:25/255)
private var hairline:some View {Rectangle().fill(edge).frame(height:1)}
private let muted=Color(red:101/255,green:105/255,blue:115/255)
private let surface=Color(red:244/255,green:245/255,blue:247/255)
let violet=Color(red:106/255,green:94/255,blue:194/255)

// Display the approved dark-background mark with ink lettering on white.
let logo:NSImage? = {
    guard let url=Bundle.main.url(forResource:"braiin-wordmark",withExtension:"png"),
          let source=CIImage(contentsOf:url) else {return nil}
    let crop=source.cropped(to:CGRect(x:452,y:317,width:738,height:332))
    let image=crop.applyingFilter("CIColorMatrix",parameters:[
        "inputRVector":CIVector(x:0.012,y:0,z:0,w:0),
        "inputGVector":CIVector(x:-0.98,y:1,z:0,w:0),
        "inputBVector":CIVector(x:-0.94,y:0,z:1,w:0),
        "inputAVector":CIVector(x:0,y:0,z:1.52,w:0),
        "inputBiasVector":CIVector(x:0,y:0,z:0,w:-0.44)])
    guard let cg=CIContext().createCGImage(image,from:crop.extent) else {return nil}
    return NSImage(cgImage:cg,size:NSSize(width:83,height:37))
}()

private final class Grip:NSView {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool {true}
    override func resetCursorRects(){addCursorRect(bounds,cursor:.openHand)}
    override func mouseDown(with event:NSEvent){
        guard let panel=window else{return}
        (panel.delegate as? App)?.drag(event)
    }
}
private struct DragArea:NSViewRepresentable {
    func makeNSView(context:Context)->NSView{
        let grip=Grip();grip.toolTip="Drag Braiin";return grip
    }
    func updateNSView(_ nsView:NSView,context:Context){}
}

// Only window controls accept the first click while another app is active.
private final class WindowControl:NSButton {
    var performControl:(()->Void)?
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override var acceptsFirstResponder:Bool {false}
    @objc func runControl(){performControl?()}
}
private struct PanelControl:NSViewRepresentable {
    let symbol:String,label:String,identifier:String,action:()->Void
    func makeNSView(context:Context)->WindowControl {
        let button=WindowControl()
        button.title="";button.isBordered=false;button.imagePosition = .imageOnly
        button.setButtonType(.momentaryChange)
        button.target=button;button.action=#selector(WindowControl.runControl)
        button.focusRingType = .none
        return button
    }
    func updateNSView(_ button:WindowControl,context:Context) {
        button.performControl=action
        button.image=NSImage(systemSymbolName:symbol,accessibilityDescription:label)
        button.contentTintColor = .secondaryLabelColor
        button.toolTip=label;button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier)
    }
}

private enum Mark {
    case stack,track,cube,dot,job,chat
    var color:Color {
        switch self {
        case .stack:return violet
        case .track:return Color(red:17/255,green:123/255,blue:114/255)
        case .cube,.dot:return Color(red:56/255,green:101/255,blue:190/255)
        case .job:return Color(red:176/255,green:79/255,blue:96/255)
        case .chat:return muted
        }
    }
    func glyph(_ size:CGFloat)->some View {
        Canvas { ctx,box in
            ctx.scaleBy(x:box.width/24,y:box.height/24)
            var path=Path()
            func stroke(_ pts:[(CGFloat,CGFloat)]) {
                path.addLines(pts.map{CGPoint(x:$0.0,y:$0.1)})
            }
            switch self {
            case .stack:
                stroke([(12,3),(2,8),(12,13),(22,8),(12,3)])
                stroke([(3,12),(12,17),(21,12)])
                stroke([(3,16),(12,21),(21,16)])
            case .track:
                for r:CGFloat in [9,5] {
                    path.move(to:CGPoint(x:12+r,y:12))
                    path.addArc(center:CGPoint(x:12,y:12),radius:r,startAngle:.zero,endAngle:.degrees(270),clockwise:false)
                }
                stroke([(12,12),(20,4)]);stroke([(17,4),(20,4),(20,7)])
            case .cube:
                stroke([(12,2),(3,7),(3,17),(12,22),(21,17),(21,7),(12,2),(12,22)])
                stroke([(3,7),(12,12),(21,7)]);stroke([(3,17),(12,12),(21,17)])
            case .dot:
                for x in [4,12,20] {
                    path.addEllipse(in:CGRect(x:x-2,y:10,width:4,height:4))
                }
            case .job:
                path.addRoundedRect(in:CGRect(x:2,y:7,width:20,height:13),cornerSize:CGSize(width:3,height:3))
                stroke([(8,7),(8,4),(16,4),(16,7)])
                stroke([(2,11),(12,14),(22,11)]);stroke([(12,13),(12,16)])
            case .chat:
                stroke([(4,4),(20,4),(20,17),(9,17),(4,21),(4,4)])
                stroke([(8,9),(16,9)]);stroke([(8,13),(13,13)])
            }
            ctx.stroke(path,with:.foreground,style:StrokeStyle(lineWidth:1.8,lineCap:.round,lineJoin:.round))
        }.frame(width:size,height:size).accessibilityHidden(true)
    }
}

private extension Chat {
    var mark:Mark {
        let marks=Bundle.main.object(forInfoDictionaryKey:"LocalMarks") as? [String:String]
        switch marks?[id] {
        case "stack":return .stack
        case "track":return .track
        case "dot":return .dot
        case "job":return .job
        default:return goal=="None" ? .chat:.cube
        }
    }
    var stateLabel:String {
        switch goal {
        case "None":return "No Goal"
        case "Unavailable","Unknown":return "Goal unknown"
        case "Usage limit","Budget limit":return goal
        default:return "Goal "+goal.lowercased()
        }
    }
    var statusDescription:String {
        if attention {return live?.contains("Approval")==true ? "Approval needed" : "Needs input"}
        if isChatGPT,let live {return live}
        if windowOnly {return "Open window"}
        if isChatGPT {return windowOpen ? "Open in ChatGPT" : "Pinned in Braiin"}
        return live ?? (windowOpen ? "Open" : "Pinned")
    }
    @ViewBuilder var goalDot:some View {
        if attention {Circle().fill(Color.orange)}
        else if live=="Running" {Circle().fill(Color.green)}
        else {switch goal {
        case "Active": Circle().strokeBorder(muted,lineWidth:1.5)
        case "Complete": Circle().strokeBorder(Color.green,lineWidth:1.6)
        case "Paused": Circle().fill(Color.orange)
        case "Blocked","Budget limit","Usage limit": Circle().fill(Color.red)
        case "None": EmptyView()
        default: Image(systemName:"questionmark").font(.system(size:10)).foregroundStyle(muted)
        }}
    }
}

// A floating nonactivating panel can miss SwiftUI mouse-enter events.
// Check only the row's visible bounds. No event tap or system-wide monitor.
private final class RowBounds:NSView {
    var updateHover:((Bool)->Void)?
    private var inside=false
    private var timer:Timer?
    override func hitTest(_ point:NSPoint)->NSView? {nil}
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer=nil
        guard window != nil else {return}
        let poll=Timer(timeInterval:0.12,repeats:true){[weak self] _ in
            guard let self,let w=self.window else {return}
            let over=w.isVisible && w.isOnActiveSpace && !self.isHiddenOrHasHiddenAncestor &&
                self.visibleRect.contains(self.convert(w.mouseLocationOutsideOfEventStream,from:nil))
            if over != self.inside {self.inside=over;self.updateHover?(over)}
        }
        poll.tolerance=0.025
        RunLoop.main.add(poll,forMode:.common)
        timer=poll
    }
    deinit {timer?.invalidate()}
}
private struct RowHover:NSViewRepresentable {
    @Binding var hover:Bool
    func makeNSView(context:Context)->RowBounds {RowBounds()}
    func updateNSView(_ view:RowBounds,context:Context){view.updateHover={hover=$0}}
}

private struct ThreadLine:View {
    @ObservedObject var feed:Feed
    let row:Chat
    var selected:Bool{feed.expanded==row.id}
    @State private var hover=false
    @State private var fullGoal=false
    @State private var reading:String?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    private var subtitle:String {
        guard hover else {
            if feed.changed.contains(row.id),!row.attention {
                if row.isChatGPT {return row.live=="Running" ? "ChatGPT · Running · Updated":"ChatGPT · Updated"}
                return row.sourceName+(row.live=="Running" ? " · Running":"")+" · New message"
            }
            if row.live=="Running",let last=row.eventLabel {
                return row.sourceName+" · Running · "+last
            }
            if row.live=="Running" {return row.sourceName+(row.windowOpen ? " · Open · Running":" · Running")}
            if row.attention {return row.sourceName}
            if row.windowOpen {return row.sourceName+" · Open"}
            if row.isChatGPT {return row.sourceName+" · Pinned"}
            return row.sourceName+" · "+(row.live ?? "Activity unknown")
        }
        if let parent=row.parent {return "↳ "+parent.title}
        if row.isChatGPT {return row.windowOpen ? "ChatGPT · Open window" : "ChatGPT · Pinned"}
        return [row.project,row.statusDescription].filter{!$0.isEmpty}.joined(separator:" · ")
    }
    private var rowHeader:some View {
        Button(action:{if row.document || row.menuWindow != nil {feed.open(row)} else {feed.toggle(row)}}){
            HStack(spacing:10) {
                Group {
                    if row.document {Image(systemName:"doc.text").font(.system(size:17)).foregroundStyle(Color.teal)}
                    else if row.parent != nil {Image(systemName:"arrow.triangle.branch").font(.system(size:17)).foregroundStyle(violet)}
                    else {row.mark.glyph(18).foregroundStyle(row.mark.color)}
                }
                    .frame(width:31,height:31).background(row.mark.color.opacity(0.13),in:RoundedRectangle(cornerRadius:10))
                VStack(alignment:.leading,spacing:2){
                    Text(verbatim:row.title).font(.system(size:13,weight:.semibold)).tracking(-0.2)
                        .multilineTextAlignment(.leading).lineLimit(selected ? nil : 3).fixedSize(horizontal:false,vertical:true)
                    HStack(spacing:4){
                        if feed.kept.contains(row.id) {Image(systemName:"pin.fill").font(.system(size:9))}
                        Text(verbatim:subtitle).lineLimit(hover && row.parent != nil ? 2:1).minimumScaleFactor(0.8)
                    }.font(.system(size:11.5)).foregroundStyle(hover ? violet : muted)
                }.frame(maxWidth:.infinity,alignment:.leading)
                if row.attention {
                    Label(row.live?.contains("Approval")==true ? "Approval" : "Needs input",systemImage:"bell.fill").font(.system(size:10.5,weight:.semibold)).foregroundStyle(warning).fixedSize()
                }
                if row.goal != "None" || row.live=="Running" || row.attention {
                    row.goalDot.frame(width:10,height:10).accessibilityHidden(true)
                }
                Image(systemName:row.document || row.menuWindow != nil ? "arrow.up.right":"chevron.right").font(.system(size:9,weight:.medium)).foregroundStyle(muted).rotationEffect(.degrees(selected ? 90:0))
            }.padding(.horizontal,15).padding(.vertical,12).frame(minHeight:59).contentShape(Rectangle())
        }
        .help(row.parent.map{"Linked to "+$0.title} ?? row.title).accessibilityLabel(row.title).accessibilityValue(hover || feed.changed.contains(row.id) ? subtitle : row.sourceName+" · "+(row.windowOpen && !row.isChatGPT ? "Open · ":"")+row.statusDescription).accessibilityIdentifier("thread-"+row.id)
        .background(selected ? selectedFill : hover ? surface : .white)
        .background(RowHover(hover:$hover))
        .onDisappear {hover=false}
    }
    var body:some View {
        VStack(spacing:0) {
            rowHeader
            if selected {details.transition(.opacity.combined(with:.offset(y:-4)))}
        }
        .onChange(of:selected){_,value in if !value {fullGoal=false;reading=nil}}
    }
    private var goalTools:some View {
        VStack(alignment:.leading,spacing:5) {
            if !row.objective.isEmpty {
                Button(action:{fullGoal.toggle();feed.onChange?()}) {
                    Text(verbatim:row.objective).font(.system(size:12))
                        .lineLimit(fullGoal ? nil:2).fixedSize(horizontal:false,vertical:true)
                        .multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
                }.help(fullGoal ? "Collapse Goal":"Show full outcome")
            }
        }.padding(.bottom,row.objective.isEmpty ? 0:8)
    }
    // Desktop saves the question and choices as a message while the form
    // is still live. Show that entry once, as the actionable card.
    private var messages:[SavedStep] {
        let latest=Array(row.steps.prefix(2))
        guard let question=row.question,let first=latest.first,first.speaker=="Codex",
              !question.text.isEmpty else {return latest}
        let full=([question.text]+question.choices).joined(separator:"\n")
        return first.fullText==full || first.fullText==question.text ? Array(latest.dropFirst()):latest
    }
    private var messageBody:some View {
        VStack(alignment:.leading,spacing:10){
            ForEach(Array(messages.enumerated().reversed()),id:\.offset){i,step in
                VStack(alignment:.leading,spacing:3){
                    HStack{
                        Text(step.speaker).foregroundStyle(step.speaker=="You" ? violet:muted)
                        Spacer()
                        if let date=step.date {
                            Text(date,style:.time).foregroundStyle(muted).help(date.formatted())
                        }
                    }.font(.system(size:10.5,weight:.semibold))
                    if step.fullText==step.text {
                        Text(verbatim:step.fullText).font(.system(size:12.5)).fixedSize(horizontal:false,vertical:true)
                            .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                    } else {
                        let expanded=reading==step.fullText
                        Button(action:{reading=expanded ? nil:step.fullText;feed.onChange?()}){
                            Text(verbatim:expanded ? step.fullText:step.text).font(.system(size:12.5))
                              .fixedSize(horizontal:false,vertical:true).multilineTextAlignment(.leading)
                              .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                        }.help(expanded ? "Return to preview":"Read full message").accessibilityIdentifier("message-"+String(i))
                    }
                }
            }
        }.padding(.vertical,4)
    }
    private var context:some View {
        let height:CGFloat=feed.large ? 330:218
        return ViewThatFits(in:.vertical){
            messageBody.fixedSize(horizontal:false,vertical:true)
            ScrollView {messageBody}.defaultScrollAnchor(reading==nil ? .bottom:.top).id(reading).frame(height:height)
        }.frame(maxHeight:height).fixedSize(horizontal:false,vertical:true)
    }
    @State private var revealed=false
    private var details:some View {
        VStack(alignment:.leading,spacing:0){
            HStack {
                if ["active","blocked","paused","complete"].contains(row.rawState) && !row.rawGoal.isEmpty {
                    Button(action:{feed.toggleGoal(row)}) {
                        Image(systemName:row.rawState=="active" ? "pause.fill":"play.fill").frame(width:28,height:28).foregroundStyle(.white).background(row.rawState=="active" ? Color.orange : Color(red:0.06,green:0.62,blue:0.36),in:Circle())
                    }.disabled(feed.saving).foregroundStyle(violet)
                     .accessibilityLabel(row.rawState=="active" ? "Pause Goal":"Resume Goal")
                     .help(row.rawState=="active" ? "Pause Goal":"Resume Goal")
                }
                if ["paused","blocked","complete"].contains(row.rawState) && !row.rawGoal.isEmpty {
                    Button(action:{feed.removeGoal(row)}) {
                        Image(systemName:"xmark").font(.system(size:12,weight:.bold)).frame(width:28,height:28).foregroundStyle(.red).background(Color.red.opacity(0.11),in:Circle())
                    }.disabled(feed.saving).foregroundStyle(muted)
                     .accessibilityLabel("Remove Goal").help("Remove this Goal from Codex")
                }
                Text(feed.saving ? "Saving…" : row.goal=="None" ? row.statusDescription : row.stateLabel).foregroundStyle(muted).lineLimit(2).fixedSize(horizontal:false,vertical:true)
                Spacer()
                if !row.isChatGPT && !row.activityOnly && !["Unknown","Unavailable"].contains(row.goal) {
                    Button(row.goal=="None" ? "Add Goal":"Edit Goal"){feed.edit(row)}
                        .disabled(feed.saving).foregroundStyle(violet)
                }
                if !row.windowOnly { Button(action:{feed.pin(row)}) {
                    Label(feed.kept.contains(row.id) ? "Unpin" : "Pin chat",systemImage:feed.kept.contains(row.id) ? "pin.fill":"pin")
                }.foregroundStyle(violet) }
            }.font(.system(size:11,weight:.medium)).padding(.bottom,7)
            if let parent=row.parent {
                Button(action:{feed.open(Chat(id:parent.id,title:parent.title,project:""))}){
                    Label(parent.title,systemImage:"arrow.turn.up.left").multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                }.foregroundStyle(violet).padding(.vertical,7).accessibilityIdentifier("openParent")
            }
            if !row.isChatGPT {goalTools}
            if row.isChatGPT && feed.changed.contains(row.id) {
                Text("Chat updated · Waiting for the window preview").font(.caption).foregroundStyle(muted)
            }
            if !messages.isEmpty || (!row.isChatGPT && row.question==nil) {
                Text(row.isChatGPT ? "Messages in window":"Saved messages").foregroundStyle(muted).font(.system(size:10)).padding(.bottom,3)
                if messages.isEmpty {Text(row.historyRead ? "No saved messages" : feed.busy ? "Reading…" : "Messages unavailable").foregroundStyle(muted)}
                if !messages.isEmpty {context}
            }
            if row.attention && row.prompt?.isEmpty==false {
                VStack(alignment:.leading,spacing:7){
                    if let prompt=row.prompt,!prompt.isEmpty {
                        Text(verbatim:prompt).font(.system(size:13,weight:.medium)).fixedSize(horizontal:false,vertical:true)
                    }
                    if let q=row.question,q.key != nil,!q.choices.isEmpty {
                        Text("Choose an answer").font(.caption).foregroundStyle(muted)
                        ForEach(q.choices,id:\.self){option in
                            Button(action:{feed.respond(row,option,choice:true)}){
                                HStack {Text(verbatim:option).multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true);Spacer();Image(systemName:"arrow.up.circle.fill")}
                                .padding(9).foregroundStyle(violet).background(Color.white,in:RoundedRectangle(cornerRadius:9))
                            }.disabled(feed.sending || feed.saving)
                        }
                    }
                }.padding(10).background(Color.orange.opacity(0.09),in:RoundedRectangle(cornerRadius:12))
            } else if !row.attention && !row.windowOnly && row.parent==nil &&
                        (row.desktopWindow != nil || row.ownerReady || feed.replies[row.id]?.isEmpty==false) {
                let ready=row.isChatGPT ? row.desktopWindow != nil :
                    (row.live=="Running" && row.turn=="inProgress" && !row.turnID.isEmpty && (row.desktopWindow != nil || row.ownerReady))
                let draft=Binding<String>(get:{feed.replies[row.id] ?? ""},set:{feed.replies[row.id]=$0;feed.onChange?()})
                if ready || !draft.wrappedValue.isEmpty {
                    HStack(alignment:.bottom,spacing:6){
                        ReplyEditor(text:draft,placeholder:(row.isChatGPT ? "Message ":"Steer ")+String(row.title.prefix(27))){
                            if ready {feed.respond(row,draft.wrappedValue,choice:false)}
                        }.frame(maxWidth:.infinity).frame(height:CGFloat(min(5,max(1,draft.wrappedValue.count/31+draft.wrappedValue.components(separatedBy:"\n").count)))*17+8)
                        Button(action:{feed.respond(row,draft.wrappedValue,choice:false)}){
                            Image(systemName:"arrow.up.circle.fill").font(.system(size:23)).foregroundStyle(violet)
                        }.accessibilityLabel((row.isChatGPT ? "Send to ":"Steer ")+row.title)
                        .disabled(!ready || feed.sending || feed.saving || draft.wrappedValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        .opacity(draft.wrappedValue.isEmpty ? 0.42:1)
                        .help((row.isChatGPT ? "Send to ":"Steer ")+row.title)
                    }.padding(8).background(surface,in:RoundedRectangle(cornerRadius:12)).padding(.top,7)
                }
                if !ready && !draft.wrappedValue.isEmpty {
                    Text(row.desktopWindow==nil ? "Open the chat to reconnect." : "Steer is available while Codex is working.").foregroundStyle(muted)
                }
            }
            HStack(spacing:6) {
                if row.windowOpen && !row.windowOnly { Button(action:{feed.closeChat(row)}) {
                    HStack(spacing:5){Image(systemName:"xmark");Text("Close")}.frame(maxWidth:.infinity).frame(height:35).background(surface,in:RoundedRectangle(cornerRadius:10))
                }.disabled(row.attention || feed.closing || feed.sending || feed.saving).accessibilityIdentifier("close-"+row.id).help(row.parent == nil ? "Close chat window" : "Close side tab") }
                Button(action:{feed.open(row)}) {
                    HStack(spacing:5){Text(row.live?.contains("Approval")==true ? "Review in Codex" : row.attention ? "Reply in Codex":row.document ? "Show document" : row.isChatGPT ? "Show window" : "Open chat");Image(systemName:"arrow.up.right")}.frame(maxWidth:.infinity).frame(height:35)
                        .foregroundStyle(.white).background(ink,in:RoundedRectangle(cornerRadius:10))
                }
            }.font(.system(size:12,weight:.medium)).padding(.top,12)
        }.padding(.horizontal,15).padding(.top,12).padding(.bottom,15)
        .opacity(revealed || reduceMotion ? 1 : 0).offset(y:revealed || reduceMotion ? 0 : -4)
        .onAppear{withAnimation(reduceMotion ? nil:.easeOut(duration:0.20)){revealed=true}}
        .onDisappear{revealed=false}
    }
}

struct PanelView:View {
    @ObservedObject var feed:Feed
    let limit:CGFloat
    private var header:some View {
        HStack(spacing:7){
            HStack(spacing:0){
                if let logo {Image(nsImage:logo).resizable().interpolation(.high).frame(width:83,height:37)}
                else {Text("Braiin").font(.headline)}
                Text("LAB "+String(feed.appName.split(separator:" ").last ?? "")).font(.system(size:9,weight:.bold)).foregroundStyle(violet).padding(4).background(violet.opacity(0.09),in:Capsule())
                Spacer(minLength:4)
            }.frame(height:37).overlay(DragArea())
            if !feed.folded {
                PanelControl(symbol:feed.large ? "arrow.down.right.and.arrow.up.left":"arrow.up.left.and.arrow.down.right",
                    label:feed.large ? "Compact size":"Larger size",identifier:"resizePanel",
                    action:{feed.setLarge(!feed.large)}).frame(width:26,height:30)
                PanelControl(symbol:"minus",label:"Minimize",identifier:"minimizePanel",
                    action:{feed.setFolded(true)}).frame(width:26,height:30)
                HStack(spacing:5){Mark.stack.glyph(14);Text("\(feed.shown.count) "+"watched")}
                    .font(.system(size:11,weight:.medium)).fixedSize().padding(.leading,6)
                Menu {
                    Button("Reload"){feed.reload()}
                    if let version=feed.availableVersion {
                        Link("View Braiin "+version+" on GitHub",destination:URL(string:"https://github.com/fruscai/braiin-lab/releases")!)
                    }
                    Button("Check for Updates"){feed.checkForUpdates()}.disabled(feed.checkingUpdate)
                    Button("Quit Braiin Lab"){NSApp.terminate(nil)}
                } label:{Image(systemName:"ellipsis").frame(width:22,height:28)}
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Braiin Lab menu")
            } else {
                if feed.shown.contains(where:{$0.attention}) {Image(systemName:"bell.fill").foregroundStyle(warning)} else {Text(String(feed.shown.count)).fixedSize()}
                PanelControl(symbol:"chevron.down",label:"Expand",identifier:"restorePanel",
                    action:{feed.setFolded(false);feed.refresh()}).frame(width:26,height:30)
            }
        }.foregroundStyle(muted).padding(.horizontal,17).padding(.vertical,12)
    }
    private var accessSetup:some View {
        VStack(alignment:.leading,spacing:7) {
            Label("Show all open windows",systemImage:"macwindow.on.rectangle")
                .font(.system(size:13,weight:.semibold))
            Text("To see open chats and documents, switch on "+feed.appName+" in Accessibility. Braiin will connect automatically.")
                .fixedSize(horizontal:false,vertical:true)
            Button(action:{feed.openAccessibility()}) {
                Text("Open Accessibility Settings").fontWeight(.semibold)
                    .frame(maxWidth:.infinity,minHeight:32).foregroundStyle(.white)
                    .background(violet,in:RoundedRectangle(cornerRadius:9))
                    .contentShape(Rectangle())
            }.accessibilityIdentifier("openAccessibility")
            HStack(spacing:4) {
                Text("Not listed? Drag this into Settings")
                Label(feed.appName,systemImage:"app.dashed").fontWeight(.medium)
                    .foregroundStyle(violet).lineLimit(1).fixedSize()
                    .onDrag {NSItemProvider(object:Bundle.main.bundleURL as NSURL)}
                    .accessibilityLabel("Drag "+feed.appName+" into Accessibility")
            }.font(.system(size:10.5)).foregroundStyle(muted)
            Button("Show app in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }.foregroundStyle(violet).accessibilityIdentifier("revealCurrentApp")
        }.font(.system(size:12)).padding(12).frame(maxWidth:.infinity,alignment:.leading)
         .background(surface,in:RoundedRectangle(cornerRadius:12))
         .padding(.horizontal,12).padding(.vertical,8)
    }
    private var list:some View {
        let snapshot=feed.visible
        return VStack(spacing:0){
            if feed.needsAccess {accessSetup}
            if !feed.connectionHelp.isEmpty {
                Text(feed.connectionHelp).multilineTextAlignment(.leading)
                    .foregroundStyle(muted).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(12)
            }
            ForEach(Chat.headings.indices.filter{section in
                feed.needsAccess ? feed.shown.contains(where:{$0.section==section}) :
                    (section != 2 || feed.shown.contains(where:{$0.document}))
            },id:\.self){section in
                HStack {
                    Text(Chat.headings[section])
                    Spacer()
                    if !snapshot.contains(where:{$0.section==section}) {
                        Text(feed.shown.contains(where:{$0.section==section}) ? "Show more" : "—")
                    }
                }.font(.system(size:10,weight:.medium)).foregroundStyle(muted)
                    .padding(.horizontal,15).padding(.vertical,5)
                ForEach(snapshot.filter{$0.section==section}){row in
                    ThreadLine(feed:feed,row:row).disabled(feed.windowScanFailed && !row.activityOnly)
                    hairline
                }
            }
            if feed.shown.isEmpty && feed.connectionHelp.isEmpty {
                Text(feed.note.hasPrefix("Checked") ? (feed.needsAccess ? "No running chats. Use + to pin a chat." : "Open a chat or use + to pin one.") : feed.note)
                    .multilineTextAlignment(.center).foregroundStyle(muted).padding(12)
            }
        }
    }
    private var pinChooser:some View {
        let hidden=Set(feed.hidden.map{$0.id})
        let choices=feed.recent.filter{!feed.kept.contains($0.id) || hidden.contains($0.id)}
        let counts=Dictionary(grouping:choices,by:{$0.title})
        return Menu {
            Text("Recent Codex and open ChatGPT chats")
            if choices.isEmpty {Text("No other recent chats")}
            ForEach(choices) { chat in
                let suffix=(counts[chat.title]?.count ?? 0)>1 ? " · "+String(chat.id.prefix(8)) : ""
                Button(action:{feed.addPin(chat)}) {
                    Text(verbatim:(hidden.contains(chat.id) ? "Restore & pin · " : "")+chat.title+suffix)
                }
            }
        } label:{Image(systemName:"plus").frame(width:17,height:20).foregroundStyle(muted)}
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Pin recent chat").help("Pin a recent Codex or open ChatGPT chat")
    }
    private var footer:some View {
        HStack(spacing:6){
            Button(action:{feed.reload()}) {
                Label("Reload",systemImage:"arrow.clockwise")
                    .frame(minHeight:28).contentShape(Rectangle())
            }.fixedSize().foregroundStyle(violet).accessibilityIdentifier("reloadPanel")
             .help("Check access and refresh chats")
            Spacer(minLength:1)
            if feed.shown.count>5 {
                Button(feed.more ? "Less" : "Show more (\(feed.shown.count-5))"){
                    feed.more.toggle()
                    if !feed.more && !feed.visible.contains(where:{$0.id==feed.expanded}) {feed.expanded=nil}
                    feed.onChange?()
                }.foregroundStyle(violet)
            }
            pinChooser
            if !feed.hidden.isEmpty {
                Button(action:{feed.undo()}){Image(systemName:"arrow.uturn.backward").frame(width:17,height:20)}
                    .accessibilityLabel("Undo").help("Restore last dismissal")
            }
            Spacer(minLength:1)
            if !feed.reloadFeedback.isEmpty {
                Text(feed.reloadFeedback).foregroundStyle(violet).layoutPriority(1)
            }
            else if !feed.updateNotice.isEmpty {Text(feed.updateNotice).foregroundStyle(violet).layoutPriority(1)}
            else if feed.note.hasPrefix("Checked") {Text(feed.note).monospacedDigit()}
            else {Text(feed.note)}
        }.lineLimit(1).foregroundStyle(muted).padding(.horizontal,15).frame(height:36).help(feed.note)
    }
    var body:some View {
        let waiting=feed.shown.first(where:{$0.attention})
        let available=max(115,limit-101-(waiting == nil ? 0:64)-(feed.error.isEmpty ? 0:55))
        VStack(spacing:0){
            header
            if let row=waiting,!feed.folded,feed.expanded != row.id {
                Button(action:{feed.expanded=row.id;feed.onChange?();feed.refresh()}){
                    HStack{
                        Image(systemName:"bell.fill")
                        VStack(alignment:.leading){Text(verbatim:row.title).lineLimit(2);if let prompt=row.prompt {Text(verbatim:prompt).lineLimit(2)}}.multilineTextAlignment(.leading)
                        Spacer()
                        Text(row.live?.contains("Approval")==true ? "Approval" : "Needs input").fontWeight(.semibold)
                        Image(systemName:"chevron.down")
                    }.padding(10).background(Color.orange.opacity(0.14),in:RoundedRectangle(cornerRadius:12))
                }.help(row.title+" · "+row.statusDescription).padding(.horizontal,8).padding(.bottom,5)
            }
            if !feed.folded {
                hairline
                ViewThatFits(in:.vertical) {
                    list.fixedSize(horizontal:false,vertical:true)
                    ScrollViewReader {proxy in
                        ScrollView {list}
                            .onAppear{if let id=feed.expanded{DispatchQueue.main.async{proxy.scrollTo(id,anchor:.top)}}}
                            .onChange(of:feed.expanded){_,id in if let id{proxy.scrollTo(id,anchor:.top)}}
                    }.frame(height:available)
                }.frame(maxHeight:available).fixedSize(horizontal:false,vertical:true)
                if !feed.error.isEmpty {Button(feed.error){feed.error="";feed.onChange?()}.foregroundStyle(.red).padding(.horizontal,12).help("Dismiss")}
                footer
            }
        }.font(.system(size:11)).foregroundStyle(ink).buttonStyle(.plain)
        .frame(width:feed.panelWidth)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius:21,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:21,style:.continuous).strokeBorder(edge,lineWidth:1).allowsHitTesting(false))
        .environment(\.colorScheme,.light)
    }
}

private final class Hint:NSTextField {override func hitTest(_ point:NSPoint)->NSView? {nil}}
private final class MessageView:NSTextView{
    var send:(()->Void)?
    override func keyDown(with event:NSEvent) {
        if [36,76].contains(event.keyCode),!hasMarkedText() {
            if event.modifierFlags.contains(.shift){insertNewline(nil)}
            else if !event.isARepeat {send?()}
            return
        }
        super.keyDown(with:event)
    }
}

private struct ReplyEditor:NSViewRepresentable {
    @Binding var text:String
    let placeholder:String
    let send:()->Void
    final class Coordinator:NSObject,NSTextViewDelegate {
        var source:ReplyEditor
        let hint=Hint(labelWithString:"")
        init(_ source:ReplyEditor){self.source=source}
        func textDidChange(_ n:Notification){
            guard let view=n.object as? MessageView else{return}
            hint.isHidden = !view.string.isEmpty
            source.text=view.string
        }
    }
    func makeCoordinator()->Coordinator{Coordinator(self)}
    func makeNSView(context:Context)->NSScrollView{
        let scroll=NSScrollView()
        scroll.drawsBackground=false;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        let editor=MessageView(frame:NSRect(x:0,y:0,width:180,height:26))
        editor.isRichText=false;editor.drawsBackground=false;editor.allowsUndo=true
        editor.isVerticallyResizable=true;editor.isHorizontallyResizable=false
        editor.autoresizingMask=[.width];editor.textContainer?.widthTracksTextView=true
        editor.font = .systemFont(ofSize:13);editor.textContainerInset=NSSize(width:0,height:4)
        editor.delegate=context.coordinator
        let hint=context.coordinator.hint
        hint.stringValue=placeholder;hint.font=editor.font;hint.textColor = .placeholderTextColor
        hint.sizeToFit();hint.setFrameOrigin(NSPoint(x:4,y:4));editor.addSubview(hint)
        editor.setAccessibilityLabel(placeholder)
        scroll.documentView=editor
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context){
        guard let editor=scroll.documentView as? MessageView else{return}
        context.coordinator.source=self
        editor.send=send
        if editor.string != text && !editor.hasMarkedText(){editor.string=text}
        context.coordinator.hint.isHidden = !text.isEmpty
    }
}
