import Foundation
import CoreBluetooth
import Combine
import UIKit

@MainActor final class RingBridge:NSObject,ObservableObject,@preconcurrency CBCentralManagerDelegate,@preconcurrency CBPeripheralDelegate {
    @Published var status="Anello scollegato" {didSet{if status != oldValue{archiveStatus(status);writeBatteryDiagnostic()}}}
    @Published var devices:[CBPeripheral]=[]
    @Published var connected=false;@Published var ready=false;@Published var busy=false
    @Published var apiVersion:[Int]=[];@Published var capabilities:[Int:Int]=[:]
    @Published var exerciseRaw:JSONValue = .null
    @Published var exerciseStatus="Registrazione cardio dedicata non avviata"
    @Published var recordedWorkoutProbeActive=false
    @Published var recordedHistorySummary="Prova dai dati registrati non avviata"
    private var recordedCapture:RecordedWorkoutCapture?;private var recordedDrainUntil=Date.distantPast
    private var desiredOperatingMode:RingOperatingMode = .daily
    private var operatingModeDirty=true;private var nextOperatingModeAt=Date.distantPast
    private(set) var sportStartedAt:Date?
    private var liveSubscriptionActive=false;private var lastHistoryBytesLeft:UInt32?;private var lastHistoryRecordCount:Int?
    private var sleepAnalysisSchedule=RingSleepAnalysisSchedule();private var sleepAnalysisAttemptAt:Date?
    private var sleepAnalysisResult:UInt8?;private var sleepAnalysisError:String?;private var sleepAnalysisProgressAt:Date?
    private var historyPollTask:Task<Void,Never>?
    private var exerciseStep="idle";private var exerciseAttemptAt:Date?;private var exerciseFailure:JSONValue?
    private var commandReplies:[JSONValue]=[];private var exerciseMode:OuraFeatureStatus?;private var exerciseModeAt:Date?
    private var setupIssues:[String]=[]
    private var modeWriteSkips:[JSONValue]=[]
    private var manualControlPending=false
    private var exerciseLatest:OuraExerciseLatest?;private var exerciseLatestAt:Date?;private var exerciseReadCount=0;private var exerciseHrChangeCount=0;private var previousExerciseHrRaw:Int?
    private var notifyCount=0;private var lastNotifyAt:Date?;private var nextNotifySnapshotAt=Date.distantPast;private var lastLiveProcessingDelay:TimeInterval?;private var delayedLivePacketCount=0
    private var displaySupportedLivePacketCount=0;private var lastDisplaySupportedLiveAt:Date?;private var ibiValidityCounts:[Int:Int]=[:]
    @Published var batteryLevel:Int?;@Published var batteryAt:Date?
    @Published var batteryStatus="Batteria non ancora letta"
    private let diagnosticWriter:DiagnosticWriter?;private var batteryAttemptAt:Date?;private var batteryReplyHex:String?;private var batteryChargingProgressRaw:Int?
    private var lastLivePacketAt:Date?;private var lastValidLivePacketAt:Date?
    private var livePacketCount=0;private var validLivePacketCount=0;private var stateFilteredValidIbiCount=0;private var flagFilteredValidIbiCount=0
    @Published var spo2Status="SpO₂: configurazione da verificare"
    @Published private(set) var spo2CycleMinutes=1
    @Published var spo2ProbeActive=false
    private var spo2Probe:SpO2ProbeControl?
    private var spo2ProbeCounts:[String:Int]=[:];private var spo2ProbeSeen=Set<Data>()
    private var spo2ProbeLastStatus:OuraFeatureStatus?;private var spo2ProbeCompletedAt:Date?
    private var previousIdleTimerDisabled:Bool?
    private var spo2ProbeKey:String{"spo2.probe.\(logicalRing ?? "unbound")"}
    private var spo2Before:OuraFeatureStatus?;private var spo2After:OuraFeatureStatus?
    @Published var lastConnectionError:String?
    var onBattery:((OuraBattery,Date)->Void)?
    var onBluetoothActivity:(()->Void)?
    var onIdle:(()->Void)?
    var onLive:((OuraLive,Date)->Void)?;var onHistory:(()->Void)?;var onJournal:(()->Void)?
    var onRecordedStartResolved:((Bool)async throws->Void)?
    var historyDataDrained:Bool{lastHistoryBytesLeft==0 || (lastHistoryBytesLeft==nil && lastHistoryRecordCount==0)}
    var historyAligned:Bool{historyDataDrained && (sleepAnalysisSchedule.progress ?? 0)==0}
    var onRecordedPrepare:((Int)async throws->Void)?
    var logicalRingID:String?{logicalRing}
    private let statusJournalQueue=DispatchQueue(label:"HomePulse.status-journal",qos:.utility)
    private var central:CBCentralManager!;private var peripheral:CBPeripheral?
    private var writeCharacteristic:CBCharacteristic?;private var notifyCharacteristic:CBCharacteristic?
    private var connectionTimeout:Task<Void,Never>?;private var connectionFailure:String?
    private var systemReconnectPending=false
    private var reconnectWindow=RingReconnectWindow()
    private var recoveryScanning=false;private var recoveryCancellationPending=false
    private var automaticRecoveryCount=0
    private var nextConnectionCheckAt=Date.distantPast
    private var reconnectVerificationArmed=ProcessInfo.processInfo.arguments.contains("--verify-ring-reconnect-background")
    private var reconnectVerificationRequestedAt:Date?;private var reconnectVerificationRestoredAt:Date?
    private var lastHistoryReadAt:Date?
    private var reconnectTask:Task<Void,Never>?;private var reconnectGeneration=UUID();private var reconnectFailures=0;private var reconnectAt:Date?
    private var desired=false;private var authenticating=false;private var pairingAttempt=false
    private var foreground=true;private var chargeWakeDelay:TimeInterval?;private var waitingForChargeCheck=false
    private var logicalRing:String?;private var packetSession=UUID();private let packetJournal:PacketJournal
    private var continuation:CheckedContinuation<Data,Error>?
    private var responseMatch:((Data)->Bool)?;private var timeoutTask:Task<Void,Never>?
    private struct SportControl:Codable,Sendable{var restoreMode:UInt8;var pendingStop:Bool;var restoreLiveMode:UInt8?=nil;var restoreLiveSubscription:Bool?=nil;var startedAt:Date?=nil}
    private var sportKey:String{"sport.control.\(logicalRing ?? "unbound")"}
    private var nextHistoryAt=Date.distantPast;private var nextExerciseAt=Date.distantPast;private var nextBatteryAt=Date.distantPast;private var nextSpO2At=Date.distantPast
    private var pageRecords:[Data]?;private let store:EventStore
    init(store:EventStore,diagnosticsURL:URL?=nil){self.store=store;self.packetJournal=PacketJournal(store:store);self.diagnosticWriter=diagnosticsURL.map{DiagnosticWriter(url:$0)};super.init();logicalRing=UserDefaults.standard.string(forKey:"ringLogicalID");desired=UserDefaults.standard.bool(forKey:"ringWantsConnection");central=CBCentralManager(delegate:self,queue:.main,options:[CBCentralManagerOptionRestoreIdentifierKey:"com.familos.homepulse.central",CBCentralManagerOptionShowPowerAlertKey:true])}
    func configure(logicalRing:String){self.logicalRing=logicalRing;UserDefaults.standard.set(logicalRing,forKey:"ringLogicalID")}
    private func archiveStatus(_ value:String){
        let store=store
        statusJournalQueue.async{[weak self] in
            _ = try? store.append(kind:"device_status",payload:.object(["source":.string("iphone_bluetooth"),"status":.string(value)]))
            Task{@MainActor [weak self] in self?.onJournal?()}
        }
    }
    var hasOwnerKey:Bool {guard let id=logicalRing else{return false};return SecureStore.read("ring.\(id)")?.count==16}
    var hasPendingConnection:Bool{desired && !ready}
    func scan(){guard central.state == .poweredOn else{status="Attiva il Bluetooth sull’iPhone";return};guard hasOwnerKey else{status="Attendi l’associazione dell’anello da FamilOS";return};devices=[];central.scanForPeripherals(withServices:[CBUUID(string:OuraWire.service)],options:nil);status="Ricerca anello…";Task{try? await Task.sleep(nanoseconds:15_000_000_000);if !recoveryScanning{central.stopScan()}}}
    func connect(_ device:CBPeripheral,delay:TimeInterval=0,chargeCheck:Bool=false){
        guard hasOwnerKey else{status="Credenziale anello non ancora configurata";return}
        if !desired{desired=true;reconnectWindow.reset();UserDefaults.standard.set(true,forKey:"ringWantsConnection")}
        peripheral=device;device.delegate=self
        if connected{
            if !ready{reconnectWindow.requested(at:Date());if foreground && connectionTimeout==nil{watchConnection(device,delay:0)}}
            return
        }
        reconnectWindow.requested(at:Date(),delay:delay)
        if systemReconnectPending && device.state != .connecting{systemReconnectPending=false}
        if systemReconnectPending || device.state == .connecting{
            startRecoveryScan()
            status="Ricollegamento automatico gestito da iOS"
            if foreground{if connectionTimeout==nil{watchConnection(device,delay:delay)}}else{
                connectionTimeout?.cancel();connectionTimeout=nil;systemReconnectPending=true
            }
            writeBatteryDiagnostic();return
        }
        if device.state == .disconnecting{desired=true;peripheral=device;scheduleReconnect(after:5);return}
        cancelReconnect()
        connectionTimeout?.cancel();connectionFailure=nil
        waitingForChargeCheck=chargeCheck
        if !recoveryScanning{central.stopScan()}
        if UserDefaults.standard.string(forKey:"ringPeripheral") != device.identifier.uuidString{UserDefaults.standard.set(device.identifier.uuidString,forKey:"ringPeripheral")}
        var options:[String:Any]=[CBConnectPeripheralOptionNotifyOnDisconnectionKey:false,
                                 CBConnectPeripheralOptionEnableAutoReconnect:!chargeCheck]
        if delay>0{options[CBConnectPeripheralOptionStartDelayKey]=NSNumber(value:delay)}
        status=chargeCheck ? "Monitoraggio carica · prossimo controllo Bluetooth programmato":"Connessione…"
        // Even a peripheral connected system-wide must be connected locally
        // to this central before services and notifications can be used.
        central.connect(device,options:options)
        if !foreground && !chargeCheck{
            // The request and its optional start delay belong to CoreBluetooth.
            // It can complete without keeping our process awake.
            systemReconnectPending=true;status="Ricollegamento automatico gestito da iOS"
        }else{watchConnection(device,delay:delay)}
        startRecoveryScan();writeBatteryDiagnostic()
    }
    private func watchConnection(_ device:CBPeripheral,delay:TimeInterval){
        guard foreground else{return}
        connectionTimeout?.cancel()
        connectionTimeout=Task{[weak self] in
            try? await Task.sleep(nanoseconds:UInt64((delay+30)*1_000_000_000))
            guard !Task.isCancelled,let self,self.foreground,self.peripheral===device,!self.ready else{return}
            self.connectionTimeout=nil;self.restartPendingConnection(knownRingAdvertised:false)
        }
    }
    private func startRecoveryScan(){
        guard desired,!ready,central.state == .poweredOn,!recoveryScanning else{return}
        recoveryScanning=true
        central.scanForPeripherals(withServices:[CBUUID(string:OuraWire.service)],options:nil)
    }
    private func restartPendingConnection(knownRingAdvertised:Bool){
        guard desired,!ready,central.state == .poweredOn,let peripheral,
              reconnectWindow.reserveRestart(at:Date(),foreground:foreground,knownRingAdvertised:knownRingAdvertised) else{return}
        automaticRecoveryCount+=1;systemReconnectPending=false;cancelReconnect()
        connectionTimeout?.cancel();connectionTimeout=nil
        connectionFailure=nil;lastConnectionError=nil
        status="Recupero automatico del collegamento…";startRecoveryScan()
        if peripheral.state == .disconnected{connect(peripheral);return}
        recoveryCancellationPending=true
        central.cancelPeripheralConnection(peripheral)
        writeBatteryDiagnostic()
    }
    private func maintainConnection(){
        guard desired,!ready,central.state == .poweredOn,Date()>=nextConnectionCheckAt else{return}
        nextConnectionCheckAt=Date().addingTimeInterval(5)
        if peripheral==nil,let text=UserDefaults.standard.string(forKey:"ringPeripheral"),let id=UUID(uuidString:text){peripheral=central.retrievePeripherals(withIdentifiers:[id]).first;peripheral?.delegate=self}
        startRecoveryScan()
        guard !recoveryCancellationPending,let peripheral else{return}
        if foreground{restartPendingConnection(knownRingAdvertised:false)}
        if !recoveryCancellationPending,!connected,reconnectTask==nil{connect(peripheral)}
    }
    func setOperatingMode(_ mode:RingOperatingMode){
        guard desiredOperatingMode != mode else{return}
        desiredOperatingMode=mode;operatingModeDirty=true;nextOperatingModeAt = .distantPast
    }
    private func applyOperatingMode()async throws{
        guard !spo2ProbeActive else{return}
        let requested=desiredOperatingMode
        let forceKey="cardio.restoreDailyOnce"
        let force=try await store.perform{$0.load(Bool.self,key:forceKey) == true}
        if capabilities[3] != nil{
            let key=sportKey
            let saved=try await store.perform{$0.load(SportControl.self,key:key)}
            if force || requested != .workout || saved?.pendingStop == true{
                let actual=try OuraWire.featureStatus(await exchange(Data([0x2f,2,0x20,3]),tag:0x2f,extended:0x21),feature:3)
                if actual.mode==2 || saved != nil{
                    var control=saved ?? SportControl(restoreMode:1,pendingStop:true,restoreLiveMode:1,restoreLiveSubscription:false)
                    control.pendingStop=true;let pending=control
                    try await store.perform{try $0.save(pending,key:key)}
                    try await restoreSport(control)
                }
            }
            // Original automatic workout tracking is firmware-owned and distinct
            // from permanent REQUESTED recording. Keep its prerequisites in AUTO.
            if requested != .workout,(capabilities[3] ?? 0)>=2,capabilities[11] != nil{
                try await setFeatureMode(11,mode:1,operation:"Ripristino movimento automatico")
                try await setFeatureMode(3,mode:1,operation:"Ripristino attività automatica")
            }
        }
        if capabilities[2] != nil{
            let live=requested == .gymObservation
            try await setFeatureMode(2,mode:live ? 3:1,operation:"Modalità cardio ordinaria")
            try await setLiveSubscription(live)
        }
        if force{try await store.perform{try $0.save(false,key:forceKey)}}
        operatingModeDirty=desiredOperatingMode != requested
        nextOperatingModeAt=operatingModeDirty ? .distantPast:Date().addingTimeInterval(30)
    }
    func setForeground(_ active:Bool){
        let opened=active && !foreground
        foreground=active
        if !active{connectionTimeout?.cancel();connectionTimeout=nil}
        if !active,reconnectVerificationArmed,ready,let peripheral{
            reconnectVerificationArmed=false
            let prefix="--reconnect-verification-run="
            let run=ProcessInfo.processInfo.arguments.first(where:{$0.hasPrefix(prefix)}).map{String($0.dropFirst(prefix.count))} ?? "single-run"
            if UserDefaults.standard.string(forKey:"reconnectVerification.completedRun") != run{
                UserDefaults.standard.set(run,forKey:"reconnectVerification.completedRun")
                reconnectVerificationRequestedAt=Date();writeBatteryDiagnostic()
                central.cancelPeripheralConnection(peripheral)
            }
        }
        if opened{nextHistoryAt = .distantPast;nextBatteryAt = .distantPast;if ready{maintenance()}}
        if opened,desired,!connected,let peripheral,central.state == .poweredOn{connect(peripheral)}
        if active,waitingForChargeCheck,let peripheral{
            chargeWakeDelay=0
            if peripheral.state == .connecting{central.cancelPeripheralConnection(peripheral)}
        }else if !active{_ = scheduleChargingCheck()}
    }
    @discardableResult private func scheduleChargingCheck()->Bool{
        guard let delay=ChargeCheckPolicy.delay(foreground:foreground,desired:desired,ready:ready,busy:busy,progress:batteryChargingProgressRaw),let peripheral,peripheral.state == .connected else{return false}
        guard !waitingForChargeCheck else{return true}
        chargeWakeDelay=delay;waitingForChargeCheck=true
        status="Monitoraggio carica · preparo il prossimo controllo Bluetooth"
        writeBatteryDiagnostic();central.cancelPeripheralConnection(peripheral)
        return true
    }
    private func finishOperation(){busy=false;_ = scheduleChargingCheck();writeBatteryDiagnostic();onIdle?()}
    func disconnect(){reconnectWindow.reset();recoveryScanning=false;recoveryCancellationPending=false;central.stopScan();systemReconnectPending=false;cancelReconnect();reconnectFailures=0;connectionTimeout?.cancel();connectionFailure=nil;chargeWakeDelay=nil;waitingForChargeCheck=false;desired=false;UserDefaults.standard.set(false,forKey:"ringWantsConnection")
        guard let peripheral else{return}
        guard ready,!busy else{ready=false;central.cancelPeripheralConnection(peripheral);return}
        busy=true;Task{defer{ready=false;busy=false;central.cancelPeripheralConnection(peripheral)}
            try? OuraWire.ack(await exchange(Data([0x2f,3,0x22,2,1]),tag:0x2f,extended:0x23,seconds:3),extended:0x23,feature:2)
            try? OuraWire.ack(await exchange(Data([0x2f,3,0x26,2,0]),tag:0x2f,extended:0x27,seconds:3),extended:0x27,feature:2)
        }
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager){
        if central.state != .poweredOn {
            systemReconnectPending=false;recoveryScanning=false;recoveryCancellationPending=false;reconnectWindow.reset()
            connected=false;ready=false;busy=false;authenticating=false;packetSession=UUID()
            connectionTimeout?.cancel();connectionTimeout=nil;historyPollTask?.cancel();historyPollTask=nil
            writeCharacteristic=nil;notifyCharacteristic=nil
            failWaiter(AppError.message("Bluetooth non disponibile"))
            status=central.state == .unauthorized ? "Autorizza Bluetooth nelle impostazioni":"Bluetooth non disponibile";return
        }
        if desired,hasOwnerKey {
            if peripheral==nil,let text=UserDefaults.standard.string(forKey:"ringPeripheral"),let id=UUID(uuidString:text){peripheral=central.retrievePeripherals(withIdentifiers:[id]).first;peripheral?.delegate=self}
            if let peripheral{connect(peripheral)}
        }
    }
    func centralManager(_ central:CBCentralManager,willRestoreState dict:[String:Any]){
        logicalRing=UserDefaults.standard.string(forKey:"ringLogicalID")
        if let values=dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],let p=values.first {peripheral=p;p.delegate=self;desired=true;if p.state == .connected {connected=true;reconnectWindow.requested(at:Date());p.discoverServices([CBUUID(string:OuraWire.service)]);watchConnection(p,delay:0)}}
    }
    func centralManager(_ central:CBCentralManager,didDiscover peripheral:CBPeripheral,advertisementData:[String:Any],rssi RSSI:NSNumber){
        if !devices.contains(where:{$0.identifier==peripheral.identifier}){devices.append(peripheral)}
        guard desired,recoveryScanning,!ready,UserDefaults.standard.string(forKey:"ringPeripheral")==peripheral.identifier.uuidString else{return}
        self.peripheral=peripheral;peripheral.delegate=self
        if !recoveryCancellationPending{restartPendingConnection(knownRingAdvertised:true)}
        if !recoveryCancellationPending,!connected,reconnectTask==nil{connect(peripheral)}
    }
    func centralManager(_ central:CBCentralManager,didConnect peripheral:CBPeripheral){
        guard desired else{central.cancelPeripheralConnection(peripheral);return}
        systemReconnectPending=false;recoveryCancellationPending=false;reconnectWindow.reset();recoveryScanning=false;central.stopScan();cancelReconnect();reconnectFailures=0;connectionTimeout?.cancel();connectionFailure=nil;lastConnectionError=nil;waitingForChargeCheck=false;connected=true;ready=false;pairingAttempt=false;packetSession=UUID();packetJournal.reset();peripheral.delegate=self;reconnectWindow.requested(at:Date());peripheral.discoverServices([CBUUID(string:OuraWire.service)]);status="Verifica servizi anello…";watchConnection(peripheral,delay:0)
    }
    func centralManager(_ central:CBCentralManager,didFailToConnect peripheral:CBPeripheral,error:Error?){connectionFailure=error.map{"Connessione non riuscita: \($0.localizedDescription)"};lastConnectionError=connectionFailure;lost(failedToConnect:true)}
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral peripheral:CBPeripheral,error:Error?){lost()}
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral peripheral:CBPeripheral,timestamp:CFAbsoluteTime,isReconnecting:Bool,error:Error?){
        if isReconnecting && !desired{central.cancelPeripheralConnection(peripheral)}
        lost(systemReconnecting:isReconnecting)
    }
    private func lost(systemReconnecting:Bool=false,failedToConnect:Bool=false){
        let recovering=recoveryCancellationPending;recoveryCancellationPending=false
        systemReconnectPending=systemReconnecting && desired
        if desired{reconnectWindow.requested(at:Date())}else{reconnectWindow.reset()}
        historyPollTask?.cancel();historyPollTask=nil
        let scheduledDelay=chargeWakeDelay;chargeWakeDelay=nil;packetSession=UUID()
        connectionTimeout?.cancel();connectionTimeout=nil;connected=false;ready=false;writeCharacteristic=nil;notifyCharacteristic=nil;busy=false;authenticating=false
        failWaiter(AppError.message("Collegamento anello interrotto"));status=connectionFailure ?? "Anello scollegato"
        if recovering,desired,central.state == .poweredOn,let peripheral{
            systemReconnectPending=false;connect(peripheral,delay:1);return
        }
        startRecoveryScan()
        // iOS owns this pending reconnect even while the process is suspended.
        // An app timer must not cancel or duplicate the system's request.
        if systemReconnectPending,scheduledDelay==nil{
            cancelReconnect();waitingForChargeCheck=false;status="Ricollegamento automatico gestito da iOS";writeBatteryDiagnostic();return
        }
        if desired,central.state == .poweredOn,let peripheral{
            if let scheduledDelay,connectionFailure==nil{
                // Planned charging checks retain their OS-owned delayed request.
                systemReconnectPending=false
                connect(peripheral,delay:scheduledDelay,chargeCheck:scheduledDelay>0)
            }else{
                // A rejected connect can callback immediately, before an OS
                // start-delay takes effect. Never resubmit inside that callback.
                reconnectFailures=min(5,reconnectFailures+1);waitingForChargeCheck=false
                let delay=RingReconnectPolicy.delay(consecutiveFailures:reconnectFailures)
                if !foreground && !failedToConnect{
                    // Queue established-link recovery during this Bluetooth
                    // callback, before iOS suspends the app. A Task.sleep here
                    // can leave no native request registered at all.
                    connect(peripheral,delay:delay)
                }else{scheduleReconnect(after:delay)}
            }
        }else{waitingForChargeCheck=false}
    }
    private func cancelReconnect(){reconnectTask?.cancel();reconnectTask=nil;reconnectAt=nil;reconnectGeneration=UUID()}
    private func scheduleReconnect(after delay:TimeInterval){
        cancelReconnect();let generation=reconnectGeneration;reconnectAt=Date().addingTimeInterval(delay)
        reconnectTask=Task{[weak self] in
            try? await Task.sleep(nanoseconds:UInt64(delay*1_000_000_000))
            guard !Task.isCancelled,let self,self.reconnectGeneration==generation else{return}
            self.reconnectTask=nil;self.reconnectAt=nil
            guard self.desired,!self.connected,self.central.state == .poweredOn,let peripheral=self.peripheral else{return}
            self.connect(peripheral)
        }
        writeBatteryDiagnostic()
    }
    func peripheral(_ peripheral:CBPeripheral,didDiscoverServices error:Error?){guard error==nil,let service=peripheral.services?.first(where:{$0.uuid==CBUUID(string:OuraWire.service)})else{status="Servizio Oura non disponibile";return};peripheral.discoverCharacteristics([CBUUID(string:OuraWire.write),CBUUID(string:OuraWire.notify)],for:service)}
    func peripheral(_ peripheral:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:Error?){
        guard error==nil else{status="Caratteristiche Bluetooth non disponibili";return}
        writeCharacteristic=service.characteristics?.first{$0.uuid==CBUUID(string:OuraWire.write)}
        notifyCharacteristic=service.characteristics?.first{$0.uuid==CBUUID(string:OuraWire.notify)}
        guard writeCharacteristic != nil,let notifyCharacteristic else{status="Caratteristiche Oura mancanti";return}
        if notifyCharacteristic.isNotifying{Task{await handshake()}}else{peripheral.setNotifyValue(true,for:notifyCharacteristic)}
    }
    func peripheral(_ peripheral:CBPeripheral,didUpdateNotificationStateFor characteristic:CBCharacteristic,error:Error?){
        if error != nil {if !pairingAttempt {pairingAttempt=true;status="Conferma l’eventuale associazione richiesta da iOS";peripheral.readValue(for:characteristic)}else{status="Associazione Bluetooth non completata"};return}
        guard characteristic.isNotifying,!busy else{return};Task{await handshake()}
    }
    func peripheral(_ peripheral:CBPeripheral,didWriteValueFor characteristic:CBCharacteristic,error:Error?){if error != nil{failWaiter(AppError.message("Scrittura Bluetooth rifiutata"))}}
    func peripheral(_ peripheral:CBPeripheral,didUpdateValueFor characteristic:CBCharacteristic,error:Error?){
        if error != nil {failWaiter(AppError.message("Lettura Bluetooth rifiutata"));return}
        if pairingAttempt && !characteristic.isNotifying {peripheral.setNotifyValue(true,for:characteristic);return}
        guard let value=characteristic.value else{return}
        let receivedAt=Date();notifyCount+=1;lastNotifyAt=receivedAt
        if receivedAt>=nextNotifySnapshotAt{nextNotifySnapshotAt=receivedAt.addingTimeInterval(5);writeBatteryDiagnostic()}
        let session=packetSession
        packetJournal.ingest(Data(value),at:receivedAt,api:apiVersion,ring:logicalRing){[weak self] result in
            DispatchQueue.main.async{[weak self] in
                guard let self,self.packetSession==session else{return}
                if result.storageFailed{self.desired=false;self.packetSession=UUID();self.central.cancelPeripheralConnection(peripheral)}
                // History, battery and other notifications wake iOS too. Their
                // durable journal must not wait for a valid live heart sample
                // before using the short immediate-upload execution window.
                if !result.storageFailed{self.onBluetoothActivity?()}
                for frame in result.frames{self.receive(frame,at:result.at)}
                self.onJournal?()
                if let error=result.error{self.status=error;self.failWaiter(AppError.message(error))}
                self.maintenance()
            }
        }
    }
    private func receive(_ frame:Data,at receivedAt:Date){
        let b=[UInt8](frame)
        if recordedCapture != nil,b.first.map({$0>=0x41}) == true{recordedCapture?.note(frame,at:receivedAt)}
        if spo2ProbeActive,let tag=b.first,[0x6e,0x6f,0x70,0x78,0x7b].contains(Int(tag)),spo2ProbeSeen.insert(frame).inserted{
            spo2ProbeCounts[String(format:"%02x",tag),default:0]+=1;writeBatteryDiagnostic()
        }
        if b.count>=5,b[0]==0x2f,Int(b[1])+2==b.count,[0x23,0x27,0x2a].contains(b[2]),[2,3,4].contains(b[3]){
            commandReplies.append(.object(["at":.number(receivedAt.timeIntervalSince1970),"step":.string(exerciseStep),"feature":.number(Double(b[3])),"reply":.number(Double(b[2])),"result_raw":.number(Double(b[4])),"frame_bytes":.number(Double(b.count)),"prefix_hex":.string(Data(frame.prefix(5)).hex)]))
            if commandReplies.count>16{commandReplies.removeFirst(commandReplies.count-16)}
            writeBatteryDiagnostic()
        }
        if b.count>=8,b[0]==0x2f,Int(b[1])+2==b.count,b[2]==0x21,b[3]==3{
            // Preserve unknown status values in technical evidence without promoting them to a measurement.
            exerciseMode=OuraFeatureStatus(mode:Int(b[4]),flags:Int(b[5]),state:Int(b[6]),result:Int(b[7]));exerciseModeAt=receivedAt;writeBatteryDiagnostic()
        }
        if b.first==0x0d,ready {
            batteryReplyHex=Data(frame.prefix(5)).hex
            do{let value=try OuraWire.battery(frame);let at=receivedAt;batteryLevel=value.level;batteryAt=at;batteryChargingProgressRaw=value.chargingProgressRaw;batteryStatus="Batteria ricevuta: \(value.level)%";onBattery?(value,at)}
            catch{batteryStatus=error.localizedDescription}
            writeBatteryDiagnostic()
        }
        if b.count>=3,b[0]==0x2f,b[2]==0x28,b.count>=4,b[3]==2,ready,!apiVersion.isEmpty {
            livePacketCount+=1;lastLivePacketAt=receivedAt
            let delay=max(0,Date().timeIntervalSince(receivedAt));lastLiveProcessingDelay=delay;if delay>2{delayedLivePacketCount+=1}
            if let live=try? OuraWire.live(frame,api:apiVersion){
                ibiValidityCounts[live.validity,default:0]+=1
                if b.count>=10{
                    let ibi=Int(b[8])|((Int(b[9])&15)<<8)
                    if live.validity==1,ibi>0,ibi<=2000{
                        if live.state != 2{stateFilteredValidIbiCount+=1}
                        else if live.flags&1==0{flagFilteredValidIbiCount+=1}
                    }
                }
                if let bpm=live.bpm{
                    validLivePacketCount+=1;lastValidLivePacketAt=receivedAt
                    if OuraWire.displaySupported(bpm){displaySupportedLivePacketCount+=1;lastDisplaySupportedLiveAt=receivedAt}
                };onLive?(live,receivedAt)
            }
            writeBatteryDiagnostic()
            return
        }
        if pageRecords != nil,let first=b.first,first>=0x41 {pageRecords?.append(frame);return}
        if b.count>=3,b[0]==0x2f,b[2]==0x2f {failWaiter(AppError.message("Autenticazione anello richiesta o rifiutata"));return}
        if b.count==3,b[0]==0x30 {failWaiter(AppError.message("Comando non supportato dal firmware"));return}
        if responseMatch?(frame)==true {let c=continuation;continuation=nil;responseMatch=nil;timeoutTask?.cancel();timeoutTask=nil;c?.resume(returning:frame)}
    }
    private func failWaiter(_ error:Error){let c=continuation;continuation=nil;responseMatch=nil;timeoutTask?.cancel();timeoutTask=nil;c?.resume(throwing:error)}
    private func exchange(_ request:Data,tag:UInt8,extended:UInt8?=nil,seconds:Double=15) async throws->Data {
        guard continuation==nil,let peripheral,peripheral.state == .connected,let characteristic=writeCharacteristic else{throw AppError.message("Anello occupato o scollegato")}
        return try await withCheckedThrowingContinuation{c in
            continuation=c;responseMatch={d in let b=[UInt8](d);return b.first==tag && (extended==nil || b.count>=3 && b[2]==extended!)}
            timeoutTask=Task{try? await Task.sleep(nanoseconds:UInt64(seconds*1_000_000_000));if !Task.isCancelled{failWaiter(AppError.message("Conferma anello non ricevuta"))}}
            peripheral.writeValue(request,for:characteristic,type:.withResponse)
        }
    }
    private func handshake() async {guard !busy else{return};busy=true;setupIssues=[];exerciseStep="handshake";defer{authenticating=false;finishOperation()}
        do{
            status="Lettura firmware…";apiVersion=try OuraWire.firmware(await exchange(Data([8,3,0,0,0]),tag:9))
            var caps:[Int:Int]=[:];var totalPages:Int?
            for page in 0..<16 {
                let result=try OuraWire.capabilities(await exchange(Data([0x2f,2,1,UInt8(page)]),tag:0x2f,extended:2))
                if let totalPages,totalPages != result.0{throw AppError.message("Inventario capacità cambiato durante la lettura")}
                totalPages=result.0
                for(k,v)in result.1{if let old=caps[k],old != v{throw AppError.message("Versioni capacità incoerenti")};caps[k]=v}
                if page+1>=result.0{break}
            }
            capabilities=caps
            guard let logicalRing,let key=SecureStore.read("ring.\(logicalRing)"),key.count==16 else{throw AppError.message("Associa l’anello tramite FamilOS; nessun reset richiesto")}
            authenticating=true;status="Autenticazione del proprietario…"
            let nonceFrame=try OuraWire.complete(await exchange(Data([0x2f,1,0x2b]),tag:0x2f,extended:0x2c),minimum:18,tag:0x2f,extended:0x2c)
            guard nonceFrame.count==18 else{throw AppError.message("Nonce anello non valido")}
            let encrypted=try OuraWire.cipher(key:key,nonce:Data(nonceFrame[3..<18]))
            let answer=try OuraWire.complete(await exchange(Data([0x2f,17,0x2d])+encrypted,tag:0x2f,extended:0x2e),minimum:4,tag:0x2f,extended:0x2e)
            guard answer[3]==0 else{throw AppError.message("Credenziale anello rifiutata; nessun reset eseguito")}
            // Authenticated transport remains usable even if an optional feature
            // rejects setup. Keep its error visible and its pending stop durable.
            authenticating=false;ready=true
            reconnectWindow.reset();recoveryScanning=false;central.stopScan()
            if reconnectVerificationRequestedAt != nil{reconnectVerificationRestoredAt=Date()}
            let sportKey=sportKey
            exerciseStep="handshake_restore"
            let control=try await store.perform({$0.load(SportControl.self,key:sportKey)})
            manualControlPending=control != nil
            sportStartedAt=control?.startedAt
            recordedWorkoutProbeActive=control?.restoreLiveMode != nil && control?.pendingStop == false
            if recordedWorkoutProbeActive,recordedCapture==nil{
                recordedCapture=RecordedWorkoutCapture();recordedCapture?.phase="recording";recordedCapture?.countComplete=false
                recordedHistorySummary="Raccolta ripresa · riferimento iniziale da verificare"
            }
            if let control,control.pendingStop {
                do{try await restoreSport(control)}catch{exerciseStatus=error.localizedDescription;setupIssues.append(error.localizedDescription)}
            }
            if caps[3] != nil{
                do{
                    let actual=try OuraWire.featureStatus(await exchange(Data([0x2f,2,0x20,3]),tag:0x2f,extended:0x21),feature:3)
                    exerciseMode=actual;exerciseModeAt=Date()
                    if actual.mode==2{try await onRecordedStartResolved?(true)}
                    else if [0,1].contains(actual.mode){recordedWorkoutProbeActive=false;try await onRecordedStartResolved?(false)}
                }catch{setupIssues.append("Stato avvio cardio da verificare")}
            }
            exerciseStep="handshake_spo2"
            let probeKey=spo2ProbeKey
            spo2Probe=try await store.perform{$0.load(SpO2ProbeControl.self,key:probeKey)};spo2ProbeActive=spo2Probe != nil
            do{if spo2Probe != nil{try await maintainSpO2Probe()}else{try await configureAutomaticSpO2()}}catch{spo2Status="SpO₂: ripristino o configurazione rinviati";nextSpO2At=Date().addingTimeInterval(15)}
            exerciseStep="handshake_daily_mode"
            do{try await applyOperatingMode()}catch{setupIssues.append(error.localizedDescription);operatingModeDirty=true;nextOperatingModeAt=Date().addingTimeInterval(10)}
            exerciseStep="connected";status="Collegato · raccolta automatica nell’anello"
            nextBatteryAt=Date().addingTimeInterval(60)
            do{try await batteryRead();nextBatteryAt=Date().addingTimeInterval(15)}catch{status="Lettura batteria rinviata"}
            let more=try await historyPages(maxPages:32);scheduleHistory(more:more,regular:60)
            if !setupIssues.isEmpty{status="Collegato · "+setupIssues.joined(separator:"; ")}
        }catch{status=error.localizedDescription}
    }
    private func setFeatureMode(_ feature:UInt8,mode:UInt8,operation:String)async throws{
        guard capabilities[Int(feature)] != nil else{throw AppError.message(operation+": funzione non pubblicizzata dall’anello")}
        let current=try await exchange(Data([0x2f,2,0x20,feature]),tag:0x2f,extended:0x21)
        if try !OuraWire.modeChangeNeeded(current,feature:feature,desired:mode){
            modeWriteSkips.append(.object(["at":.number(Date().timeIntervalSince1970),"step":.string(exerciseStep),"feature":.number(Double(feature)),"mode":.number(Double(mode))]))
            if modeWriteSkips.count>8{modeWriteSkips.removeFirst(modeWriteSkips.count-8)}
            writeBatteryDiagnostic();return
        }
        try OuraWire.ack(await exchange(Data([0x2f,3,0x22,feature,mode]),tag:0x2f,extended:0x23),extended:0x23,feature:feature,operation:operation)
    }
    private func setLiveSubscription(_ enabled:Bool)async throws{
        try OuraWire.ack(await exchange(Data([0x2f,3,0x26,2,enabled ? 2:0]),tag:0x2f,extended:0x27),extended:0x27,feature:2,operation:"Configurazione ricezione cardio")
        liveSubscriptionActive=enabled
    }
    private func configureAutomaticSpO2()async throws{
        guard spo2Probe==nil else{try await maintainSpO2Probe();return}
        guard let version=capabilities[4] else{spo2Status="SpO₂: funzione non pubblicizzata dal firmware";nextSpO2At=Date.distantFuture;return}
        let before=try OuraWire.featureStatus(await exchange(Data([0x2f,2,0x20,4]),tag:0x2f,extended:0x21),feature:4)
        spo2Before=before;let key="spo2.parameters.\(logicalRing ?? "unbound")"
        let cycleKey="spo2.cycle.\(logicalRing ?? "unbound")"
        let savedCycle=try await store.perform{$0.load(Int.self,key:cycleKey)}
        spo2CycleMinutes=[1,5,15].contains(savedCycle ?? 1) ? (savedCycle ?? 1):1
        if before.mode != 1{try OuraWire.ack(await exchange(Data([0x2f,3,0x22,4,1]),tag:0x2f,extended:0x23),extended:0x23,feature:4)}
        if let parameters=OuraWire.spo2AutomaticParameters(capabilityVersion:version,cycleMinutes:spo2CycleMinutes){
            let desired=parameters.hex,cached=try await store.perform{$0.load(String.self,key:key)}
            if cached != desired{
                try OuraWire.ack(await exchange(parameters,tag:0x2f,extended:0x2a),extended:0x2a,feature:4)
                try await store.perform{try $0.save(desired,key:key)}
            }
        }
        let after=try OuraWire.featureStatus(await exchange(Data([0x2f,2,0x20,4]),tag:0x2f,extended:0x21),feature:4)
        spo2After=after
        guard after.mode==1 else{throw AppError.message("Modalità SpO₂ automatica non confermata")}
        spo2Status=OuraWire.spo2AutomaticParameters(capabilityVersion:version,cycleMinutes:spo2CycleMinutes) == nil ? "SpO₂ automatica attiva · parametri del firmware":(spo2CycleMinutes==1 ? "SpO₂ automatica · parametri standard Oura":"SpO₂ automatica · parametri sperimentali")
        nextSpO2At=Date().addingTimeInterval(300);writeBatteryDiagnostic()
    }
    func refreshSpO2()async{guard ready,!busy else{return};busy=true;defer{finishOperation()};do{try await configureAutomaticSpO2()}catch{spo2Status="SpO₂: configurazione rinviata";nextSpO2At=Date().addingTimeInterval(60)}}
    func setSpO2Cycle(_ minutes:Int)async{
        guard [1,5,15].contains(minutes) else{return}
        let key="spo2.cycle.\(logicalRing ?? "unbound")"
        do{try await store.perform{try $0.save(minutes,key:key)};spo2CycleMinutes=minutes;nextSpO2At=Date.distantPast;await refreshSpO2()}
        catch{spo2Status="Ciclo SpO₂ non salvato: riprova"}
    }
    func startSpO2Probe()async throws {
        guard ready,!busy,capabilities[4] != nil,spo2Probe==nil,!manualControlPending else{throw AppError.message("Per la prova SpO₂ termina prima la registrazione cardio e attendi il collegamento")}
        busy=true;defer{finishOperation()}
        let oxygen=try OuraWire.featureStatus(await exchange(Data([0x2f,2,0x20,4]),tag:0x2f,extended:0x21),feature:4)
        let live=try OuraWire.featureStatus(await exchange(Data([0x2f,2,0x20,2]),tag:0x2f,extended:0x21),feature:2)
        guard [0,1].contains(oxygen.mode),[0,1,3].contains(live.mode) else{throw AppError.message("Una misura è già attiva nell’anello")}
        guard !(try await historyPages(maxPages:8)) else{throw AppError.message("Recupero dello storico in corso: riprova fra un momento")}
        let key=spo2ProbeKey
        var control=SpO2ProbeControl(restoreMode:UInt8(oxygen.mode),restoreLiveMode:UInt8(live.mode),restoreSubscription:liveSubscriptionActive,restoreAt:Date().addingTimeInterval(360))
        try await store.perform{[control] in try $0.save(control,key:key)}
        do {
            // Persist restoration intent before any configuration mutation.
            try await configureAutomaticSpO2()
            spo2Probe=control;spo2ProbeActive=true;spo2ProbeCounts=[:];spo2ProbeSeen=[];spo2ProbeCompletedAt=nil
            try await setFeatureMode(2,mode:1,operation:"Preparazione prova SpO₂");try await setLiveSubscription(false)
            try await setFeatureMode(4,mode:2,operation:"Richiesta misura SpO₂")
            control.requestedAt=Date();control.restoreAt=Date().addingTimeInterval(360);control.restoring=false
            let saved=control;try await store.perform{try $0.save(saved,key:key)};spo2Probe=control
            previousIdleTimerDisabled=UIApplication.shared.isIdleTimerDisabled;UIApplication.shared.isIdleTimerDisabled=true
            spo2Status="Prova SpO₂ avviata · resta fermo per sei minuti"
            nextSpO2At=Date();nextHistoryAt=Date();writeBatteryDiagnostic()
        }catch{spo2Probe=control;spo2ProbeActive=true;try? await restoreSpO2Probe();throw error}
    }
    private func maintainSpO2Probe()async throws {
        guard let control=spo2Probe else{return}
        if control.mustRestore(at:Date()){try await restoreSpO2Probe();return}
        let state=try OuraWire.featureStatus(await exchange(Data([0x2f,2,0x20,4]),tag:0x2f,extended:0x21),feature:4)
        spo2ProbeLastStatus=state;spo2After=state
        spo2Status="Prova SpO₂ · \(Int(max(0,control.restoreAt.timeIntervalSinceNow))) s rimanenti"
        nextSpO2At=Date().addingTimeInterval(15);writeBatteryDiagnostic()
    }
    private func restoreSpO2Probe()async throws {
        guard var control=spo2Probe else{return};control.restoring=true;spo2Probe=control
        let key=spo2ProbeKey,saved=control;try await store.perform{try $0.save(saved,key:key)}
        try await setFeatureMode(4,mode:0,operation:"Arresto misura SpO₂")
        try await setFeatureMode(4,mode:control.restoreMode,operation:"Ripristino SpO₂")
        try await setFeatureMode(2,mode:control.restoreLiveMode,operation:"Ripristino battito dopo SpO₂")
        try await setLiveSubscription(control.restoreSubscription)
        let restored=try OuraWire.featureStatus(await exchange(Data([0x2f,2,0x20,4]),tag:0x2f,extended:0x21),feature:4)
        guard restored.mode==Int(control.restoreMode) else{throw AppError.message("Ripristino SpO₂ da confermare")};spo2After=restored
        try await store.perform{try $0.save(Optional<SpO2ProbeControl>.none,key:key)}
        spo2Probe=nil;spo2ProbeActive=false;spo2ProbeCompletedAt=Date()
        UIApplication.shared.isIdleTimerDisabled=previousIdleTimerDisabled ?? false;previousIdleTimerDisabled=nil
        spo2Status="Prova conclusa · verifica dei nuovi record SpO₂";nextSpO2At=Date().addingTimeInterval(300);nextHistoryAt=Date()
        writeBatteryDiagnostic()
    }
    func stopSpO2Probe()async {
        guard var control=spo2Probe else{return}
        // Cancellation must survive a busy transfer or an interrupted link.
        control.restoring=true;spo2Probe=control;let key=spo2ProbeKey,saved=control
        do{try await store.perform{try $0.save(saved,key:key)}}catch{spo2Status="Arresto SpO₂ non salvato: riprova";return}
        spo2Status="Arresto prova SpO₂ e ripristino battito…";nextSpO2At=Date.distantPast
        guard ready,!busy else{writeBatteryDiagnostic();return}
        busy=true;defer{finishOperation()}
        do{try await restoreSpO2Probe()}catch{spo2Status="Ripristino SpO₂ da riprovare";nextSpO2At=Date().addingTimeInterval(10)}
    }
    func downloadHistory()async{guard ready,!busy else{return};busy=true;defer{finishOperation()};do{let more=try await historyPages(maxPages:32);scheduleHistory(more:more,regular:60)}catch{status=error.localizedDescription;nextHistoryAt=Date().addingTimeInterval(60)}}
    private func scheduleHistory(more:Bool,regular:TimeInterval){
        historyPollTask?.cancel();historyPollTask=nil
        let delay=sleepAnalysisSchedule.historyDelay(more:more,regular:regular,at:Date())
        nextHistoryAt=Date().addingTimeInterval(delay)
        guard more,(sleepAnalysisSchedule.progress ?? 0)>0 else{return}
        historyPollTask=Task{[weak self] in
            try? await Task.sleep(nanoseconds:UInt64(delay*1_000_000_000))
            guard !Task.isCancelled,let self else{return}
            self.historyPollTask=nil;self.maintenance()
        }
    }
    private func checkSleepAnalysisIfDue()async{
        guard sleepAnalysisSchedule.reserveCheck(at:Date()) else{return}
        sleepAnalysisAttemptAt=Date();sleepAnalysisResult=nil;sleepAnalysisError=nil
        do{
            let result=try OuraWire.sleepAnalysisResult(await exchange(OuraWire.checkSleepAnalysisRequest,tag:0x29,seconds:8))
            sleepAnalysisResult=result
            if result != 0{sleepAnalysisError="Verifica sonno rinviata (esito \(result))";sleepAnalysisSchedule.checkFailed(at:Date())}
        }catch{sleepAnalysisError=error.localizedDescription;sleepAnalysisSchedule.checkFailed(at:Date())}
        // A rejected optional sleep check must never prevent historical data,
        // recorded cardio, or unsent packets from reaching the server.
        writeBatteryDiagnostic()
    }
    private func historyPages(maxPages:Int)async throws->Bool{
        lastHistoryReadAt=Date()
        await checkSleepAnalysisIfDue()
        let key="history.cursor.\(logicalRing ?? peripheral?.identifier.uuidString ?? "unknown")"
        var cursor=try await store.perform{$0.load(UInt32.self,key:key) ?? 0}
        for _ in 0..<maxPages {
            let requestMax:UInt8=(recordedWorkoutProbeActive || recordedCapture?.phase=="baseline" || Date()<recordedDrainUntil) ? 255:64
            pageRecords=[]
            let reply:Data
            do{reply=try await exchange(OuraWire.historyRequest(cursor:cursor,max:requestMax),tag:0x11,seconds:25)}catch{pageRecords=nil;throw error}
            let records=pageRecords ?? [];pageRecords=nil
            let summary=try OuraWire.historySummary(reply,received:records.count,requestedMax:requestMax)
            var next=cursor,previous=cursor
            for record in records {let value=try OuraWire.cursor(record);guard value>=previous,value<UInt32.max else{throw AppError.message("Cursore storico inatteso")};previous=value;next=value+1}
            guard records.isEmpty || next>cursor else{throw AppError.message("Storico senza avanzamento")}
            let nextCursor=next,api=apiVersion,ring=logicalRing
            try await store.perform{try $0.archiveHistory(frames:records,nextCursor:nextCursor,key:key,api:api,ring:ring)}
            if !records.isEmpty{onHistory?()};onJournal?();cursor=next
            lastHistoryBytesLeft=summary.bytesLeft
            lastHistoryRecordCount=records.count
            sleepAnalysisSchedule.observe(progress:summary.sleepAnalysisProgress,at:Date());sleepAnalysisProgressAt=Date()
            if recordedCapture != nil{
                recordedCapture?.pages+=1;recordedCapture?.lastPageAt=Date();recordedCapture?.bytesLeft=lastHistoryBytesLeft
                if let capture=recordedCapture{recordedHistorySummary="\(capture.recordingTraceCount) tracce cardio · \(capture.recordingAcmCount) record movimento acquisiti durante la prova"}
                writeBatteryDiagnostic()
            }
            if summary.analysisInProgress && summary.dataDrained{status="Collegato · elaborazione sonno nell’anello";writeBatteryDiagnostic();return true}
            if summary.dataDrained{status="Collegato · storico aggiornato";return false}
            if records.isEmpty{status="Collegato · recupero dello storico in corso";return true}
        }
        status="Collegato · recupero dello storico in corso";return true
    }
    func maintenance(){
        maintainConnection()
        let now=Date()
        if scheduleChargingCheck(){return}
        let modeDue=operatingModeDirty && now>=nextOperatingModeAt
        let historyDue=now>=nextHistoryAt,exerciseDue=now>=nextExerciseAt && capabilities[3] != nil,batteryDue=now>=nextBatteryAt,spo2Due=now>=nextSpO2At
        guard ready,!busy,modeDue || historyDue || exerciseDue || batteryDue || spo2Due else{return}
        if spo2Due{nextSpO2At=now.addingTimeInterval(spo2ProbeActive ? 60:3600)}
        nextExerciseAt=ExercisePolling.nextDeadline(previous:nextExerciseAt,now:now,due:exerciseDue,manualControlPending:manualControlPending)
        let intensive=manualControlPending || spo2ProbeActive || now<recordedDrainUntil
        let historyInterval=RingSyncPolicy.interval(foreground:foreground,recording:intensive,charging:RingChargeState(progress:batteryChargingProgressRaw ?? -1)?.isCharging == true)
        if exerciseDue && !intensive{nextExerciseAt=now.addingTimeInterval(900)}
        if historyDue{nextHistoryAt=now.addingTimeInterval(historyInterval)}
        if batteryDue{nextBatteryAt=now.addingTimeInterval(60)}
        busy=true
        Task{defer{finishOperation()}
            if modeDue{do{try await applyOperatingMode()}catch{operatingModeDirty=true;nextOperatingModeAt=Date().addingTimeInterval(10);status="Ripristino modalità ordinaria da completare"}}
            if spo2Due{do{try await configureAutomaticSpO2()}catch{spo2Status="SpO₂: configurazione rinviata"}}
            if batteryDue{do{try await batteryRead();nextBatteryAt=Date().addingTimeInterval(RingSyncPolicy.batteryInterval(charging:RingChargeState(progress:batteryChargingProgressRaw ?? -1)?.isCharging == true))}catch{status="Lettura batteria rinviata"}}
            if exerciseDue{do{try await exerciseRead()}catch{status="Lettura cardio attività rinviata"}}
            if historyDue{do{let more=try await historyPages(maxPages:manualControlPending ? 2:32);scheduleHistory(more:more,regular:historyInterval)}catch{status=error.localizedDescription}}
        }
    }
    func refreshBattery()async{
        guard ready else{return};nextBatteryAt=Date.distantPast
        guard !busy else{return};busy=true;defer{finishOperation()}
        do{try await batteryRead();nextBatteryAt=Date().addingTimeInterval(15)}catch{status="Lettura batteria da riprovare";nextBatteryAt=Date().addingTimeInterval(10)}
    }
    private func batteryRead()async throws{
        batteryAttemptAt=Date();batteryStatus="Lettura batteria in corso…";writeBatteryDiagnostic()
        do{_ = try OuraWire.battery(await exchange(Data([0x0c,0]),tag:0x0d,seconds:8))}
        catch{batteryStatus=error.localizedDescription;writeBatteryDiagnostic();throw error}
    }
    private func writeBatteryDiagnostic(){
        guard let diagnosticWriter else{return}
        // Snapshot only; encoding and protected atomic file I/O run off-main.
        var value:[String:JSONValue]=["at":.number(Date().timeIntervalSince1970),"status":.string(batteryStatus),"ring_status":.string(status),"connected":.bool(connected),"ready":.bool(ready),"busy":.bool(busy),"foreground":.bool(foreground),"waiting_for_charge_check":.bool(waitingForChargeCheck),"bluetooth_state":.number(Double(central?.state.rawValue ?? -1)),"peripheral_state":.number(Double(peripheral?.state.rawValue ?? -1))]
        value["operating_mode"] = .string(desiredOperatingMode.rawValue)
        value["system_reconnect_pending"] = .bool(systemReconnectPending)
        value["recovery_scanning"] = .bool(recoveryScanning)
        value["automatic_recovery_count"] = .number(Double(automaticRecoveryCount))
        if let at=reconnectWindow.startedAt{value["connection_pending_since"] = .number(at.timeIntervalSince1970)}
        if let at=reconnectVerificationRequestedAt{value["reconnect_verification_requested_at"] = .number(at.timeIntervalSince1970)}
        if let at=reconnectVerificationRestoredAt{value["reconnect_verification_restored_at"] = .number(at.timeIntervalSince1970)}
        value["next_history_check_at"] = .number(nextHistoryAt.timeIntervalSince1970)
        if let lastHistoryReadAt{value["last_history_attempt_at"] = .number(lastHistoryReadAt.timeIntervalSince1970)}
        value["operating_mode_pending"] = .bool(operatingModeDirty)
        value["requested_workout_active"] = .bool(recordedWorkoutProbeActive)
        if let batteryAt{value["battery_read_at"] = .number(batteryAt.timeIntervalSince1970)}
        if let at=sleepAnalysisAttemptAt{value["sleep_analysis_check_at"] = .number(at.timeIntervalSince1970)}
        if let result=sleepAnalysisResult{value["sleep_analysis_check_result_raw"] = .number(Double(result))}
        if let error=sleepAnalysisError{value["sleep_analysis_check_error"] = .string(error)}
        if let progress=sleepAnalysisSchedule.progress{value["sleep_analysis_progress_raw"] = .number(Double(progress))}
        if let at=sleepAnalysisProgressAt{value["sleep_analysis_progress_at"] = .number(at.timeIntervalSince1970)}
        value["sleep_analysis_check_forced"] = .bool(false)
        value["history_data_drained"] = .bool(historyDataDrained)
        value["history_aligned"] = .bool(historyAligned)
        if let lastLivePacketAt{value["last_live_packet_at"] = .number(lastLivePacketAt.timeIntervalSince1970)}
        if let lastValidLivePacketAt{value["last_valid_live_packet_at"] = .number(lastValidLivePacketAt.timeIntervalSince1970)}
        if let spo2Before{value["spo2_mode_before"] = .number(Double(spo2Before.mode))}
        value["spo2_probe_active"] = .bool(spo2ProbeActive)
        value["spo2_cycle_minutes_requested"] = .number(Double(spo2CycleMinutes))
        value["spo2_probe_record_counts"] = .object(spo2ProbeCounts.mapValues{.number(Double($0))})
        if let probe=spo2Probe {
            value["spo2_probe_restore_at"] = .number(probe.restoreAt.timeIntervalSince1970)
            if let at=probe.requestedAt{value["spo2_probe_requested_at"] = .number(at.timeIntervalSince1970)}
        }
        if let at=spo2ProbeCompletedAt{value["spo2_probe_completed_at"] = .number(at.timeIntervalSince1970)}
        if let spo2After{value["spo2_mode"] = .number(Double(spo2After.mode));value["spo2_state_raw"] = .number(Double(spo2After.state));value["spo2_result_raw"] = .number(Double(spo2After.result))}
        if let batteryAttemptAt{value["attempt_at"] = .number(batteryAttemptAt.timeIntervalSince1970)}
        if let batteryReplyHex{value["battery_reply_hex"] = .string(batteryReplyHex)}
        if let batteryLevel{value["battery_percentage"] = .number(Double(batteryLevel))}
        if let batteryChargingProgressRaw{value["charging_progress_raw"] = .number(Double(batteryChargingProgressRaw))}
        value["reconnect_failures"] = .number(Double(reconnectFailures))
        value["live_packet_count"] = .number(Double(livePacketCount))
        value["valid_live_packet_count"] = .number(Double(validLivePacketCount))
        value["valid_ibi_filtered_by_state_count"] = .number(Double(stateFilteredValidIbiCount))
        value["valid_ibi_filtered_by_flag_count"] = .number(Double(flagFilteredValidIbiCount))
        value["display_supported_live_packet_count"] = .number(Double(displaySupportedLivePacketCount))
        value["live_ibi_validity_counts"] = .object(Dictionary(uniqueKeysWithValues:ibiValidityCounts.map{(String($0.key),.number(Double($0.value)))}))
        value["notify_count"] = .number(Double(notifyCount));value["delayed_live_packet_count"] = .number(Double(delayedLivePacketCount))
        if let lastNotifyAt{value["last_notify_at"] = .number(lastNotifyAt.timeIntervalSince1970)}
        if let lastLiveProcessingDelay{value["last_live_processing_delay_ms"] = .number(lastLiveProcessingDelay*1000)}
        if let lastDisplaySupportedLiveAt{value["last_display_supported_live_at"] = .number(lastDisplaySupportedLiveAt.timeIntervalSince1970)}
        value["manual_exercise_control_pending"] = .bool(manualControlPending)
        value["recorded_workout_probe_active"] = .bool(recordedWorkoutProbeActive)
        value["live_subscription_active"] = .bool(liveSubscriptionActive)
        if let recordedCapture{value["recorded_workout_capture"] = recordedCapture.diagnostic}
        value["exercise_latest_read_count"] = .number(Double(exerciseReadCount));value["exercise_latest_hr_change_count"] = .number(Double(exerciseHrChangeCount))
        if let exerciseLatestAt{value["exercise_latest_read_at"] = .number(exerciseLatestAt.timeIntervalSince1970)}
        if let exerciseLatest{
            value["exercise_latest_result_raw"] = .number(Double(exerciseLatest.result))
            if let flags=exerciseLatest.flags{value["exercise_latest_flags_raw"] = .number(Double(flags))}
            if let state=exerciseLatest.state{value["exercise_latest_state_raw"] = .number(Double(state))}
            if let age=exerciseLatest.ageRaw{value["exercise_latest_age_raw"] = .number(Double(age))}
            if let quality=exerciseLatest.qualityRaw{value["exercise_latest_quality_raw"] = .number(Double(quality))}
            value["exercise_latest_last_hr_nonzero"] = .bool(exerciseLatest.result==0 && (exerciseLatest.lastHrRaw ?? 0)>0)
        }
        value["exercise_step"] = .string(exerciseStep)
        value["command_replies"] = .array(commandReplies)
        value["setup_issues"] = .array(setupIssues.map{.string($0)})
        value["mode_write_skips"] = .array(modeWriteSkips)
        if let exerciseAttemptAt{value["exercise_attempt_at"] = .number(exerciseAttemptAt.timeIntervalSince1970)}
        if let exerciseFailure{value["exercise_failure"] = exerciseFailure}
        if let exerciseMode{
            value["exercise_mode"] = .number(Double(exerciseMode.mode));value["exercise_state_raw"] = .number(Double(exerciseMode.state));value["exercise_status_result_raw"] = .number(Double(exerciseMode.result))
        }
        if let exerciseModeAt{value["exercise_status_at"] = .number(exerciseModeAt.timeIntervalSince1970)}
        if let reconnectAt{value["reconnect_retry_at"] = .number(reconnectAt.timeIntervalSince1970)}
        diagnosticWriter.submit(.object(value))
    }
    func readExercise()async{guard ready,!busy else{return};busy=true;defer{finishOperation()};do{try await exerciseRead();nextExerciseAt=ExercisePolling.nextDeadline(previous:nextExerciseAt,now:Date(),due:true,manualControlPending:manualControlPending)}catch{status=error.localizedDescription}}
    private func exerciseRead()async throws{
        let state=try await exchange(Data([0x2f,2,0x20,3]),tag:0x2f,extended:0x21)
        let latest=try await exchange(Data([0x2f,2,0x24,3]),tag:0x2f,extended:0x25)
        let parsed=try OuraWire.exerciseLatest(latest)
        var value:[String:JSONValue]=["status_raw_hex":.string(state.hex),"latest_raw_hex":.string(latest.hex),"validated_live":.bool(false)]
        if parsed.result==0,let hr=parsed.lastHrRaw,let quality=parsed.qualityRaw{
            value["heart_rate_value_raw"] = .number(Double(hr));value["quality_raw"] = .number(Double(quality))
            if let previousExerciseHrRaw,previousExerciseHrRaw != hr{exerciseHrChangeCount+=1};previousExerciseHrRaw=hr
        }
        exerciseLatest=parsed;exerciseLatestAt=Date();exerciseReadCount+=1
        exerciseRaw = .object(value)
        if let exerciseMode{
            let next:String
            switch exerciseMode.mode{
            case 0:next="Registrazione cardio dedicata non attiva"
            case 1:next="Cardio attività in modalità automatica"
            case 2:next="Registrazione cardio dedicata richiesta"
            default:next="Stato cardio attività da verificare"
            }
            if exerciseStatus != next{exerciseStatus=next}
        }
        writeBatteryDiagnostic()
    }
    private func restoreSport(_ control:SportControl)async throws{
        let callerStep=exerciseStep;exerciseStep=callerStep+"_off"
        try await setFeatureMode(3,mode:0,operation:"Ripristino cardio attività")
        if control.restoreMode==1{
            exerciseStep=callerStep+"_auto"
            try await setFeatureMode(3,mode:1,operation:"Ripristino cardio automatico")
        }
        if capabilities[2] != nil{
            let live=desiredOperatingMode == .gymObservation
            exerciseStep=callerStep+"_live_restore"
            try await setFeatureMode(2,mode:live ? 3:1,operation:"Ripristino cardio ordinario")
            try await setLiveSubscription(live)
        }
        let key=sportKey
        try await store.perform{try $0.save(Optional<SportControl>.none,key:key)}
        manualControlPending=false;sportStartedAt=nil;operatingModeDirty=true;nextOperatingModeAt = .distantPast
        if recordedWorkoutProbeActive{
            recordedWorkoutProbeActive=false;recordedCapture?.phase="after_stop";recordedCapture?.stoppedAt=Date();recordedDrainUntil=Date().addingTimeInterval(60);nextHistoryAt=Date.distantPast
        }
        exerciseStep=callerStep
    }
    func activityIsInactive()async throws->Bool{
        guard ready,!busy else{return false};busy=true;defer{finishOperation()}
        let mode=try OuraWire.featureStatus(await exchange(Data([0x2f,2,0x20,3]),tag:0x2f,extended:0x21),feature:3)
        exerciseMode=mode;exerciseModeAt=Date();writeBatteryDiagnostic()
        return [0,1].contains(mode.mode) && mode.state==0
    }
    func startSport(activity:UInt16,age:Int,resting:Int,recordedOnly:Bool=false)async throws{
        guard desiredOperatingMode == .workout else{throw CancellationError()}
        guard !spo2ProbeActive else{throw AppError.message("Concludi la prova SpO₂ prima di avviare il cardio registrato")}
        guard ready,!busy,capabilities[3] != nil else{throw AppError.message("Anello non pronto per la registrazione cardio")};busy=true;defer{finishOperation()}
        let parameters=try OuraWire.sportParameters(activity:activity,age:age,resting:resting,capabilityVersion:capabilities[3] ?? 0)
        exerciseAttemptAt=Date();exerciseFailure=nil;exerciseStep="query_status";exerciseStatus="Verifica della registrazione cardio…";writeBatteryDiagnostic()
        let pendingKey=sportKey
        if let pending=try await store.perform({$0.load(SportControl.self,key:pendingKey)}),pending.pendingStop{
            exerciseStep="start_pending_restore";try await restoreSport(pending)
        }
        let current=try OuraWire.complete(await exchange(Data([0x2f,2,0x20,3]),tag:0x2f,extended:0x21),minimum:8,tag:0x2f,extended:0x21)
        guard current[3]==3,(0...1).contains(current[4]) else{throw AppError.message("Registrazione cardio già attiva o stato non modificabile")}
        var liveMode:UInt8?
        if !recordedOnly{recordedCapture=nil;recordedDrainUntil=Date.distantPast}
        if recordedOnly{
            let live=try OuraWire.complete(await exchange(Data([0x2f,2,0x20,2]),tag:0x2f,extended:0x21),minimum:8,tag:0x2f,extended:0x21)
            guard live[3]==2,[0,1,3].contains(live[4]) else{throw AppError.message("Sorgente cardio già occupata da un’altra misura")}
            liveMode=live[4];recordedCapture=RecordedWorkoutCapture();recordedHistorySummary="Sincronizzazione iniziale della prova…"
            _ = try await historyPages(maxPages:8)
            recordedCapture?.baselineComplete = historyDataDrained
            let cursorKey="history.cursor.\(logicalRing ?? peripheral?.identifier.uuidString ?? "unknown")"
            recordedCapture?.baselineNextRingTime=try await store.perform{$0.load(UInt32.self,key:cursorKey)}
            guard recordedCapture?.baselineComplete == true else{nextHistoryAt=Date.distantPast;throw OuraStartDeferred.history}
            try await onRecordedPrepare?(Int(activity))
        }
        guard desiredOperatingMode == .workout else{if recordedOnly{try await onRecordedStartResolved?(false)};throw CancellationError()}
        let key=sportKey
        let control=SportControl(restoreMode:current[4],pendingStop:true,restoreLiveMode:liveMode,restoreLiveSubscription:recordedOnly ? liveSubscriptionActive:nil,startedAt:Date())
        do{try await store.perform{try $0.save(control,key:key)}}
        catch{if recordedOnly{try? await onRecordedStartResolved?(false)};throw error}
        manualControlPending=true
        do{
            if recordedOnly{
                exerciseStep="recorded_only_source";recordedWorkoutProbeActive=true
                try await setFeatureMode(2,mode:1,operation:"Preparazione cardio registrato");try await setLiveSubscription(false)
            }
            exerciseStep="off";exerciseStatus="Preparazione cardio attività…";writeBatteryDiagnostic()
            try await setFeatureMode(3,mode:0,operation:"Preparazione cardio attività")
            exerciseStep="parameters";exerciseStatus="Configurazione cardio attività…";writeBatteryDiagnostic()
            try OuraWire.ack(await exchange(parameters,tag:0x2f,extended:0x2a),extended:0x2a,feature:3,operation:"Parametri cardio attività")
            exerciseStep="requested";exerciseStatus="Avvio cardio attività…";writeBatteryDiagnostic()
            guard desiredOperatingMode == .workout else{throw CancellationError()}
            try await setFeatureMode(3,mode:2,operation:"Avvio cardio attività")
            sportStartedAt=control.startedAt
            var active=control;active.pendingStop=false;let activeControl=active
            try await store.perform{try $0.save(activeControl,key:key)}
            if recordedOnly{try await onRecordedStartResolved?(true);recordedCapture?.phase="recording";recordedCapture?.requestedAt=Date();recordedHistorySummary="Raccolta progressiva dei dati dell’allenamento…"}
            exerciseStep="accepted";exerciseStatus="Richiesta di avvio accettata dall’anello";status=exerciseStatus
            nextExerciseAt=Date.distantPast
            nextHistoryAt=Date.distantPast
        }catch{
            var failure:[String:JSONValue]=["at":.number(Date().timeIntervalSince1970),"step":.string(exerciseStep)]
            if let rejection=error as? OuraCommandRejection{failure["feature"] = .number(Double(rejection.feature));failure["reply"] = .number(Double(rejection.command));failure["result_raw"] = .number(Double(rejection.result))}
            exerciseFailure = .object(failure);exerciseStatus=error.localizedDescription;exerciseStep="restore_after_failure";writeBatteryDiagnostic()
            if let control=try? await store.perform({$0.load(SportControl.self,key:key)}){do{try await restoreSport(control);if recordedOnly{try await onRecordedStartResolved?(false)}}catch{exerciseStatus="Avvio da verificare alla riconnessione"}}
            exerciseStep="failed";writeBatteryDiagnostic()
            throw error
        }
    }
    func stopSport()async{
        let key=sportKey
        guard var control=try? await store.perform({$0.load(SportControl.self,key:key)}) else{return}
        control.pendingStop=true
        let pendingControl=control
        do{try await store.perform{try $0.save(pendingControl,key:key)}}catch{status="Arresto cardio non salvato: riprova";return}
        manualControlPending=true
        guard ready else{return}
        if busy{Task{try? await Task.sleep(nanoseconds:1_000_000_000);await stopSport()};return}
        busy=true;defer{finishOperation()}
        if recordedWorkoutProbeActive{recordedCapture?.phase="after_stop";recordedCapture?.stopRequestedAt=Date()}
        exerciseStep="stop";exerciseStatus="Arresto registrazione cardio…"
        do{try await restoreSport(control);exerciseStep="stopped";exerciseStatus="Richiesta di arresto cardio accettata";nextExerciseAt=Date.distantPast}
        catch{exerciseStatus=error.localizedDescription;status="Arresto cardio da confermare alla prossima connessione"}
    }
}

enum OuraStartDeferred:Error,LocalizedError{
    case history
    var errorDescription:String?{"Allineamento dello storico · avvio cardio automatico appena pronto"}
}
