import SwiftUI
import PhotosUI

struct ContentView: View {
    @StateObject private var picker = BroadcastPickerHolder()
    @StateObject private var location = LocationHelper()
    @Environment(\.scenePhase) private var scenePhase

    @State private var settings = TripSettings.load()
    @State private var notificationsOK = false
    @State private var notifReport = ""
    @State private var pendingRecordings: [URL] = Recordings.all()
    @State private var recordingNote = ""
    @State private var notifDenied = false
    @State private var status = ActivityLog.status
    @State private var log = ActivityLog.entries
    @State private var lastText = ActivityLog.lastOfferText

    @State private var photo: PhotosPickerItem?
    @State private var testResult = ""
    @State private var testing = false

    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        location.refresh()
                        picker.show()
                    } label: {
                        Label(isRunning ? "Stop watching screen" : "Start watching screen",
                              systemImage: isRunning ? "stop.circle.fill" : "record.circle")
                            .font(.title3.bold())
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isRunning ? .red : .green)
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))

                    LabeledContent("Status", value: status)
                    Text("Tap the button, then **Start Broadcast**, then open Spark. Tapping an offer gives you a banner with the total time. You can also start it from Control Center: long-press Screen Recording and pick Sparky.")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: { Text("Sparky") }

                Section("Setup") {
                    HStack {
                        Label("Notifications", systemImage: "bell.badge")
                        Spacer()
                        if notificationsOK {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("Allow") { askForNotifications() }
                        }
                    }
                    Button {
                        NotificationPermission.diagnose { summary, denied in
                            notifDenied = denied
                            notifReport = summary
                            Notifier.show(title: "1h 18m total · Shop & Deliver",
                                          body: "Test banner. If you can see this, banners work.",
                                          delay: 5) { error in
                                DispatchQueue.main.async {
                                    notifReport = summary + "\n\n" + (error.map { "Couldn't schedule: \($0.localizedDescription)" }
                                        ?? "Test banner scheduled. Go to your Home Screen now. It should pop up in 5 seconds.")
                                }
                            }
                        }
                    } label: {
                        Label("Send test banner (5 sec)", systemImage: "bell")
                    }
                    if !notifReport.isEmpty {
                        Text(notifReport).font(.footnote)
                        if notifDenied || notifReport.contains("❌") || notifReport.contains("⚠️") {
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                        }
                    }
                    HStack {
                        Label("Location (finds your store)", systemImage: "location")
                        Spacer()
                        if location.granted {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("Allow") { location.request() }
                        }
                    }
                }

                Section {
                    Stepper(value: $settings.curbsideBaseMinutes, in: 0...30, step: 1) {
                        LabeledContent("Curbside load time", value: "\(Int(settings.curbsideBaseMinutes)) min")
                    }
                    Stepper(value: $settings.perDropMinutes, in: 0...15, step: 1) {
                        LabeledContent("Per drop-off", value: "\(Int(settings.perDropMinutes)) min")
                    }
                    Stepper(value: $settings.shopFallbackMinutes, in: 5...120, step: 5) {
                        LabeledContent("Shop time if unreadable", value: "\(Int(settings.shopFallbackMinutes)) min")
                    }
                    Toggle("Accurate text reading", isOn: $settings.accurateOCR)
                    Toggle("Re-order drops by shortest path", isOn: $settings.optimizeOrder)
                } header: {
                    Text("Math")
                } footer: {
                    Text("Curbside = load time + per-drop × drops + round trip. Shop & Deliver = Spark's shop time + per-drop × drops + round trip. Turn off accurate reading only if the banner is slow or recording stops by itself. Restart watching after changing it.")
                }

                Section {
                    Toggle(isOn: $settings.saveRecording) {
                        Label("Save every recording to Photos", systemImage: "video.badge.checkmark")
                    }
                    if !pendingRecordings.isEmpty {
                        Button("Save \(pendingRecordings.count) waiting recording(s) to Photos") {
                            PhotoSaver.saveAllPending { _ in reload() }
                        }
                    }
                    if !recordingNote.isEmpty {
                        Text(recordingNote).font(.footnote).foregroundStyle(.red)
                    }
                } header: {
                    Text("Demo recording")
                } footer: {
                    Text("When this is on, every time you stop screen watching, the whole session is saved to your camera roll as a video. When it's off, nothing is recorded. It takes effect the next time you start watching. Uses about 45 MB per minute.")
                }

                Section {
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label(testing ? "Calculating…" : "Test with a Spark screenshot", systemImage: "photo")
                    }
                    .disabled(testing)
                    if !testResult.isEmpty {
                        Text(testResult).font(.callout).textSelection(.enabled)
                    }
                } header: {
                    Text("Test")
                } footer: {
                    Text("Take a screenshot of a Spark offer, pick it here, and you'll get the same banner the live mode sends.")
                }

                Section {
                    if log.isEmpty {
                        Text("Nothing yet").foregroundStyle(.secondary)
                    }
                    ForEach(log, id: \.self) { Text($0).font(.caption.monospaced()) }
                    if !lastText.isEmpty {
                        DisclosureGroup("Last offer text read") {
                            Text(lastText).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                    }
                    if !log.isEmpty {
                        Button("Clear log", role: .destructive) { ActivityLog.clear(); reload() }
                    }
                    Button("Forget orders already announced") {
                        Task { await OfferEngine.shared.forgetSentOrders() }
                    }
                } header: { Text("Activity") }
            }
            .navigationTitle("Sparky")
            .background(BroadcastPickerView(holder: picker).frame(width: 1, height: 1).opacity(0.02))
        }
        .onAppear {
            // Ask right away on first launch so iOS shows the "Allow notifications?" popup
            // and Sparky appears in Settings → Notifications.
            NotificationPermission.diagnose { _, denied in
                NotificationPermission.check { ok in
                    notificationsOK = ok
                    if !ok && !denied { askForNotifications() }
                }
            }
            location.refresh()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                if settings.saveRecording && !isRunning { PhotoSaver.saveAllPending { _ in reload() } }
                NotificationPermission.check { notificationsOK = $0 }
                location.refresh()
                reload()
            }
        }
        .onChange(of: settingsKey) { _ in settings.save() }
        .onChange(of: settings.saveRecording) { on in
            recordingNote = ""
            guard on else { return }
            // Ask for "Add to Photos" now, while the app is open, so saving works later.
            PhotoSaver.requestPermission { ok in
                if !ok {
                    settings.saveRecording = false
                    recordingNote = "Photos access is off. Turn it on in Settings → Privacy & Security → Photos → Sparky (Add Photos Only)."
                }
            }
        }
        .onChange(of: photo) { item in
            guard let item else { return }
            runTest(item)
        }
        .onReceive(tick) { _ in reload() }
    }

    private func askForNotifications() {
        NotificationPermission.requestWithError { ok, error in
            notificationsOK = ok
            if let error {
                notifReport = "iOS refused to ask for notification permission:\n\(error)"
            } else if !ok {
                NotificationPermission.diagnose { summary, denied in
                    notifDenied = denied
                    notifReport = summary
                }
            }
        }
    }

    private var isRunning: Bool { status.hasPrefix("Running") }

    /// Changes whenever any setting changes, so we can save.
    private var settingsKey: String {
        "\(settings.curbsideBaseMinutes)|\(settings.perDropMinutes)|\(settings.shopFallbackMinutes)|\(settings.accurateOCR)|\(settings.optimizeOrder)|\(settings.saveRecording)"
    }

    private func reload() {
        pendingRecordings = Recordings.all()
        status = ActivityLog.status
        log = ActivityLog.entries
        lastText = ActivityLog.lastOfferText
    }

    private func runTest(_ item: PhotosPickerItem) {
        testing = true
        testResult = ""
        settings.save()
        let anchor = location.last ?? LocationStore.recent(maxAge: 24 * 3600)
        let accurate = settings.accurateOCR
        Task {
            defer { Task { @MainActor in testing = false; photo = nil } }
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data), let cg = image.cgImage else {
                await MainActor.run { testResult = "Couldn't open that image." }
                return
            }
            let lines = await Task.detached(priority: .userInitiated) {
                TextRecognizer.lines(cgImage: cg, accurate: accurate)
            }.value
            let outcome = await OfferEngine.shared.handleScreenshot(lines: lines, anchor: anchor)
            let text: String
            switch outcome {
            case .estimated(let e):
                text = "\(Notifier.title(for: e))\n\(e.body)\n\nDrops read:\n• " + e.offer.dropAddresses.joined(separator: "\n• ")
            case .failed(let o, let msg):
                text = "\(msg)\nDrops read: \(o.dropAddresses.isEmpty ? "none" : o.dropAddresses.joined(separator: "; "))"
            case .notAnOffer:
                text = "This doesn't look like a Spark offer to the reader. Text it saw:\n\n" + lines.joined(separator: "\n")
            }
            await MainActor.run { testResult = text; reload() }
        }
    }
}
