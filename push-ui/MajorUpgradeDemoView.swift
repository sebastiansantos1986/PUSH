// PUSH — Developer: Sebastian Santos
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
import SwiftUI
import AppKit
import Combine

struct MajorUpgradeDemoView:View {
    @State private var simulation:MajorUpgradeSimulation
    @State private var lastTick=Date()
    let presentation:PopupPresentation
    @State private var controlsExpanded=false
    let embedded:Bool
    let logoData:Data?
    let onHide:()->Void
    let onReady:()->Void
    private let tick=Timer.publish(every:0.2,on:.main,in:.common).autoconnect()
    init(options:MajorUpgradeDemoOptions = .sample,embedded:Bool=false,presentation:PopupPresentation=PopupPresentation(),logoData:Data?=nil,onHide:@escaping ()->Void={},onReady:@escaping ()->Void={}) {
        _simulation=State(initialValue:MajorUpgradeSimulation(options:options));self.embedded=embedded;self.presentation=presentation;self.logoData=logoData;self.onHide=onHide;self.onReady=onReady
    }
    private var active:Bool {simulation.isWorking}
    private var title:String {
        switch simulation.phase {case .offer:return "Try the next macOS";case .downloading:return "Downloading macOS";case .preparing:return "Preparing your upgrade";case .restartReady:return "Ready to restart";case .finished:return "Demo complete";case .declined:return "Maybe another time";case .failed:return "Let’s try that again"}
    }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Group {if let logoData,let image=NSImage(data:logoData){Image(nsImage:image).resizable().scaledToFit()}else{IconTile(symbol:"arrow.up",tone:.blue,size:34)}}.frame(width:34,height:34).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:2){Text("PUSH").font(.system(size:14,weight:.semibold));Text("by Sebastian Santos").font(.caption2).pushSecondary()}
                Spacer();Chip(text:"Optional major upgrade",symbol:"sparkles",tone:.violet)
            }.padding(.horizontal,PushMetrics.padding).padding(.vertical,18)
            Divider()
            VStack(spacing:20) {
                Chip(text:"DEBUG · SIMULATION ONLY",symbol:"testtube.2",tone:.blue)
                Group {
                    if simulation.phase == .offer {hero.frame(height:105)}
                    else if simulation.phase == .restartReady || simulation.phase == .finished {IconTile(symbol:simulation.phase == .finished ? "checkmark":"arrow.clockwise",tone:.green,size:72)}
                    else if simulation.phase == .failed {IconTile(symbol:"wifi.exclamationmark",tone:.amber,size:72)}
                }
                Text(title).font(.system(size:24,weight:.semibold)).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                PopupGreetingBanner(presentation:presentation)
                content
                if simulation.phase == .offer || simulation.phase == .declined {versionComparison}
                buttons
                Text(simulation.message).font(.caption).pushSecondary().multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
            }.padding(PushMetrics.padding)
            Divider()
            DisclosureGroup("Debug controls",isExpanded:$controlsExpanded){debugControls}.padding(.horizontal,20).padding(.vertical,14).background(Color.blue.opacity(0.035))
        }.frame(maxWidth:.infinity).background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius:PushMetrics.panelRadius,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:PushMetrics.panelRadius,style:.continuous).strokeBorder(Color.primary.opacity(0.12),lineWidth:1))
        .onReceive(tick){now in let elapsed=now.timeIntervalSince(lastTick);lastTick=now;simulation.advance(seconds:elapsed)}
        .onChange(of:simulation.phase){_,phase in if phase == .restartReady {onReady()}}
    }
    private var hero:some View {
        ZStack {
            RoundedRectangle(cornerRadius:16).fill(LinearGradient(colors:[.cyan.opacity(0.2),.indigo.opacity(0.25),.purple.opacity(0.12)],startPoint:.topLeading,endPoint:.bottomTrailing))
            Image(systemName:"mountain.2.fill").font(.system(size:82)).foregroundStyle(LinearGradient(colors:[.cyan,.blue,.purple],startPoint:.leading,endPoint:.trailing))
        }
    }
    @ViewBuilder private var content:some View {
        switch simulation.phase {
        case .offer:
            Text("Your IT team is inviting you to test the next major version of macOS.").font(.body).pushSecondary().multilineTextAlignment(.center)
            VStack(alignment:.leading,spacing:12){Label("Your files and apps stay in place",systemImage:"folder");Label("A restart is required to finish",systemImage:"restart")}.font(.callout).frame(maxWidth:.infinity,alignment:.leading)
        case .downloading,.preparing:
            Text(simulation.phase == .downloading ? "You can keep working while the example download finishes.":"Checking and preparing the example upgrade. Nothing is being installed.").pushSecondary().multilineTextAlignment(.center)
            Text("\(Int(simulation.progress*100))%").font(.system(size:40,weight:.semibold,design:.rounded)).monospacedDigit()
            PushProgressBar(value:simulation.progress,animationDuration:0.2)
            Text("SIMULATED PROGRESS · No network transfer or installer activity").font(.caption2).pushSecondary()
            StepList(steps:[.init(title:"Downloading",state:simulation.phase == .preparing ? .done:.now),.init(title:"Preparing",state:simulation.phase == .preparing ? .now:.todo),.init(title:"Restart when ready",state:.todo)]).frame(maxWidth:.infinity,alignment:.leading)
        case .restartReady:
            Text("Save your work. In a live upgrade, a restart would finish installation.").pushSecondary().multilineTextAlignment(.center)
            Callout(tone:.green){StepList(steps:[.init(title:"Example download complete",state:.done),.init(title:"Example preparation complete",state:.done)])}
        case .finished:
            Text("You completed the example flow. No download, installation or restart happened.").pushSecondary().multilineTextAlignment(.center)
        case .declined:
            Text("The optional offer was declined in this session only. No deferral was saved.").pushSecondary().multilineTextAlignment(.center)
        case .failed:
            Text("Example failure. A real workflow would explain the blocker and recheck readiness before retrying. This demo cannot request a password or bypass authorization.").pushSecondary().multilineTextAlignment(.center)
        }
    }
    private var versionComparison:some View {
        HStack {VStack(alignment:.leading,spacing:4){Text("CURRENT · EXAMPLE").font(.caption2).pushSecondary();Text("macOS "+simulation.options.current).font(.headline)};Spacer();Image(systemName:"arrow.right").pushSecondary();Spacer();VStack(alignment:.leading,spacing:4){Text("AVAILABLE · EXAMPLE").font(.caption2).pushSecondary();Text("macOS "+simulation.options.target).font(.headline).foregroundStyle(PushPalette.primaryBlue)}}.padding(18).background(Color.primary.opacity(0.05)).clipShape(RoundedRectangle(cornerRadius:14,style:.continuous))
    }
    @ViewBuilder private var buttons:some View {
        switch simulation.phase {
        case .offer:
            HStack(spacing:10) {Button("Not now"){simulation.notNow()}.buttonStyle(SecondaryButtonStyle(fullWidth:true));Button("Update"){lastTick=Date();simulation.chooseUpdate()}.buttonStyle(PrimaryButtonStyle(fullWidth:true))}
        case .downloading,.preparing:
            Button(embedded ? "Keep working (simulated)":"Keep working"){simulation.keepWorking();if !embedded {onHide()}}.buttonStyle(SecondaryButtonStyle())
            if !embedded {Text("Reopen this example from the temporary PUSH Demo menu.").font(.caption2).pushSecondary()}
        case .restartReady:
            HStack(spacing:10) {Button("Later"){simulation.restartLater();if !embedded {onHide()}}.buttonStyle(SecondaryButtonStyle(fullWidth:true));Button("Restart now"){simulation.restartNow()}.buttonStyle(PrimaryButtonStyle(fullWidth:true))}
        case .failed:
            Button("Retry demo"){simulation.reset();lastTick=Date();simulation.chooseUpdate()}.buttonStyle(PrimaryButtonStyle())
        case .finished,.declined:
            Button("Replay demo"){simulation.reset()}.buttonStyle(PrimaryButtonStyle())
        }
    }
    private var debugControls:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {Button("Reset demo"){simulation.reset()};Button("Skip stage"){simulation.skipStage()}.disabled(!active);Button(simulation.paused ? "Resume":"Pause"){simulation.togglePause()}.disabled(!active)}.font(.caption)
            Menu("Simulate a problem") {Button("Network unavailable"){simulation.fail("The network is unavailable.")};Button("Not enough disk space"){simulation.fail("There is not enough free disk space.")};Button("IT authorization missing"){simulation.fail("Unattended authorization is missing; IT must configure it.")}}.disabled(!active).font(.caption)
            Text("Example versions and progress. No live checks, saved policy changes or system actions.").font(.caption2).pushSecondary()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
