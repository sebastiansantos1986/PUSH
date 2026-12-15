// PUSH — Developer: Sebastian Santos
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
import SwiftUI
import AppKit
import Combine

struct UpdateRecoveryView:View {
    @EnvironmentObject var ctx:UIContext
    @State private var now=Date()
    @State private var returned=false
    private let tick=Timer.publish(every:1,on:.main,in:.common).autoconnect()
    private var notice:RecoveryNotice {ctx.recoveryNotice}
    private var remaining:Int {notice.remaining(at:now)}
    private var clock:String {String(format:"%02d:%02d",remaining/60,remaining%60)}
    var body:some View {
        PushPanel(width:ctx.panelWidth,surface:ctx.panelSurface,showTrafficLights:true,accessibilityName:PushBrand.appName(ctx.config)) {
            PanelHeader(config:ctx.config,title:"The update could not be completed",symbol:"exclamationmark.triangle.fill",tone:.amber)
            ChipRow {
                Chip(text:"Update attempt needs attention",symbol:"exclamationmark.circle.fill",tone:.amber)
            }
            Text(notice.reason).font(.system(size:14)).pushWrap()
            HStack {
                Text("Required macOS").font(.system(size:12,weight:.medium)).pushSecondary()
                Spacer()
                Text(notice.target).font(.system(size:13,weight:.semibold))
            }.accessibilityElement(children:.combine)
            Text(notice.explanation).font(.system(size:13)).pushSecondary().pushWrap()
            if notice.automatic,notice.retryAt != nil {
                VStack(spacing:6) {
                    Text("Next guarded attempt in").font(.system(size:12,weight:.medium)).pushSecondary()
                    Text(clock).font(.system(size:38,weight:.semibold,design:.rounded)).monospacedDigit()
                    Text("Closing this notice does not restart the clock.").font(.system(size:12)).pushSecondary()
                }.frame(maxWidth:.infinity).padding(16).background(RoundedRectangle(cornerRadius:14,style:.continuous).fill(Color.primary.opacity(0.06)))
                .accessibilityElement(children:.combine)
            } else {
                Label("IT action or an explicit retry may be needed. No automatic countdown bypasses this condition.",systemImage:"person.crop.circle.badge.exclamationmark")
                    .font(.system(size:12)).pushSecondary().pushWrap()
            }
            ITContactStrip(config:ctx.config)
            ButtonBar {
                Button("Close") {ctx.exit(.dismiss)}.buttonStyle(SecondaryButtonStyle())
            } trailing: {
                Button("Update now") {ctx.exit(.install)}.buttonStyle(PrimaryButtonStyle(color:ctx.config.pushPrimary)).keyboardShortcut(.return)
            }
        }
        .onReceive(tick){date in
            now=date
            guard !returned,notice.automatic,notice.countdownDue(at:now) else{return}
            returned=true;ctx.exit(.automaticRetry,automatic:true)
        }
    }
}
