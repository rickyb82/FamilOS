import SwiftUI
import Charts
import MapKit
import UIKit
import Speech
import AVFoundation

private struct DismissibleKeyboard:ViewModifier {
    func body(content:Content)->some View{
        content.scrollDismissesKeyboard(.interactively).submitLabel(.done)
            .background(OutsideKeyboardDismissal().allowsHitTesting(false))
            .onSubmit{dismiss()}
            .toolbar{ToolbarItemGroup(placement:.keyboard){Spacer();Button("Fine"){dismiss()}.accessibilityIdentifier("homepulse-keyboard-done")}}
    }
    private func dismiss(){UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)}
}
extension View{func dismissibleKeyboard()->some View{modifier(DismissibleKeyboard())}}

/// Observe outside taps without consuming a control's normal touch or a scroll.
private struct OutsideKeyboardDismissal:UIViewRepresentable {
    final class Host:UIView {
        var windowChanged:((UIWindow?)->Void)?
        override func didMoveToWindow(){super.didMoveToWindow();windowChanged?(window)}
    }
    final class Coordinator:NSObject,UIGestureRecognizerDelegate {
        private weak var window:UIWindow?
        private lazy var tap:UITapGestureRecognizer={
            let value=UITapGestureRecognizer(target:self,action:#selector(dismiss))
            value.cancelsTouchesInView=false;value.delaysTouchesBegan=false;value.delaysTouchesEnded=false
            value.delegate=self;return value
        }()
        func attach(to next:UIWindow?){
            guard window !== next else{return}
            window?.removeGestureRecognizer(tap);window=next;next?.addGestureRecognizer(tap)
        }
        @objc private func dismiss(){window?.endEditing(false)}
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch)->Bool{
            var view=touch.view
            while let current=view{
                // Tapping any text editor should focus it and keep its keyboard.
                if current is UITextInput{return false}
                view=current.superview
            }
            return true
        }
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith otherGestureRecognizer:UIGestureRecognizer)->Bool{true}
    }
    func makeCoordinator()->Coordinator{Coordinator()}
    func makeUIView(context:Context)->Host{
        let view=Host();view.isUserInteractionEnabled=false
        view.windowChanged={[weak coordinator=context.coordinator] window in coordinator?.attach(to:window)}
        return view
    }
    func updateUIView(_ view:Host,context:Context){context.coordinator.attach(to:view.window)}
    static func dismantleUIView(_ view:Host,coordinator:Coordinator){view.windowChanged=nil;coordinator.attach(to:nil)}
}

struct RootView:View {
    @EnvironmentObject var model:AppModel
    @Environment(\.scenePhase) var scene
    var body:some View{
        TabView{
            HomeView().tabItem{Label("Home",systemImage:"heart.fill")}
            WorkoutView().tabItem{Label("Allenamento",systemImage:"figure.strengthtraining.traditional")}
            SleepView().tabItem{Label("Sonno",systemImage:"bed.double.fill")}
            DiaryHubView().tabItem{Label("Diario",systemImage:"chart.xyaxis.line")}
            SettingsView().tabItem{Label("Impostazioni",systemImage:"slider.horizontal.3")}
        }.tint(.teal).preferredColorScheme(.dark)
        #if DEBUG
        .overlay(alignment:.top){VStack{
            if model.archiveTestStall{Text("Archivio di prova occupato").font(.caption2).accessibilityIdentifier("archive-stall-active")}
            if model.diagnosticTestStall{Text("Scrittura diagnostica di prova occupata").font(.caption2).accessibilityIdentifier("diagnostic-stall-active")}
        }.allowsHitTesting(false)}
        #endif
        .onOpenURL{url in Task{await model.openPairingURL(url)}}
        .task{model.setForeground(scene == .active);await model.refresh();await model.requestBatteryNotifications()}
        .onChange(of:scene){_,value in model.setForeground(value == .active);if value == .active{Task{await model.refresh()}}}
        .alert("Home Pulse",isPresented:Binding(get:{model.message != nil},set:{if !$0{model.message=nil}})){Button("OK"){model.message=nil}}message:{Text(model.message ?? "")}
    }
}
struct Card<Content:View>:View{
    let title:String;@ViewBuilder var content:()->Content
    var body:some View{VStack(alignment:.leading,spacing:14){Text(title).font(.headline).foregroundStyle(.secondary);content()}.padding(20).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:24))}
}
struct HomeView:View {
    @EnvironmentObject var model:AppModel
    var body:some View{NavigationStack{ScrollView{VStack(spacing:18){
        HStack{VStack(alignment:.leading){Text("Il tuo corpo, qui").font(.largeTitle.bold());Text(model.ownerName.map{"Ciao, \($0)"} ?? "Benvenuto in Home Pulse").foregroundStyle(.secondary)};Spacer();Image(systemName:"waveform.path.ecg").font(.largeTitle).foregroundStyle(.teal)}
        RingBatteryCard()
        SelectedCardioCard(ring:model.ring,recorded:model.recorded)
        DailyEnergyCard()
        HStack(alignment:.top,spacing:12){
            LatestMetricCard(title:"Temperatura anello",point:latest("temperature"),unit:"°C",digits:1)
            LatestMetricCard(title:"SpO₂ · ultima misura",point:latest("spo2"),unit:"%",digits:0)
        }
        LatestMetricCard(title:"Respiro · ultima misura",point:latest("respiratory_rate"),unit:"resp/min",digits:1)
        HStack(alignment:.top,spacing:12){
            LatestMetricCard(title:"Ultimo movimento",point:latest("motion"),unit:"s / record",digits:1)
            Steps24hCard(summary:model.serverData["steps_24h"])
        }
        if let active=model.current{Card(title:"Sessione in corso"){Text(active.activityName).font(.title3.bold());TimelineView(.periodic(from:.now,by:1)){context in Text(active.elapsed(at:context.date).durationText).monospacedDigit()};if active.provisional{Text(GymDetection.prompt).font(.subheadline).foregroundStyle(.teal)}}}
        SyncCard(progress:model.transfer)
    }.padding()}.navigationTitle("Home Pulse").navigationBarTitleDisplayMode(.inline).background(Color.black)}}
    private func latest(_ metric:String)->ChartPoint?{
        LatestMetricReading.select(metric,bootstrap:model.serverData,points:model.serverPoints(metric=="steps" ? "step_increments":metric))
    }
}
struct Steps24hCard:View{
    let summary:JSONValue
    var body:some View{Card(title:"Passi · ultime 24 ore"){
        if let value=summary["value"].number{
            HStack(alignment:.firstTextBaseline,spacing:5){
                Text(value,format:.number.precision(.fractionLength(0))).font(.title2.bold()).monospacedDigit()
                Text("passi").font(.caption).foregroundStyle(.secondary)
            }.accessibilityElement(children:.combine)
            Text("Totale sincronizzato nelle ultime 24 ore").font(.caption).foregroundStyle(.secondary)
            if let end=summary["window_end"].number{Text("Fino al \(romeDate(Date(timeIntervalSince1970:end),pattern:"d MMM · HH:mm"))").font(.caption).foregroundStyle(.secondary)}
        }else{Text("—").font(.largeTitle);Text("Nessun dato sincronizzato nelle ultime 24 ore").font(.caption).foregroundStyle(.secondary)}
    }}
}
struct LatestMetricCard:View{
    let title:String;let point:ChartPoint?;let unit:String;var digits:Int=1
    var body:some View{Card(title:title){
        if let point{
            HStack(alignment:.firstTextBaseline,spacing:5){
                Text(point.value,format:.number.precision(.fractionLength(0...digits))).font(.title2.bold()).monospacedDigit()
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }.accessibilityElement(children:.combine)
            Text("Misurata il \(romeDate(point.date,pattern:"d MMM yyyy · HH:mm:ss"))").font(.caption).foregroundStyle(.secondary)
        }else{Text("—").font(.largeTitle);Text("In attesa di campioni elaborati").font(.caption).foregroundStyle(.secondary)}
    }}
}
struct DailyEnergyCard:View{
    @EnvironmentObject var model:AppModel
    func number(_ value:JSONValue)->String{value.number.map{String(Int($0.rounded()))} ?? "—"}
    var body:some View{let energy=model.serverData["daily_energy"]
        if energy != .null{Card(title:"Calorie di oggi · finora"){
            HStack{VStack{Text(number(energy["base_kcal"])).font(.title2.bold());Text("Di base").font(.caption)};Spacer();VStack{Text(number(energy["active_kcal"])).font(.title2.bold());Text("Attive stimate").font(.caption)};Spacer();VStack{Text(number(energy["total_kcal"])).font(.title2.bold());Text("Totale parziale").font(.caption)}}
            Text("kcal · stima da profilo e MET. I periodi senza dati non sono conteggiati come attività.").font(.caption).foregroundStyle(.secondary)
            if let seconds=energy["unestimated_activity_seconds"].number{Text("Attività senza stima: \(seconds.durationText)").font(.caption).foregroundStyle(.secondary)}
        }}
    }
}
struct RingBatteryCard:View{
    @EnvironmentObject var model:AppModel
    var body:some View{HStack{
        VStack(alignment:.leading,spacing:5){
            Label("Batteria Oura",systemImage:model.batteryChargeState?.isCharging == true ? "battery.100percent.bolt":((model.batteryLevel ?? 100)<=10 ? "battery.0percent":"battery.100percent")).font(.headline)
            if let state=model.batteryChargeState{Text(state.label).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("ring-battery-charge-state")}
        }
        Spacer()
        Text(model.batteryLevel.map{"\($0)%"} ?? "—").font(.title.bold()).monospacedDigit()
            .foregroundStyle((model.batteryLevel ?? 100)<=10 ? Color.orange:Color.teal)
            .accessibilityIdentifier("ring-battery-percentage")
    }.padding(20).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:24))}
}
struct LiveCard:View{
    @EnvironmentObject var model:AppModel;@ObservedObject var ring:RingBridge
    var body:some View{Card(title:"Battito"){
        HStack(alignment:.firstTextBaseline){Text(model.displayedBPM.map(String.init) ?? "—").foregroundStyle(Color.primary).font(.system(size:82,weight:.semibold,design:.rounded)).monospacedDigit();Text("BPM").font(.title3).foregroundStyle(.secondary);Spacer();Image(systemName:"heart.fill").foregroundStyle(.red).font(.title)}
        if let value=model.ordinaryHeartObservation,value.historical{Text(value.date,format:.dateTime.day().month().hour().minute()).font(.caption).foregroundStyle(.secondary)}
    }}
}
struct SelectedCardioCard:View{
    @ObservedObject var ring:RingBridge
    @ObservedObject var recorded:RecordedCardioController
    var body:some View{
        if ring.spo2ProbeActive {
            Card(title:"Prova SpO₂"){
                Text(ring.spo2Status).font(.subheadline)
                Button("Interrompi prova e ripristina battito"){Task{await ring.stopSpO2Probe()}}.buttonStyle(.borderedProminent)
            }
        }else if ring.recordedWorkoutProbeActive || recorded.running{
            Card(title:"Cardio registrato"){
                HStack(alignment:.firstTextBaseline){
                    Text(recorded.result?.latest?.bpm.map{String(Int($0))} ?? "—").font(.system(size:82,weight:.semibold,design:.rounded)).monospacedDigit()
                    Text("BPM").foregroundStyle(.secondary)
                }
                Text(recorded.status).font(.caption).foregroundStyle(.secondary)
            }
        }else{LiveCard(ring:ring)}
    }
}
struct RingSettingsControls:View{
    @EnvironmentObject var model:AppModel;@ObservedObject var ring:RingBridge
    var body:some View{VStack(alignment:.leading,spacing:12){
        Label(ring.status,systemImage:ring.connected ? "antenna.radiowaves.left.and.right":"antenna.radiowaves.left.and.right.slash").font(.subheadline)
        Text(ring.batteryStatus).font(.caption).foregroundStyle(.secondary)
        Text(ring.spo2Status).font(.caption).foregroundStyle(.secondary)
        Text("La modalità standard Oura raccoglie la SpO₂ durante il sonno rilevato, anche di giorno. La Home mostra l’ultimo campione ricevuto con il suo orario.").font(.caption).foregroundStyle(.secondary)
        if ring.spo2CycleMinutes != 1{Button("Usa parametri standard Oura"){Task{await ring.setSpO2Cycle(1)}}.disabled(ring.busy || ring.spo2ProbeActive)}
        DisclosureGroup("Parametri sperimentali SpO₂"){
            Picker("Durata ciclo del sensore",selection:Binding(get:{ring.spo2CycleMinutes},set:{minutes in Task{await ring.setSpO2Cycle(minutes)}})){
                Text("1 minuto · standard APK").tag(1);Text("5 minuti").tag(5);Text("15 minuti").tag(15)
            }.disabled(ring.busy || ring.spo2ProbeActive)
            Text("La durata del ciclo non garantisce una nuova misura ogni 5 o 15 minuti da sveglio. Il valore standard proviene dai parametri dell’APK originale.").font(.caption).foregroundStyle(.secondary)
        }
        Button("Controlla SpO₂ automatica"){Task{await ring.refreshSpO2()}}.disabled(!ring.ready || ring.busy)
        if ring.spo2ProbeActive {
            Button("Interrompi prova SpO₂ e ripristina battito"){Task{await ring.stopSpO2Probe()}}
        }else{
            Button("Prova misura SpO₂ diurna · 6 minuti"){Task{do{try await ring.startSpO2Probe()}catch{model.message=error.localizedDescription}}}.disabled(!ring.ready || ring.busy || ring.recordedWorkoutProbeActive)
        }
        if let error=ring.lastConnectionError{Text(error+" Ritento automaticamente; puoi premere Scollega per fermare i tentativi.").font(.caption).foregroundStyle(.orange)}
        ForEach(model.warnings,id:\.self){Text($0).font(.caption).foregroundStyle(.orange)}
        HStack{Button("Cerca anello"){ring.scan()}.buttonStyle(.borderedProminent);if ring.connected || ring.hasPendingConnection{Button("Scollega"){ring.disconnect()}.buttonStyle(.bordered)}}
        ForEach(ring.devices,id:\.identifier){device in Button(device.name ?? "Anello Oura"){ring.connect(device)}.buttonStyle(.bordered)}
        if ring.ready{Button("Scarica storico"){Task{await ring.downloadHistory()}}.disabled(ring.busy)}
        DisclosureGroup("Qualità e origine"){
            Text("Il numero resta l’ultimo battito valido ricevuto. Il grafico contiene soltanto nuove letture valide. Il movimento resta un avviso. La temperatura live resta grezza.").font(.caption)
            if let age=model.heartSampleAge{Text("Ultimo battito valido ricevuto \(age) s fa").font(.caption)}
            if let flags=model.heartDisplay.flags,let validity=model.heartDisplay.ibiValidity,let state=model.heartDisplay.measurementState{
                Text("Ultimo pacchetto · flags \(flags), validità IBI \(validity), stato \(state)").font(.caption.monospaced())
            }
            if let raw=model.temperatureRaw{Text("Temperatura live raw: \(raw)").font(.caption.monospaced())}
        }.font(.caption)
    }}
}
struct SyncCard:View{
    @EnvironmentObject var model:AppModel;@ObservedObject var progress:TransferProgress
    var body:some View{Card(title:"FamilOS"){
        HStack{Image(systemName:model.enrolled ? "checkmark.icloud":"icloud.slash").foregroundStyle(.teal);Text(model.syncStatus);Spacer()}
        Text("\(progress.pending) eventi da inviare").font(.caption).foregroundStyle(.secondary)
        Button("Sincronizza ora"){Task{await model.refresh();model.api.upload()}}.disabled(!model.enrolled)
    }}
}
struct TransferStatusText:View{@ObservedObject var progress:TransferProgress;var body:some View{Text(progress.status).font(.caption)}}
struct PulseChart:View{
    let readings:[Reading]
    var body:some View{HeartHistoryChart(points:readings.map{ChartPoint(date:$0.date,value:Double($0.bpm),segment:$0.segment)})}
}
struct HeartHistoryChart:View{
    let points:[ChartPoint];var start:Date?=nil;var end:Date?=nil
    @State private var selectedDate:Date?
    var body:some View{
        let first=start ?? points.first?.date ?? Date(),last=end ?? points.last?.date ?? Date()
        let range=first...max(first.addingTimeInterval(1),last)
        let buckets=HeartTrend.buckets(points,start:range.lowerBound,end:range.upperBound)
        let low=buckets.map(\.low).min() ?? 60,high=buckets.map(\.high).max() ?? 100
        let lower=max(0,floor((low-8)/10)*10),upper=ceil((high+8)/10)*10
        let selected=selectedDate.flatMap{date in buckets.min{abs($0.point.date.timeIntervalSince(date))<abs($1.point.date.timeIntervalSince(date))}} ?? buckets.last
        VStack(alignment:.leading,spacing:10){
            if let selected{
                HStack(alignment:.firstTextBaseline){
                    Text("\(Int(selected.point.value.rounded()))").font(.title2.bold()).monospacedDigit();Text("BPM").font(.caption).foregroundStyle(.secondary)
                    Spacer();Text(selected.point.date,format:.dateTime.day().month().hour().minute()).font(.caption).foregroundStyle(.secondary)
                }
                HStack{Text("Min \(Int(low.rounded())) · Max \(Int(high.rounded())) BPM");Spacer();Text("Andamento")}.font(.caption).foregroundStyle(.secondary)
                Chart{
                    ForEach(buckets){bucket in
                        AreaMark(x:.value("Ora",bucket.point.date),yStart:.value("Minimo",bucket.low),yEnd:.value("Massimo",bucket.high),series:.value("Tratto",bucket.segment)).foregroundStyle(.teal.opacity(0.13))
                        LineMark(x:.value("Ora",bucket.point.date),y:.value("BPM",bucket.point.value),series:.value("Tratto",bucket.segment)).foregroundStyle(.teal).lineStyle(StrokeStyle(lineWidth:2.2,dash:bucket.ordinary ? [4,3]:[]))
                        PointMark(x:.value("Ora",bucket.point.date),y:.value("BPM",bucket.point.value)).foregroundStyle(.teal).symbolSize(buckets.count<60 ? 16:5)
                    }
                }.chartLegend(.hidden).chartXScale(domain:range).chartYScale(domain:lower...max(lower+10,upper))
                    .chartXSelection(value:$selectedDate)
                    .chartXAxis{AxisMarks(values:.automatic(desiredCount:3)){AxisTick();AxisValueLabel(format:.dateTime.hour().minute())}}
                    .chartYAxis{AxisMarks(position:.leading,values:.automatic(desiredCount:4)){AxisGridLine(stroke:StrokeStyle(lineWidth:0.5,dash:[3,4]));AxisValueLabel()};AxisMarks(position:.trailing,values:.automatic(desiredCount:4)){AxisValueLabel()}}
                    .font(.caption2).frame(height:190).accessibilityLabel("Andamento cardiaco, BPM e orari di acquisizione")
                Text("Punto centrale della serie · fascia minimo–massimo. Tocca il grafico per leggere ora e battito.").font(.caption2).foregroundStyle(.secondary)
                if buckets.contains(where:{$0.ordinary}){Text("Tratteggio: andamento fra misure automatiche; gli intervalli lunghi restano vuoti.").font(.caption2).foregroundStyle(.secondary)}
            }else{ContentUnavailableView("Nessun campione",systemImage:"waveform.path.ecg",description:Text("I campioni reali compariranno qui."))}
        }
    }
}
struct SleepStageTimeline:View{
    let period:SleepPeriod
    @State private var selected:SleepPhaseRun?
    private let stages:[(String,Color)]=[("Sveglio",.orange),("REM",.purple),("Leggero",.teal),("Profondo",.indigo)]
    var body:some View{
        let runs=period.phaseRuns,total=max(1,Double((period.phases?.count ?? 0)*period.phaseStep))
        VStack(alignment:.leading,spacing:12){
            ForEach(stages,id:\.0){name,color in
                HStack(spacing:10){
                    HStack(spacing:5){Circle().fill(color).frame(width:6,height:6);Text(name).font(.caption)}.frame(width:74,alignment:.leading)
                    GeometryReader{geometry in
                        ZStack(alignment:.leading){
                            RoundedRectangle(cornerRadius:5).fill(Color.secondary.opacity(0.08))
                            ForEach(runs.filter{$0.stage==name}){run in
                                RoundedRectangle(cornerRadius:3).fill(color)
                                    .frame(width:max(1,geometry.size.width*Double(run.end-run.start)/total),height:18)
                                    .offset(x:geometry.size.width*Double(run.start)/total)
                                    .onTapGesture{selected=run}
                                    .accessibilityLabel("\(name), da \(Double(run.start).durationText) a \(Double(run.end).durationText)")
                            }
                        }.frame(height:28).clipped()
                    }.frame(height:28)
                }.frame(minHeight:38)
            }
            HStack{Text("0 min");Spacer();Text((total/2).durationText);Spacer();Text(total.durationText)}.font(.caption2).foregroundStyle(.secondary).padding(.leading,84)
            if let selected{Text("\(selected.stage) · \(Double(selected.start).durationText) → \(Double(selected.end).durationText) · durata \(Double(selected.end-selected.start).durationText)").font(.caption).foregroundStyle(.secondary)}
            else{Text("Tocca una fascia per leggere fase, posizione e durata.").font(.caption).foregroundStyle(.secondary)}
        }
    }
}

struct WorkoutView:View{
    @EnvironmentObject var model:AppModel;@State private var activity=""
    var body:some View{NavigationStack{TimelineView(.periodic(from:.now,by:1)){context in ScrollView{VStack(spacing:18){
        RingBatteryCard()
        SelectedCardioCard(ring:model.ring,recorded:model.recorded)
        if let session=model.current{
            let elapsed=session.elapsed(at:context.date),position=WorkoutEngine.position(elapsed:elapsed,config:session.config)
            Card(title:session.provisional ? "Sessione rilevata · da confermare":"Sessione attiva"){
                Text(session.activityName).font(.title2.bold());Text(position.name).font(.largeTitle.bold()).foregroundStyle(.teal)
                Text(Double(position.remaining).durationText).font(.system(size:64,weight:.medium,design:.rounded)).monospacedDigit()
                ProgressView(value:min(elapsed,session.config.total),total:session.config.total).tint(.teal)
                HStack{Text("Giro \(position.round)/\(session.config.rounds)");Spacer();Text(elapsed.durationText+" / "+session.config.total.durationText)}.font(.caption)
                if let min=position.targetMin,let max=position.targetMax{Text("Obiettivo scelto: \(min)–\(max) BPM").font(.subheadline)}
                HStack{if session.state=="paused"{Button("Riprendi",systemImage:"play.fill"){model.resume()}}else{Button("Pausa",systemImage:"pause.fill"){model.pause()}};Spacer();Button("Termina",systemImage:"stop.fill",role:.destructive){model.end()}}.buttonStyle(.borderedProminent)
                if session.provisional{
                    Text(GymDetection.prompt).font(.headline)
                    TextField("Attività",text:$activity).textFieldStyle(.roundedBorder)
                    HStack{Button("Conferma attività"){model.resolveCandidate(id:session.id,name:activity,negative:false)};Spacer();Button("Non mi alleno",role:.destructive){model.resolveCandidate(id:session.id,name:nil,negative:true)}}
                }
            }
            EnergyCard(session:session,elapsed:elapsed)
        }else{
            Card(title:"Pronto quando vuoi"){
                TextField("Cosa farai?",text:optionalText($model.settings.config.activity_name)).textFieldStyle(.roundedBorder)
                Text("\(model.settings.config.phases.count) fasi · \(model.settings.config.rounds) giri · \(model.settings.config.total.durationText)").foregroundStyle(.secondary)
                Button("Inizia allenamento",systemImage:"play.fill"){model.startWorkout()}.buttonStyle(.borderedProminent).controlSize(.large)
                Text("Timer e scheda funzionano anche senza rete o anello.").font(.caption).foregroundStyle(.secondary)
            }
        }
        Card(title:"La tua scheda"){
            ForEach(Array(model.settings.config.phases.enumerated()),id:\.offset){i,p in HStack{Text("\(i+1)").foregroundStyle(.teal);Text(p.name);Spacer();Text(Double(p.duration).durationText).monospacedDigit();if let met=p.met{Text("\(met,specifier:"%.1f") MET").font(.caption).foregroundStyle(.secondary)}}}
            NavigationLink("Modifica fasi e ripetizioni"){PlanEditor()}
            NavigationLink("Calendario allenamenti"){CalendarView()}
        }
        Card(title:"Cardio allenamento"){
            Text(model.monitoringStatus).font(.subheadline)
            if !model.allowedActivities.isEmpty{
                Picker("Attività anello",selection:Binding(get:{model.settings.config.activity_id ?? 65535},set:{v in model.settings.config.activity_id=v;if let item=model.allowedActivities.first(where:{$0.0==v}){model.settings.config.activity_name=item.1}})){
                    ForEach(model.allowedActivities,id:\.0){item in Text(item.1).tag(item.0)}
                }
            }
            Text("Inizia avvia anche la registrazione cardio nell’anello. Pausa e Termina la fermano; fuori allenamento l’anello torna alla raccolta automatica. Il rilevamento palestra può avviare una sessione da confermare.").font(.caption).foregroundStyle(.secondary)
            Text(model.recorded.status).font(.caption).foregroundStyle(.secondary)
        }
    }.padding()}.navigationTitle("Allenamento").dismissibleKeyboard()}}}
}
struct SleepView:View {
    @EnvironmentObject var model:AppModel;@State private var selectedID:String?
    var periods:[SleepPeriod]{model.sleepData["periods"].array.compactMap{SleepPeriod($0)}.sorted{$0.start>$1.start}}
    var body:some View{NavigationStack{ScrollView{VStack(spacing:18){
        if !model.enrolled{
            ContentUnavailableView("Associa FamilOS",systemImage:"bed.double",description:Text("Il sonno viene elaborato sul server dai record dell’anello."))
        }else if periods.isEmpty{
            if model.refreshingSleep{ProgressView("Aggiornamento sonno…")}
            else{ContentUnavailableView("Nessun periodo disponibile",systemImage:"bed.double",description:Text("I periodi compariranno dopo la sincronizzazione e l’elaborazione dello storico dell’anello."))}
        }else{
            let period=periods.first{$0.id==selectedID} ?? periods[0]
            Card(title:"Ultime due settimane"){
                Picker("Periodo",selection:Binding(get:{period.id},set:{selectedID=$0})){
                    ForEach(periods){item in Text(item.clock(item.start)).tag(item.id)}
                }
            }
            Card(title:"\(period.clock(period.start)) → \(period.clock(period.end))"){
                HStack{sleepMetric("Sonno totale",period.total);Spacer();sleepMetric("A letto",period.timeInBed)}
                if period.firmwareBedtime{Text("Periodo a letto registrato dal firmware. Fasi del sonno da elaborare.").font(.caption).foregroundStyle(.secondary)}
                if let efficiency=period.efficiency{Text("Efficienza \(efficiency,specifier:"%.0f")%").font(.subheadline).foregroundStyle(.secondary)}
                if let latency=period.latency{Text("Addormentamento: \(latency.durationText)").font(.subheadline).foregroundStyle(.secondary)}
            }
            Card(title:period.firmwareBedtime ? "SpO₂ · media nel periodo a letto":"SpO₂ · media sonno"){
                if let average=period.spo2["display_percentage"].number{
                    Text(String(format:"%.0f %%",average)).font(.title2.bold())
                    Text("\(Int(period.spo2["sample_count"].number ?? 0)) campioni · minimo \(Int(period.spo2["minimum"].number ?? 0))% · massimo \(Int(period.spo2["maximum"].number ?? 0))%").font(.caption).foregroundStyle(.secondary)
                }else{Text("—").font(.title2);Text("Nessun campione SpO₂ elaborato in questo periodo.").font(.caption).foregroundStyle(.secondary)}
            }
            Card(title:"Respiro · periodo selezionato"){
                if let average=period.breathing["average"].number{
                    Text("\(average,specifier:"%.1f") respiri/min").font(.title2.bold())
                    Text("\(Int(period.breathing["sample_count"].number ?? 0)) campioni · minimo \(period.breathing["minimum"].number ?? 0,specifier:"%.1f") · massimo \(period.breathing["maximum"].number ?? 0,specifier:"%.1f")").font(.caption).foregroundStyle(.secondary)
                    Text("Media delle medie registrate dal firmware nel periodo selezionato.").font(.caption).foregroundStyle(.secondary)
                }else{Text("—").font(.title2);Text("Nessun campione respiratorio disponibile in questo periodo.").font(.caption).foregroundStyle(.secondary)}
            }
            if !period.stages.isEmpty{Card(title:"Fasi del sonno"){
                ForEach([("awake","Sveglio"),("rem","REM"),("light","Leggero"),("deep","Profondo")],id:\.0){key,name in
                    HStack{Text(name);Spacer();Text(period.stages[key].map{$0.durationText} ?? "—").monospacedDigit()}
                }
            }}
            if !period.phaseRuns.isEmpty{Card(title:"Sequenza delle fasi"){
                SleepStageTimeline(period:period)
                Text("Sequenza a intervalli di \(period.phaseStep) secondi. La copertura può essere parziale rispetto al periodo a letto.").font(.caption).foregroundStyle(.secondary)
            }}
        }
        if !model.sleepStatus.isEmpty{Text(model.sleepStatus).font(.caption).foregroundStyle(.secondary)}
        Button("Aggiorna sonno"){Task{await model.refreshSleep()}}.buttonStyle(.bordered).disabled(!model.enrolled || model.refreshingSleep)
    }.padding()}.navigationTitle("Sonno").refreshable{await model.refreshSleep()}.task{await model.refreshSleep()}}}
    func sleepMetric(_ name:String,_ seconds:Double?)->some View{VStack(alignment:.leading){Text(seconds.map{$0.durationText} ?? "—").font(.title.bold()).monospacedDigit();Text(name).font(.caption).foregroundStyle(.secondary)}}
}
struct EnergyCard:View{
    let session:WorkoutSession;let elapsed:Double
    var body:some View{let energy=WorkoutEngine.energy(to:elapsed,config:session.config,profile:session.profile)
        Card(title:"Energia stimata da peso e MET"){
            if energy.estimatedSeconds>0{HStack{VStack(alignment:.leading){Text("\(energy.gross,specifier:"%.1f") kcal").font(.title2.bold());Text("Lorde").font(.caption)};Spacer();VStack(alignment:.trailing){Text("\(energy.net,specifier:"%.1f") kcal").font(.title2.bold());Text("Nette oltre 1 MET").font(.caption)}}}
            else{Text("Peso o MET non disponibili").foregroundStyle(.secondary)}
            if energy.unestimatedSeconds>0{Text("\(energy.unestimatedSeconds.durationText) senza stima energetica").font(.caption).foregroundStyle(.secondary)}
            Text("Stima convenzionale, indipendente dal battito misurato.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
struct PlanEditor:View{
    @EnvironmentObject var model:AppModel
    var body:some View{Form{
        Section("Sessione"){Stepper("Giri: \(model.settings.config.rounds)",value:$model.settings.config.rounds,in:1...100)
            if model.settings.config.plan.isEmpty{Stepper("Lavoro: \(model.settings.config.work) s",value:$model.settings.config.work,in:5...3600,step:5);Stepper("Recupero: \(model.settings.config.rest) s",value:$model.settings.config.rest,in:0...3600,step:5)}
        }
        Section("Fasi personalizzate"){
            ForEach($model.settings.config.plan){$p in VStack(alignment:.leading){TextField("Nome fase",text:$p.name);HStack{Text("Durata (secondi)");Spacer();TextField("Durata",value:$p.duration,format:.number).keyboardType(.numberPad).multilineTextAlignment(.trailing)}
                HStack{TextField("FC min (opz.)",value:$p.target_min,format:.number);TextField("FC max (opz.)",value:$p.target_max,format:.number)}.keyboardType(.numberPad)
                TextField("MET opzionale",value:$p.met,format:.number).keyboardType(.decimalPad)
            }}.onDelete{model.settings.config.plan.remove(atOffsets:$0)}.onMove{model.settings.config.plan.move(fromOffsets:$0,toOffset:$1)}
            Button("Aggiungi fase",systemImage:"plus"){model.settings.config.plan.append(WorkoutPhase())}
        }
        Section{Button("Salva scheda"){Task{await model.saveSettings()}};Text("Obiettivi e MET sono facoltativi e scelti da te. La scheda della sessione già iniziata resta quella salvata all’avvio.").font(.caption).foregroundStyle(.secondary)}
    }.navigationTitle("Scheda").dismissibleKeyboard().toolbar{EditButton()}}
}
private let diaryMetrics=[("heart_rate","Battito"),("spo2","SpO₂"),("temperature","Temperatura"),("respiratory_rate","Respiro"),("motion","Movimento"),("step_increments","Passi")]
struct MetricHistoryChart:View{
    let title:String;let points:[ChartPoint];var start:Date?=nil;var end:Date?=nil
    @State private var selectedDate:Date?
    var domain:ClosedRange<Date>{let a=start ?? points.first?.date ?? Date(),b=end ?? points.last?.date ?? Date();return a...max(a.addingTimeInterval(1),b)}
    private var unit:String{switch title{case "SpO₂":return "%";case "Temperatura":return "°C";case "Respiro":return "resp/min";case "Movimento":return "s / record";case "Passi":return "passi / record";default:return ""}}
    private var color:Color{switch title{case "Temperatura":return .orange;case "Respiro":return .cyan;case "Movimento":return .purple;case "Passi":return .green;default:return .teal}}
    private var perRecord:Bool{title=="Movimento" || title=="Passi"}
    private func number(_ value:Double)->String{value.formatted(.number.precision(.fractionLength(0...(perRecord ? 0:1))))}
    var body:some View{
        if title=="Battito"{HeartHistoryChart(points:points,start:start,end:end)}else{
            let range=domain,buckets=MetricTrend.buckets(points,start:range.lowerBound,end:range.upperBound)
            let low=buckets.map(\.low).min() ?? 0,high=buckets.map(\.high).max() ?? 1
            let scale=MetricChartScale(minimum:low,maximum:high,unit:unit,fromZero:perRecord)
            let selected=selectedDate.flatMap{date in buckets.min{abs($0.point.date.timeIntervalSince(date))<abs($1.point.date.timeIntervalSince(date))}} ?? buckets.last
            VStack(alignment:.leading,spacing:10){
                if let selected{
                    HStack(alignment:.firstTextBaseline){
                        Text(number(selected.point.value)).font(.title2.bold()).monospacedDigit()
                        Text(unit).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(romeDate(selected.point.date,pattern:"d MMM, HH:mm")).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Min \(number(low)) · Max \(number(high)) \(unit)").font(.caption).foregroundStyle(.secondary)
                    Text("\(romeDate(range.lowerBound,pattern:"d MMM HH:mm")) → \(romeDate(range.upperBound,pattern:"d MMM HH:mm")) · Roma").font(.caption2).foregroundStyle(.secondary)
                    Chart{
                        ForEach(buckets){bucket in
                            AreaMark(x:.value("Ora",bucket.point.date),yStart:.value("Minimo",bucket.low),yEnd:.value("Massimo",bucket.high),series:.value("Tratto",bucket.segment)).foregroundStyle(color.opacity(0.13))
                            LineMark(x:.value("Ora",bucket.point.date),y:.value(title,bucket.point.value),series:.value("Tratto",bucket.segment)).foregroundStyle(color).lineStyle(StrokeStyle(lineWidth:2.2))
                            PointMark(x:.value("Ora",bucket.point.date),y:.value(title,bucket.point.value)).foregroundStyle(color).symbolSize(buckets.count<60 ? 16:5)
                        }
                    }.chartLegend(.hidden).chartXScale(domain:range).chartYScale(domain:scale.lower...scale.upper)
                        .chartXSelection(value:$selectedDate)
                        .chartXAxis{AxisMarks(values:.automatic(desiredCount:3)){value in
                            AxisTick();AxisValueLabel{if let date=value.as(Date.self){Text(romeDate(date,pattern:range.upperBound.timeIntervalSince(range.lowerBound)>=86400 ? "d/M HH:mm":"HH:mm"))}}
                        }}
                        .chartYAxis{
                            AxisMarks(position:.leading,values:scale.ticks){value in AxisGridLine(stroke:StrokeStyle(lineWidth:0.5,dash:[3,4]));AxisValueLabel{if let n=value.as(Double.self){Text(number(n))}}}
                            AxisMarks(position:.trailing,values:scale.ticks){value in AxisValueLabel{if let n=value.as(Double.self){Text(number(n))}}}
                        }
                        .font(.caption2).frame(height:190).accessibilityLabel("\(title), \(unit) e orari di acquisizione")
                    Text("Campione centrale reale · fascia minimo–massimo. Tocca il grafico per leggere ora e valore. Gli intervalli lunghi restano vuoti.").font(.caption2).foregroundStyle(.secondary)
                    if perRecord{Text("Valori per record, non totali del periodo.").font(.caption2).foregroundStyle(.secondary)}
                }else{Text("Nessun campione nel periodo selezionato").foregroundStyle(.secondary)}
            }
        }
    }
}
struct DiaryView:View{
    @EnvironmentObject var model:AppModel
    @State private var range:DiaryRange = .two
    @State private var analysis:JSONValue = .null
    @State private var loading=false
    var body:some View{NavigationStack{List{
        Section{
            Picker("Periodo dei grafici",selection:$range){ForEach(DiaryRange.allCases){item in Text(item.label).tag(item)}}.accessibilityIdentifier("diary-range")
            if loading{ProgressView("Caricamento grafici…")}
            if analysis["offline"] == .bool(true){Text("Dati locali ancora da sincronizzare").font(.caption).foregroundStyle(.secondary)}
        }
        ForEach(diaryMetrics,id:\.0){metric,title in
            let points=ChartSeries.decode(analysis[metric])
            if !points.isEmpty{Section(title){MetricHistoryChart(title:title,points:points,start:analysis["window_start"].number.map{Date(timeIntervalSince1970:$0)},end:analysis["window_end"].number.map{Date(timeIntervalSince1970:$0)})}}
        }
        if !loading,diaryMetrics.allSatisfy({analysis[$0.0].array.isEmpty}){Text("Nessun campione disponibile nel periodo selezionato").foregroundStyle(.secondary)}
        DisclosureGroup("Allenamenti e cronologia"){
            Text("Allenamenti · \(model.sessions.count)").font(.headline)
            if model.sessions.isEmpty{Text("Nessun allenamento salvato").foregroundStyle(.secondary)}
            ForEach(model.sessions){session in NavigationLink{SessionDetail(session:session)}label:{VStack(alignment:.leading){HStack{Text(session.activityName);Spacer();Text(session.accumulated.durationText).monospacedDigit()};Text(session.startedAt,format:.dateTime.day().month().hour().minute()).font(.caption).foregroundStyle(.secondary)}}}
            Divider()
            Text("Cronologia FamilOS").font(.headline)
            ForEach(Array(model.serverData["sessions"].array.enumerated()),id:\.offset){_,session in NavigationLink{ServerSessionDetail(session:session)}label:{VStack(alignment:.leading){Text(session["activity_name"].string ?? "Allenamento");if let stamp=session["started_at"].number{Text(Date(timeIntervalSince1970:stamp),format:.dateTime.day().month().hour().minute()).font(.caption).foregroundStyle(.secondary)}}}}
            if model.serverData["sessions"].array.isEmpty{Text("Nessuna sessione server disponibile offline").foregroundStyle(.secondary)}
        }.accessibilityIdentifier("diary-workouts-and-history")
    }.navigationTitle("Diario").refreshable{await model.refresh();analysis=await model.diaryAnalysis(hours:range.rawValue)}
    .task(id:range){analysis = .null;loading=true
        while !Task.isCancelled{
            let value=await model.diaryAnalysis(hours:range.rawValue)
            guard !Task.isCancelled else{return};analysis=value;loading=false
            do{try await Task.sleep(nanoseconds:30_000_000_000)}catch{return}
        }
    }}}
}
struct SessionDetail:View{
    @EnvironmentObject var model:AppModel
    let session:WorkoutSession
    @State private var analysis:JSONValue = .null
    @State private var loading=true
    var body:some View{ScrollView{VStack(spacing:16){
        Card(title:session.activityName){Text(session.startedAt,format:.dateTime.day().month().year().hour().minute());Text(session.accumulated.durationText).font(.largeTitle.bold())
            if let average=analysis["stats"]["average_bpm"].number,let maximum=analysis["stats"]["max_bpm"].number{Text("Media \(average,specifier:"%.0f") BPM · picco \(Int(maximum)) BPM").font(.subheadline)}
        }
        if loading{ProgressView("Caricamento grafici allenamento…")}
        ForEach(diaryMetrics,id:\.0){metric,title in
            let points=ChartSeries.bound(ChartSeries.decode(analysis[metric]).filter{$0.date>=session.startedAt && $0.date<=(session.endedAt ?? Date())})
            if !points.isEmpty{Card(title:title){MetricHistoryChart(title:title,points:points,start:session.startedAt,end:session.endedAt ?? Date())}}
        }
        if !loading,analysis == .null{Text("Grafici non ancora disponibili sul telefono").foregroundStyle(.secondary)}
        EnergyCard(session:session,elapsed:session.accumulated)
        Card(title:"Fasi della sessione"){ForEach(session.config.phases){phase in HStack{Text(phase.name);Spacer();Text(Double(phase.duration).durationText)}}}
    }.padding()}.navigationTitle("Allenamento").task(id:session.id){analysis=await model.workoutAnalysis(session);loading=false}}
}
struct RecordedSessionSummary:View {
    @EnvironmentObject var model:AppModel
    let session:WorkoutSession;@ObservedObject var recorded:RecordedCardioController
    @State private var points:[Reading]=[];@State private var average:Double?;@State private var maximum:Int?;@State private var found=false;@State private var provisional=false
    var body:some View{Group{if found{Card(title:"Cardio registrato · offline"){
        PulseChart(readings:points).frame(height:180)
        HStack{Text(average.map{"Media \(Int($0)) BPM"} ?? "Segnale insufficiente");Spacer();if let maximum{Text("Picco \(maximum) BPM")}}
        Text(provisional ? "Elaborazione provvisoria salvata sul telefono":"Elaborazione finale salvata sul telefono").font(.caption).foregroundStyle(.secondary)
    }}}.task(id:recorded.result?.revision){
        let start=session.startedAt,end=session.endedAt ?? Date()
        let values=(try? await model.store.perform{$0.recordedResults(start:start,end:end)}) ?? []
        let prepared=await Task.detached(priority:.utility){
            let rows=values.flatMap{$0.acceptedReadings}.filter{$0.date>=start && $0.date<=end}.sorted{$0.date<$1.date}
            let average=rows.isEmpty ? nil:Double(rows.reduce(0){$0+$1.bpm})/Double(rows.count)
            return(AppModel.displayReadings(rows),average,rows.map{$0.bpm}.max())
        }.value
        found = !values.isEmpty;provisional=values.contains{!$0.final};points=prepared.0;average=prepared.1;maximum=prepared.2
    }}
}
struct CalendarView:View{
    @EnvironmentObject var model:AppModel
    var body:some View{NavigationStack{List{
        Section("Prossime tre settimane · Europe/Rome"){
            ForEach(Array(WorkoutEngine.occurrences(rules:model.settings.weekly_schedule,after:model.now).enumerated()),id:\.offset){_,item in VStack(alignment:.leading,spacing:5){Text(romeDate(item.1,pattern:"EEEE d MMMM"));Text(romeDate(item.1,pattern:"HH:mm z")+" – "+romeDate(item.2,pattern:"HH:mm")).foregroundStyle(.secondary)}}
        }
        Section{Text("Il calendario è un promemoria della pianificazione. Non avvia da solo una sessione.").font(.caption).foregroundStyle(.secondary)}
        Section("Orari settimanali"){
            ForEach(Array(model.settings.weekly_schedule.indices),id:\.self){i in WeeklyEditor(rule:$model.settings.weekly_schedule[i])}
            Button("Salva calendario"){Task{await model.saveSettings()}}
        }
    }.navigationTitle("Calendario").dismissibleKeyboard()}}
}
struct WeeklyEditor:View{
    @Binding var rule:WeeklyRule
    let names=["Lunedì","Martedì","Mercoledì","Giovedì","Venerdì","Sabato","Domenica"]
    func clock(_ value:Binding<String>)->Binding<Date>{Binding(get:{let f=DateFormatter();f.timeZone=TimeZone(identifier:"Europe/Rome");f.dateFormat="HH:mm";return f.date(from:value.wrappedValue) ?? Date()},set:{date in let f=DateFormatter();f.timeZone=TimeZone(identifier:"Europe/Rome");f.dateFormat="HH:mm";value.wrappedValue=f.string(from:date)})}
    var body:some View{VStack{Picker("Giorno",selection:$rule.weekday){ForEach(1...7,id:\.self){Text(names[$0-1]).tag($0)}};HStack{DatePicker("Inizio",selection:clock($rule.start),displayedComponents:.hourAndMinute);DatePicker("Fine",selection:clock($rule.end),displayedComponents:.hourAndMinute)}}.environment(\.timeZone,TimeZone(identifier:"Europe/Rome")!)}
}
struct SettingsView:View{
    @EnvironmentObject var model:AppModel
    @State var code="";@State var server="https://familos.example/api/wellness/v1";@State var scanning=false
    var body:some View{NavigationStack{Form{
        Section("FamilOS"){
            if model.enrolled{Label(model.ownerName ?? "Dispositivo associato",systemImage:"checkmark.shield");Text(model.syncStatus).font(.caption);TransferStatusText(progress:model.transfer)}else{
                TextField("Indirizzo server",text:$server).textInputAutocapitalization(.never).keyboardType(.URL)
                TextField("Codice o link di associazione",text:$code).textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                Button("Associa questo iPhone"){Task{if let url=URL(string:code),url.scheme=="familos-homepulse"{await model.openPairingURL(url)}else{await model.enroll(code:code,server:server)};code=""}}
                Button("Scansiona QR",systemImage:"qrcode.viewfinder"){scanning=true}
            }
        }
        Section("Monitoraggio cardio"){
            Text("Raccolta ordinaria automatica nell’anello").font(.headline)
            Text(model.monitoringStatus).font(.caption).foregroundStyle(.secondary)
            Text("I dati quotidiani vengono registrati dall’anello e sincronizzati con FamilOS. Il cardio richiesto resta attivo soltanto durante un allenamento manuale o rilevato in palestra.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Anello e Bluetooth"){RingSettingsControls(ring:model.ring)}
        Section("Batteria anello"){
            Text(model.batteryLevel.map{"Ultima lettura: \($0)%"} ?? "In attesa della prima lettura")
            Text(model.batteryNotificationStatus).font(.caption)
            Button("Aggiorna batteria"){Task{await model.ring.refreshBattery()}}.disabled(!model.ring.ready || model.ring.busy)
            Button("Abilita notifiche batteria"){Task{await model.requestBatteryNotifications()}}
            Text("Un avviso quando la carica è completa e uno al 10% o meno. Si riattiva dopo una lettura di ricarica almeno al 20%. Se l’anello è scollegato, livello e stato mostrati restano gli ultimi ricevuti.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Profilo · nessun valore presunto"){
            Picker("Parametro fisiologico · energia",selection:$model.settings.profile.energy_sex){Text("Non specificato").tag(String?.none);Text("Maschile").tag(String?.some("male"));Text("Femminile").tag(String?.some("female"))}
            TextField("Peso (kg)",value:$model.settings.profile.weight_kg,format:.number).keyboardType(.decimalPad)
            TextField("Età",value:$model.settings.profile.age,format:.number).keyboardType(.numberPad)
            TextField("Altezza (cm)",value:$model.settings.profile.height_cm,format:.number).keyboardType(.decimalPad)
            TextField("FC a riposo (BPM)",value:$model.settings.profile.resting_hr,format:.number).keyboardType(.numberPad)
            TextField("Massa grassa (%)",value:$model.settings.profile.body_fat_pct,format:.number).keyboardType(.decimalPad)
            TextField("Massa magra dichiarata (%)",value:$model.settings.profile.reported_lean_pct,format:.number).keyboardType(.decimalPad)
            TextField("Ritenzione dichiarata (%)",value:$model.settings.profile.reported_retention_pct,format:.number).keyboardType(.decimalPad)
            TextField("Obiettivo",text:optionalText($model.settings.profile.goal))
            TextField("Fonte composizione corporea",text:optionalText($model.settings.profile.composition_source))
        }
        Section("Palestra e rilevamento"){
            Toggle("Rileva l’inizio in palestra",isOn:$model.settings.auto_detection.enabled)
            Text(model.settings.auto_detection.gym.name).font(.headline);Text(model.settings.auto_detection.gym.address).font(.caption)
            NavigationLink("Posizione palestra e permessi"){GymSettingsView(gym:model.gym)}
            Stepper("Aumento: +\(model.settings.auto_detection.heart_rate_delta_bpm) BPM",value:$model.settings.auto_detection.heart_rate_delta_bpm,in:5...60)
            Stepper("Durata aumento: \(model.settings.auto_detection.sustain_seconds) s",value:$model.settings.auto_detection.sustain_seconds,in:10...180,step:5)
            Stepper("Attesa tra rilevamenti: \(model.settings.auto_detection.cooldown_seconds/60) min",value:Binding(get:{model.settings.auto_detection.cooldown_seconds/60},set:{model.settings.auto_detection.cooldown_seconds=$0*60}),in:5...180,step:5)
            Text("Regola tecnica modificabile, non zona cardiaca. Usa un livello recente di riferimento e almeno 6 campioni validi; non parte da una vecchia lettura.").font(.caption).foregroundStyle(.secondary)
        }
        Section{Button("Salva impostazioni"){Task{await model.saveSettings()}};Text("Le credenziali restano nel Keychain. La raccolta in background dipende dalle autorizzazioni e dai risvegli concessi da iOS.").font(.caption).foregroundStyle(.secondary)}
    }.navigationTitle("Impostazioni").dismissibleKeyboard().sheet(isPresented:$scanning){QRScanner{value in scanning=false;code=value;Task{if let url=URL(string:value){await model.openPairingURL(url)};code=""}}}}}
}
struct GymSettingsView:View{
    @ObservedObject var gym:GymDetection
    @State var latitude="";@State var longitude=""
    var body:some View{Form{
        Section("Autorizzazioni"){
            Text(gym.permission);Text(gym.notificationPermission)
            Button("Autorizza posizione e notifiche"){gym.requestPermissions()}
            Text("Solo ingresso e uscita dall’area della palestra. Nessun tracciamento continuo del percorso.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Controlla il punto"){
            Button("Trova l’indirizzo della palestra"){Task{await gym.locateGym()}}
            Text(gym.status).font(.caption)
            if let coordinate=gym.location{
                MapReader{proxy in Map(initialPosition:.region(MKCoordinateRegion(center:coordinate,latitudinalMeters:1200,longitudinalMeters:1200))){Marker(gym.engine.settings.gym.name,coordinate:coordinate)}.frame(height:260).onTapGesture{point in if let new=proxy.convert(point,from:.local){try? gym.setCoordinate(new)}}}
                Text("Tocca la mappa per correggere il punto.").font(.caption)
            }
            TextField("Latitudine",text:$latitude).keyboardType(.numbersAndPunctuation)
            TextField("Longitudine",text:$longitude).keyboardType(.numbersAndPunctuation)
            Button("Usa queste coordinate"){if let lat=Double(latitude.replacingOccurrences(of:",",with:".")),let lon=Double(longitude.replacingOccurrences(of:",",with:".")){try? gym.setCoordinate(CLLocationCoordinate2D(latitude:lat,longitude:lon))}}
        }
    }.navigationTitle("Palestra").dismissibleKeyboard().onAppear{if let c=gym.location{latitude=String(c.latitude);longitude=String(c.longitude)}}}
}
func optionalText(_ binding:Binding<String?>)->Binding<String>{Binding(get:{binding.wrappedValue ?? ""},set:{binding.wrappedValue=$0.nilIfEmpty})}
extension Double {var durationText:String{let value=max(0,Int(self));return value>=3600 ? String(format:"%d:%02d:%02d",value/3600,(value/60)%60,value%60):String(format:"%02d:%02d",value/60,value%60)}}

func romeDate(_ date:Date,pattern:String)->String{let formatter=DateFormatter();formatter.locale=Locale(identifier:"it_IT");formatter.timeZone=TimeZone(identifier:"Europe/Rome");formatter.dateFormat=pattern;return formatter.string(from:date)}

struct ServerSessionDetail:View{
    @EnvironmentObject var model:AppModel
    let session:JSONValue
    @State private var analysis:JSONValue = .null
    var body:some View{List{
        Section("Sessione FamilOS"){
            Text(session["activity_name"].string ?? "Allenamento")
            if let time=session["started_at"].number{Text(Date(timeIntervalSince1970:time),format:.dateTime.day().month().year().hour().minute())}
            if let elapsed=session["active_seconds"].number{Text(elapsed.durationText).font(.title)}
        }
        ForEach(diaryMetrics,id:\.0){metric,title in
            let start=session["started_at"].number ?? 0,end=session["ended_at"].number ?? Date().timeIntervalSince1970
            let points=ChartSeries.bound(ChartSeries.decode(analysis[metric]).filter{$0.date.timeIntervalSince1970>=start && $0.date.timeIntervalSince1970<=end})
            if !points.isEmpty{Section(title){MetricHistoryChart(title:title,points:points)}}
        }
        if analysis["cardio"] != .null{Section("Fasce cardio"){
            let cardio=analysis["cardio"]
            if (cardio["target_seconds"].number ?? 0)>0{
                ForEach([("inside_seconds","Dentro fascia"),("below_seconds","Sotto fascia"),("above_seconds","Sopra fascia"),("unknown_seconds","Senza misure")],id:\.0){key,label in
                    HStack{Text(label);Spacer();Text((cardio[key].number ?? 0).durationText).monospacedDigit()}
                }
                ForEach(Array(cardio["phases"].array.enumerated()),id:\.offset){_,phase in
                    VStack(alignment:.leading){Text(phase["name"].string ?? "Fase").font(.headline)
                        Text("\(Int(phase["target_min"].number ?? 0))–\(Int(phase["target_max"].number ?? 0)) BPM · dentro \((phase["inside_seconds"].number ?? 0).durationText)")}
                }
            }else{Text("Nessuna fascia impostata nella scheda di questa sessione.")}
            Text("Pause e vuoti del segnale sono esclusi dalle fasce.").font(.caption).foregroundStyle(.secondary)
        }}
        if analysis == .null{Text("Grafici non ancora disponibili sul telefono").foregroundStyle(.secondary)}
    }.navigationTitle("Riepilogo").task{if let id=session["id"].string{analysis=await model.sessionAnalysis(id)}}}
}

struct DiaryHubView:View {
    @EnvironmentObject var model:AppModel
    @State private var section=0
    var body:some View{VStack(spacing:0){
        Picker("Diario",selection:$section){Text("Alimentazione").tag(0);Text("Parametri corpo").tag(1)}.pickerStyle(.segmented).padding()
        if section==0{FoodDiaryView(client:model.food)}else{DiaryView()}
    }}
}
struct FoodDiaryView:View {
    @ObservedObject var client:FoodDiaryClient
    @StateObject private var speech=FoodDictation()
    @Environment(\.scenePhase) private var foodScene
    @State private var deleting:JSONValue?
    @State private var plan:JSONValue = .null
    private let nutrients=[("kcal","Calorie","kcal"),("protein_g","Proteine","g"),("carbs_g","Carboidrati","g"),("fat_g","Grassi","g"),("fiber_g","Fibre","g")]
    var body:some View{NavigationStack{ScrollView{VStack(spacing:18){
        DatePicker("Giornata",selection:$client.date,in:...Date(),displayedComponents:.date).disabled(client.busy || client.draft != nil)
        Text("Il tuo equilibrio, giorno per giorno").font(.title2.bold()).frame(maxWidth:.infinity,alignment:.leading)
        if client.report != .null{summary}
        if client.estimating{Card(title:"Stima alimentare in corso"){
            HStack{ProgressView();Text("FamilOS sta analizzando alimenti e quantità.").font(.footnote)}
            Button("Annulla stima"){client.cancelEstimate()}.buttonStyle(.bordered)
        }}
        if let draft=client.draft{editor(draft)}else{Button{client.begin()}label:{Label("Aggiungi pasto",systemImage:"plus.circle.fill").frame(maxWidth:.infinity).padding()}.buttonStyle(.borderedProminent).disabled(client.busy)}
        if !client.pending.isEmpty{Card(title:"In attesa di invio"){Text("\(client.pending.count) pasti conservati sul telefono. Verranno rimossi dopo la conferma di FamilOS.");Button("Riprova sincronizzazione"){Task{await client.syncPending();await client.refresh()}}}}
        if !client.status.isEmpty{Text(client.status).font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)}
        if !speech.status.isEmpty{Text(speech.status).font(.footnote)}
        if client.report != .null{entries;planEditor;methods;reportHistory}
    }.padding()}.navigationTitle("Alimentazione").dismissibleKeyboard()
        .task{await client.refresh()}.task(id:FoodCalendar.key(client.date)){await client.refresh()}
        .refreshable{await client.refresh()}
        .onDisappear{speech.stop()}
        .onChange(of:foodScene){_,scene in if scene != .active{speech.stop()}}
        .alert("Eliminare questo pasto?",isPresented:Binding(get:{deleting != nil},set:{if !$0{deleting=nil}})){
            Button("Elimina",role:.destructive){if let value=deleting{Task{await client.delete(value)}};deleting=nil};Button("Annulla",role:.cancel){deleting=nil}
        }message:{Text("Il report della giornata sarà ricalcolato sul server.")}
    }}
    private var summary:some View{VStack(spacing:14){
        Card(title:"Calorie registrate"){
            Text("\(label(client.report["totals"]["kcal"])) kcal").font(.system(size:42,weight:.bold,design:.rounded))
            Text("Budget \(client.report["target_is_provisional"] == .bool(true) ? "iniziale, provvisorio":"del piano"): \(label(client.report["targets"]["kcal"])) kcal")
            Text("Consumo acquisito: \(label(client.report["energy"]["total_kcal"])) kcal · attività \(label(client.report["energy"]["active_kcal"])) kcal").font(.footnote).foregroundStyle(.secondary)
        }
        ForEach(nutrients,id:\.0){key,name,unit in
            Card(title:name){
                let total=client.report["totals"][key].number ?? 0,target=client.report["targets"][key].number
                HStack{Text("\(Int(total.rounded())) \(unit)").font(.title3.bold());Spacer();Text("Piano: \(target.map{String(Int($0.rounded()))} ?? "—") \(unit)").foregroundStyle(.secondary)}
                if let target,target>0{ProgressView(value:min(total,target),total:target).tint(.teal)}
                if let remaining=client.report["remaining"][key].number{Text(remaining>=0 ? "\(Int(remaining.rounded())) \(unit) al riferimento":"\(Int((-remaining).rounded())) \(unit) oltre il riferimento").font(.caption)}
                if (client.report["unknown_items"][key].number ?? 0)>0{Text("Totale parziale: alcuni valori mancano").font(.caption).foregroundStyle(.orange)}
            }
        }
    }}
    private func editor(_ value:FoodEntry)->some View{Card(title:value.revision>0 ? "Modifica pasto":"Nuovo pasto"){
        Text("Detta o scrivi alimenti e quantità, poi controlla la stima prima di salvarla.").font(.footnote).foregroundStyle(.secondary)
        TextField("Cosa hai mangiato?",text:draftText(\.text),axis:.vertical).lineLimit(3...7).textFieldStyle(.roundedBorder)
        HStack{
            Button{if speech.listening{speech.stop()}else{let original=client.draft?.text ?? "";speech.start{words in client.draft?.text=original+(original.isEmpty ? "":" ")+words}}}label:{Label(speech.listening ? "Ferma":"Detta",systemImage:speech.listening ? "stop.fill":"mic.fill")}
            Spacer();Button("Stima con AI"){speech.stop();Task{await client.estimate()}}.disabled(client.busy || (client.draft?.text.count ?? 0)<2)
        }.buttonStyle(.bordered)
        Picker("Pasto",selection:draftText(\.meal)){ForEach(["colazione","pranzo","cena","spuntino","altro"],id:\.self){Text($0.capitalized).tag($0)}}
        TextField("Data · AAAA-MM-GG",text:draftText(\.date)).keyboardType(.numbersAndPunctuation)
        if !value.assumptions.isEmpty{Text(value.assumptions).font(.footnote).foregroundStyle(.orange)}
        ForEach(value.items.indices,id:\.self){index in
            VStack(alignment:.leading,spacing:10){
                HStack{Text("Alimento \(index+1)").font(.headline);Spacer();Button(role:.destructive){client.draft?.items.remove(at:index)}label:{Image(systemName:"trash")}}
                TextField("Nome alimento",text:itemText(index,\.name)).textFieldStyle(.roundedBorder)
                TextField("Quantità della porzione",text:itemText(index,\.quantity)).textFieldStyle(.roundedBorder)
                FoodNutrientFields(item:Binding(get:{client.draft?.items[safe:index] ?? FoodItem()},set:{if client.draft?.items.indices.contains(index)==true{client.draft?.items[index]=$0}}))
                Divider()
            }
        }
        Text("I numeri si riferiscono alla porzione intera. Se cambi la quantità, aggiorna i valori o chiedi una nuova stima.").font(.caption).foregroundStyle(.secondary)
        Button("Aggiungi alimento"){client.draft?.items.append(FoodItem())}.disabled(value.items.count>=40)
        HStack{Button("Annulla",role:.cancel){speech.stop();client.draft=nil};Spacer();Button("Conferma e salva"){speech.stop();Task{await client.save()}}.buttonStyle(.borderedProminent).disabled(client.busy || value.items.isEmpty || value.items.contains{$0.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty})}
    }.disabled(client.busy)}
    private var entries:some View{Card(title:"Pasti del giorno"){
        if client.report["entries"].array.isEmpty{Text("Nessun pasto registrato.").foregroundStyle(.secondary)}
        ForEach(Array(client.report["entries"].array.enumerated()),id: \.offset){_,entry in
            VStack(alignment:.leading,spacing:8){
                Text(entry["meal"].string?.capitalized ?? "Pasto").font(.headline)
                Text(entry["text"].string ?? "")
                Text(entry["items"].array.map{($0["name"].string ?? "")+" "+($0["quantity"].string ?? "")}.joined(separator:", ")).font(.footnote).foregroundStyle(.secondary)
                HStack{Button("Modifica"){client.edit(entry)};Spacer();Button("Elimina",role:.destructive){deleting=entry}}.disabled(client.busy || client.draft != nil)
                Divider()
            }
        }
        Toggle("Ho registrato tutti i pasti del giorno",isOn:Binding(get:{client.report["complete"] == .bool(true)},set:{value in Task{await client.complete(value)}})).disabled(client.busy)
    }}
    private var planEditor:some View{Card(title:"Obiettivi modificabili"){
        DisclosureGroup("Piano · \(client.report["plan"]["monthly_loss_kg"].number ?? 1.5,specifier:"%.1f") kg/mese"){
            VStack(alignment:.leading,spacing:12){
                Text("Riferimenti iniziali del diario da calibrare nel tempo. Vuoto = calcolo iniziale dal profilo e dall’attività acquisita.").font(.footnote).foregroundStyle(.secondary)
                planField("Calo desiderato · kg/mese",key:"monthly_loss_kg")
                planField("Mantenimento totale · kcal/giorno",key:"maintenance_kcal")
                ForEach(nutrients.filter{$0.0 != "kcal"},id:\.0){key,name,_ in planField(name+" · g/giorno",key:key)}
                Button("Salva obiettivi"){Task{await client.savePlan(plan)}}.buttonStyle(.bordered).disabled(client.busy)
            }.padding(.top)
        }
    }.onChange(of:client.report,initial:true){_,value in plan=value["plan"]}}
    private func planField(_ title:String,key:String)->some View{HStack{Text(title);Spacer();TextField("Automatico",text:Binding(get:{plan[key].number.map{String($0)} ?? ""},set:{text in var p=plan.object;p[key]=Double(text.replacingOccurrences(of:",",with:".")).map(JSONValue.number) ?? .null;plan = .object(p)})).multilineTextAlignment(.trailing).keyboardType(.decimalPad).frame(width:110)}}
    private var methods:some View{Card(title:"Come leggere le stime"){
        DisclosureGroup("Metodo e copertura"){
            ForEach(client.report["notes"].array.compactMap(\.string),id:\.self){Text($0).font(.footnote).padding(.top,8)}
            Link("Riferimenti sul bilancio energetico · NIDDK",destination:URL(string:"https://www.niddk.nih.gov/health-information/weight-management/body-weight-planner")!).font(.footnote).padding(.top)
        }
    }}
    private var reportHistory:some View{Card(title:"Report sul server"){
        ForEach(client.reportDays,id:\.self){day in Button(day){let f=DateFormatter();f.dateFormat="yyyy-MM-dd";f.timeZone=TimeZone(identifier:"Europe/Rome");if let next=f.date(from:day){client.date=next}}.disabled(client.draft != nil)}
        Text("I pasti confermati e i report restano su FamilOS. Le aggiunte nei giorni precedenti ricalcolano la giornata.").font(.footnote).foregroundStyle(.secondary)
    }}
    private func label(_ value:JSONValue)->String{value.number.map{String(Int($0.rounded()))} ?? "—"}
    private func draftText(_ key:WritableKeyPath<FoodEntry,String>)->Binding<String>{Binding(get:{client.draft?[keyPath:key] ?? ""},set:{client.draft?[keyPath:key]=$0})}
    private func itemText(_ index:Int,_ key:WritableKeyPath<FoodItem,String>)->Binding<String>{Binding(get:{client.draft?.items[safe:index]?[keyPath:key] ?? ""},set:{if client.draft?.items.indices.contains(index)==true{client.draft?.items[index][keyPath:key]=$0}})}
}
private struct FoodNutrientFields:View{
    @Binding var item:FoodItem
    var body:some View{VStack(spacing:8){
        field("Calorie · kcal",\.kcal);field("Proteine · g",\.protein_g);field("Carboidrati · g",\.carbs_g);field("Grassi · g",\.fat_g);field("Fibre · g",\.fiber_g)
    }}
    private func field(_ label:String,_ key:WritableKeyPath<FoodItem,Double?>)->some View{HStack{Text(label).font(.subheadline);Spacer();TextField("—",text:Binding(get:{item[keyPath:key].map{String($0)} ?? ""},set:{item[keyPath:key]=Double($0.replacingOccurrences(of:",",with:"."))})).multilineTextAlignment(.trailing).keyboardType(.decimalPad).frame(width:100)}}
}

private extension Array {
    subscript(safe index:Int)->Element?{indices.contains(index) ? self[index]:nil}
}
@MainActor final class FoodDictation:ObservableObject {
    @Published private(set) var listening=false
    @Published var status=""
    private var engine:AVAudioEngine?;private var request:SFSpeechAudioBufferRecognitionRequest?;private var task:SFSpeechRecognitionTask?
    private var recognizer:SFSpeechRecognizer?
    private var generation=UUID();private var ownsAudioSession=false
    func start(update:@escaping @MainActor(String)->Void){
        stop();let token=UUID();generation=token
        Task{
            let speech=await withCheckedContinuation{continuation in SFSpeechRecognizer.requestAuthorization{continuation.resume(returning:$0)}}
            let mic=await AVAudioApplication.requestRecordPermission()
            guard generation==token else{return}
            guard speech == .authorized,mic else{status="Consenti microfono e riconoscimento vocale nelle impostazioni iPhone.";return}
            guard let recognizer=SFSpeechRecognizer(locale:Locale(identifier:"it-IT")),recognizer.isAvailable,recognizer.supportsOnDeviceRecognition else{status="Dettatura locale non disponibile: puoi usare il microfono della tastiera o scrivere.";return}
            do{
                let session=AVAudioSession.sharedInstance();try session.setCategory(.record,mode:.measurement);try session.setActive(true);ownsAudioSession=true
                let engine=AVAudioEngine(),request=SFSpeechAudioBufferRecognitionRequest();request.requiresOnDeviceRecognition=true;request.shouldReportPartialResults=true
                let node=engine.inputNode,format=node.outputFormat(forBus:0)
                guard format.sampleRate>0 else{throw AppError.message("Microfono non disponibile")}
                node.installTap(onBus:0,bufferSize:1024,format:format){buffer,_ in request.append(buffer)}
                self.recognizer=recognizer;self.engine=engine;self.request=request
                task=recognizer.recognitionTask(with:request){[weak self] result,error in
                    Task{@MainActor in guard let self,self.generation==token else{return};if let result{update(result.bestTranscription.formattedString);if result.isFinal{self.stop()}};if error != nil{self.stop()}}
                }
                engine.prepare();try engine.start();listening=true;status="Dettatura locale: l’audio non viene inviato a FamilOS."
            }catch{stop();status=error.localizedDescription}
        }
    }
    func stop(){generation=UUID();engine?.stop();engine?.inputNode.removeTap(onBus:0);request?.endAudio();task?.cancel();engine=nil;request=nil;task=nil;recognizer=nil;listening=false;if ownsAudioSession{try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation);ownsAudioSession=false}}
}
