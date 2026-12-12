import AppKit
import Combine
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// BPM Key Finder: drop audio on the menu bar icon (or the popover, or use Open With in Finder)
// to get its tempo and key. Run with file arguments for a command-line version.

// MARK: - Formatting

enum Fmt {
    static func bpm(_ b: Double) -> String {
        guard b > 0 else { return "—" }
        return abs(b - b.rounded()) < 0.05 ? String(Int(b.rounded())) : String(format: "%.1f", b)
    }

    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    static func level(_ c: Double) -> String { c >= 0.5 ? "High" : c >= 0.2 ? "Medium" : "Low" }

    static func key(_ a: Analysis) -> String { Key.name(tonic: a.tonic, minor: a.minor) }

    /// "128 BPM · A minor · 8A"
    static func summary(_ a: Analysis) -> String {
        var parts: [String] = []
        if a.hasTempo { parts.append("\(bpm(a.bpm)) BPM") }
        if a.hasKey { parts.append("\(key(a)) · \(Key.camelot(tonic: a.tonic, minor: a.minor))") }
        return parts.isEmpty ? "No tempo or key found" : parts.joined(separator: " · ")
    }

    /// Half and double tempo, when they are plausible tempos too.
    static func related(_ b: Double) -> String? {
        let alts = [(b / 2, "½×"), (b * 2, "2×")].filter { $0.0 >= 50 && $0.0 <= 250 }
        return alts.isEmpty ? nil : alts.map { "\($0.1) \(bpm($0.0))" }.joined(separator: "   ")
    }
}

// MARK: - Command line

enum CLI {
    static func run(_ args: [String]) -> Int32 {
        if args.contains("--help") || args.contains("-h") {
            print("""
            usage: bpmkey [--json] FILE…
            Prints the tempo and key of each audio file (WAV, AIFF, MP3, M4A/AAC, ALAC, FLAC, CAF).
            Run without files to start the menu bar app.
            """)
            return 0
        }
        if args.contains("--version") { print(Updater.current); return 0 }
        let json = args.contains("--json")
        let files = args.filter { !$0.hasPrefix("-") }
        var failed = false
        for path in files {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            do {
                let a = try Analyzer.analyze(url)
                if json {
                    func num(_ v: Double, _ places: Int) -> NSDecimalNumber {
                        NSDecimalNumber(string: String(format: "%.\(places)f", v))
                    }
                    let obj: [String: Any] = [
                        "file": url.path,
                        "bpm": num(a.bpm, 2),
                        "bpm_confidence": num(a.bpmConfidence, 2),
                        "key": a.hasKey ? Fmt.key(a) : NSNull(),
                        "camelot": a.hasKey ? Key.camelot(tonic: a.tonic, minor: a.minor) : NSNull(),
                        "open_key": a.hasKey ? Key.openKey(tonic: a.tonic, minor: a.minor) : NSNull(),
                        "key_confidence": num(a.keyConfidence, 2),
                        "tuning_cents": num(a.tuningCents, 0),
                        "duration": num(a.duration, 1),
                    ]
                    let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
                    print(String(decoding: data, as: UTF8.self))
                } else {
                    let key = a.hasKey ? "\(Fmt.key(a)) (\(Key.camelot(tonic: a.tonic, minor: a.minor)))" : "—"
                    print("\(url.lastPathComponent)\t\(Fmt.bpm(a.bpm)) BPM\t\(key)")
                }
            } catch {
                failed = true
                FileHandle.standardError.write("\(url.lastPathComponent): \(error.localizedDescription)\n".data(using: .utf8)!)
            }
        }
        return failed ? 1 : 0
    }
}

// MARK: - Model

struct Track: Codable, Identifiable, Equatable {
    var id = UUID()
    var path: String
    var date = Date()
    var result: Analysis?
    var error: String?

    var name: String { (path as NSString).lastPathComponent }
    var url: URL { URL(fileURLWithPath: path) }
}

final class Store: ObservableObject {
    @Published var tracks: [Track] = []      // newest first
    @Published var selected: UUID?
    @Published var working: String?          // file being analyzed
    @Published var pending = 0
    @Published var updateVersion: String?

    private var queue: [URL] = []
    private let work = DispatchQueue(label: "analysis", qos: .userInitiated)
    private let defaults = UserDefaults.standard
    static let keep = 50

    init() {
        if let data = defaults.data(forKey: "history"),
           let saved = try? JSONDecoder().decode([Track].self, from: data) {
            tracks = saved
            selected = saved.first?.id
        }
    }

    var current: Track? { tracks.first { $0.id == selected } ?? tracks.first }

    func add(_ urls: [URL]) {
        let files = urls.flatMap(Self.expand)
        guard !files.isEmpty else { return }
        queue.append(contentsOf: files)
        pending = queue.count
        if working == nil { next() }
    }

    /// Folders are opened one level deep, keeping audio files only.
    static func expand(_ url: URL) -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        guard isDir.boolValue else { return [url] }
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentTypeKey],
                                                                  options: [.skipsHiddenFiles])) ?? []
        return items.filter {
            (try? $0.resourceValues(forKeys: [.contentTypeKey]).contentType)??.conforms(to: .audio) == true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func next() {
        guard !queue.isEmpty else { working = nil; pending = 0; return }
        let url = queue.removeFirst()
        working = url.lastPathComponent
        pending = queue.count
        work.async {
            var track = Track(path: url.path)
            do { track.result = try Analyzer.analyze(url) } catch { track.error = error.localizedDescription }
            DispatchQueue.main.async {
                self.tracks.removeAll { $0.path == track.path }
                self.tracks.insert(track, at: 0)
                if self.tracks.count > Self.keep { self.tracks.removeLast(self.tracks.count - Self.keep) }
                self.selected = track.id
                self.save()
                self.next()
            }
        }
    }

    func remove(_ t: Track) {
        tracks.removeAll { $0.id == t.id }
        if selected == t.id { selected = tracks.first?.id }
        save()
    }

    func clear() {
        tracks = []
        selected = nil
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(tracks) { defaults.set(data, forKey: "history") }
    }

    static func copy(_ t: Track) {
        guard let a = t.result else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Fmt.summary(a), forType: .string)
    }

    static func reveal(_ t: Track) { NSWorkspace.shared.activateFileViewerSelecting([t.url]) }
}

// MARK: - Views

let accent = Color(red: 1.0, green: 0.62, blue: 0.12)

struct PopoverView: View {
    @ObservedObject var store: Store
    let actions: AppDelegate
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let w = store.working { progress(w) }
            if let t = store.current { ResultCard(track: t) } else if store.working == nil { emptyState }
            if store.tracks.count > 1 { recents }
            footer
        }
        .padding(14)
        .frame(width: 340)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .padding(4)
                .opacity(dropping ? 1 : 0)
        )
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { store.add([url]) } }
                }
            }
            return true
        }
    }

    var header: some View {
        HStack {
            Text("BPM Key Finder").font(.headline)
            Spacer()
            if let v = store.updateVersion {
                Button("Update to \(v)") { actions.offerUpdate() }
                    .buttonStyle(.borderless).font(.caption.weight(.semibold)).foregroundColor(accent)
            }
            Menu {
                Button("Choose Files…") { actions.chooseFiles() }
                Button("Clear History") { store.clear() }.disabled(store.tracks.isEmpty)
                Divider()
                if actions.isBundled {
                    Toggle("Open at Login", isOn: Binding(get: { actions.opensAtLogin }, set: { actions.setOpensAtLogin($0) }))
                }
                Button("Check for Updates…") { actions.checkForUpdates() }
                Button("About BPM Key Finder") { actions.about() }
                Divider()
                Button("Quit BPM Key Finder") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    func progress(_ name: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Analyzing \(name)").lineLimit(1).truncationMode(.middle)
            Spacer()
            if store.pending > 0 { Text("+\(store.pending)").foregroundColor(.secondary) }
        }
        .font(.callout)
    }

    var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "waveform").font(.system(size: 28)).foregroundColor(.secondary)
            Text("Drop audio files here").font(.callout.weight(.medium))
            Text("or on the menu bar icon. WAV, AIFF, MP3, M4A, FLAC.")
                .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }

    var recents: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Recent").font(.caption.weight(.semibold)).foregroundColor(.secondary)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(store.tracks) { t in
                        RecentRow(track: t, selected: t.id == store.current?.id)
                            .contentShape(Rectangle())
                            .onTapGesture { store.selected = t.id }
                            .contextMenu {
                                Button("Copy Result") { Store.copy(t) }.disabled(t.result == nil)
                                Button("Show in Finder") { Store.reveal(t) }
                                Button("Analyze Again") { store.add([t.url]) }
                                Divider()
                                Button("Remove from List") { store.remove(t) }
                            }
                    }
                }
            }
            .frame(height: min(CGFloat(store.tracks.count) * 26 + 2, 184))
        }
    }

    var footer: some View {
        HStack {
            Button("Choose Files…") { actions.chooseFiles() }
            Spacer()
            Text("Analyzed on this Mac").font(.caption2).foregroundColor(.secondary)
        }
    }
}

struct ResultCard: View {
    let track: Track

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    .help(track.path)
                if let a = track.result {
                    Text(details(a)).font(.caption).foregroundColor(.secondary)
                }
            }
            if let a = track.result {
                HStack(spacing: 8) {
                    Tile(label: "TEMPO", value: Fmt.bpm(a.bpm), unit: a.hasTempo ? "BPM" : nil,
                         note: a.hasTempo ? Fmt.related(a.bpm) : "No steady beat",
                         confidence: a.hasTempo ? a.bpmConfidence : nil)
                    Tile(label: "KEY", value: a.hasKey ? Key.shortName(tonic: a.tonic, minor: a.minor) : "—",
                         unit: a.hasKey ? Key.camelot(tonic: a.tonic, minor: a.minor) : nil,
                         note: keyNote(a), confidence: a.hasKey ? a.keyConfidence : nil)
                }
                HStack(spacing: 8) {
                    Button { Store.copy(track) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    Button { Store.reveal(track) } label: { Label("Show in Finder", systemImage: "folder") }
                    Spacer()
                }
                .controlSize(.small)
            } else {
                Label(track.error ?? "Couldn't analyze this file.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundColor(.secondary)
            }
        }
    }

    func details(_ a: Analysis) -> String {
        var s = Fmt.duration(a.duration)
        if a.hasKey, abs(a.tuningCents) >= 10 {
            s += String(format: " · tuned %+.0f cents (A = %.0f Hz)", a.tuningCents, 440 * pow(2, a.tuningCents / 1200))
        }
        return s
    }

    func keyNote(_ a: Analysis) -> String? {
        guard a.hasKey else { return "No clear key" }
        var s = Fmt.key(a) + " · " + Key.openKey(tonic: a.tonic, minor: a.minor)
        if a.keyConfidence < 0.5, a.altTonic >= 0 {
            s = "\(Fmt.key(a)), or \(Key.name(tonic: a.altTonic, minor: a.altMinor))"
        }
        return s
    }
}

struct Tile: View {
    let label: String, value: String, unit: String?, note: String?, confidence: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                Spacer()
                if let c = confidence {
                    HStack(spacing: 3) {
                        Circle().fill(c >= 0.5 ? Color.green : c >= 0.2 ? Color.orange : Color.red).frame(width: 6, height: 6)
                        Text(Fmt.level(c)).font(.caption2).foregroundColor(.secondary)
                    }
                    .help("Confidence")
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(.system(size: 32, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                if let unit { Text(unit).font(.callout.weight(.semibold)).foregroundColor(accent) }
            }
            Text(note ?? " ").font(.caption).foregroundColor(.secondary).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
        .textSelection(.enabled)
    }
}

struct RecentRow: View {
    let track: Track, selected: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(track.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if let a = track.result {
                Text(Fmt.bpm(a.bpm)).monospacedDigit().foregroundColor(.secondary)
                Text(a.hasKey ? Key.camelot(tonic: a.tonic, minor: a.minor) : "—")
                    .monospacedDigit().frame(width: 30, alignment: .trailing).foregroundColor(.secondary)
            } else {
                Image(systemName: "exclamationmark.triangle").foregroundColor(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 6)
        .frame(height: 25)
        .background(RoundedRectangle(cornerRadius: 5).fill(selected ? accent.opacity(0.18) : Color.clear))
    }
}

// MARK: - Updates

/// Checks GitHub for a newer release at launch and once a day, and installs it in place: downloads the
/// DMG, checks the app inside is BPM Key Finder at the expected version, swaps it in and reopens it.
/// The only requests are for the public release page and DMG; nothing about the user is sent.
final class Updater {
    static let repo = "https://github.com/Retromadee/bpm-key-finder"
    static let bundleID = "io.github.retromadee.bpmkeyfinder"
    static let appName = "BPM Key Finder.app"

    enum State: Equatable { case idle, available(String), downloading, installing }

    private(set) var state = State.idle { didSet { onChange?(state) } }
    var onChange: ((State) -> Void)?
    private(set) var notes = ""
    private var timer: Timer?
    private let defaults = UserDefaults.standard

    static var current: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0.0"
    }

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.check(userInitiated: false) }
        let t = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            self?.check(userInitiated: false)
        }
        t.tolerance = 3600
        timer = t
    }

    /// One HEAD request: GitHub redirects …/releases/latest to …/releases/tag/vX.Y.Z.
    /// (Not the GitHub API, which rate-limits shared networks.)
    func check(userInitiated: Bool) {
        guard state != .downloading, state != .installing else { return }
        var req = URLRequest(url: URL(string: Self.repo + "/releases/latest")!, timeoutInterval: 20)
        req.httpMethod = "HEAD"
        req.setValue("BPMKeyFinder/\(Self.current)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            let http = resp as? HTTPURLResponse
            let tag = http?.statusCode == 200 ? http?.url.flatMap(Self.tag(fromReleasePage:)) : nil
            DispatchQueue.main.async { self.finishCheck(tag: tag, userInitiated: userInitiated) }
        }.resume()
    }

    private func finishCheck(tag: String?, userInitiated: Bool) {
        guard let tag else {
            if userInitiated { Self.say("Couldn't check for updates", "BPM Key Finder couldn't reach GitHub. Check your internet connection and try again.") }
            return
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard Self.isNewer(version, than: Self.current) else {
            state = .idle
            if userInitiated { Self.say("You're up to date", "BPM Key Finder \(Self.current) is the newest version.") }
            return
        }
        let isNew = state != .available(version)
        state = .available(version)
        // Pop up once per new version (or whenever asked); after that it waits in the popover.
        let skipped = defaults.string(forKey: "skippedVersion") == version
        let shown = defaults.string(forKey: "offeredVersion") == version
        guard userInitiated || (isNew && !skipped && !shown) else { return }
        defaults.set(version, forKey: "offeredVersion")
        fetchNotes(tag: tag) { self.offer() }
    }

    /// The release notes from GitHub's API, if it answers. The update works without them.
    private func fetchNotes(tag: String, then done: @escaping () -> Void) {
        let url = URL(string: "https://api.github.com/repos/Retromadee/bpm-key-finder/releases/tags/\(tag)")!
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let body = Self.plain(json?["body"] as? String ?? "")
            DispatchQueue.main.async {
                self.notes = body.count > 1200 ? String(body.prefix(1200)) + "…" : body
                done()
            }
        }.resume()
    }

    func offer() {
        guard case .available(let version) = state else { return }
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = "BPM Key Finder \(version) is available"
        var text = "You have version \(Self.current)."
        if !notes.isEmpty { text += "\n\n" + notes }
        let app = Bundle.main.bundleURL
        if app.pathExtension != "app" {
            // Built from source by the Homebrew formula: Homebrew does the update.
            alert.informativeText = text + "\n\nYou installed BPM Key Finder with Homebrew. To update, run this in Terminal:\n\nbrew upgrade bpmkey"
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        alert.informativeText = text
        alert.addButton(withTitle: "Install and Relaunch")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        switch alert.runModal() {
        case .alertFirstButtonReturn: install(version)
        case .alertThirdButtonReturn:
            defaults.set(version, forKey: "skippedVersion")
            state = .idle
        default: break
        }
    }

    // MARK: Installing

    private func install(_ version: String) {
        let dmg = URL(string: "\(Self.repo)/releases/download/v\(version)/BPMKeyFinder-\(version).dmg")!
        let app = Bundle.main.bundleURL
        // Can't replace an app run from the DMG or from a folder we can't write to: download it instead.
        guard !app.path.hasPrefix("/Volumes/"),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            NSWorkspace.shared.open(dmg)
            return
        }
        state = .downloading
        URLSession.shared.downloadTask(with: dmg) { file, resp, _ in
            var staged: URL?
            if let file, (resp as? HTTPURLResponse)?.statusCode == 200 {
                let kept = FileManager.default.temporaryDirectory.appendingPathComponent("BPMKeyFinder-update.dmg")
                try? FileManager.default.removeItem(at: kept)
                if (try? FileManager.default.moveItem(at: file, to: kept)) != nil {
                    DispatchQueue.main.async { self.state = .installing }
                    staged = Self.stage(dmg: kept, version: version)
                    try? FileManager.default.removeItem(at: kept)
                }
            }
            DispatchQueue.main.async {
                guard let staged else {
                    self.state = .available(version)
                    Self.say("The update couldn't be installed", "You can download BPM Key Finder \(version) from GitHub instead.")
                    NSWorkspace.shared.open(URL(string: "\(Self.repo)/releases/latest")!)
                    return
                }
                self.relaunch(replacing: app, with: staged)
            }
        }.resume()
    }

    /// Mounts the DMG, checks the app inside is BPM Key Finder at the expected version with a valid
    /// signature, and copies it out next to the temp folder.
    static func stage(dmg: URL, version: String) -> URL? {
        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent("bpmkeyfinder-mount-\(UUID().uuidString)")
        guard (try? fm.createDirectory(at: mount, withIntermediateDirectories: true)) != nil,
              run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        else { return nil }
        defer {
            run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
            try? fm.removeItem(at: mount)
        }
        let src = mount.appendingPathComponent(appName)
        guard let info = Bundle(url: src)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == bundleID,
              info["CFBundleShortVersionString"] as? String == version,
              run("/usr/bin/codesign", ["--verify", "--deep", src.path]) else { return nil }
        let staged = fm.temporaryDirectory.appendingPathComponent("BPMKeyFinder-\(version).app")
        try? fm.removeItem(at: staged)
        return run("/usr/bin/ditto", [src.path, staged.path]) ? staged : nil
    }

    /// A small script waits for this app to quit, swaps in the new one and opens it.
    private func relaunch(replacing old: URL, with new: URL) {
        let script = """
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        rm -rf "$1" && mv "$2" "$1" && xattr -dr com.apple.quarantine "$1" 2>/dev/null; open "$1"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", old.path, new.path]
        do { try p.run() } catch {
            state = .idle
            return
        }
        NSApp.terminate(nil)
    }

    // MARK: Helpers

    /// "…/releases/tag/v2.0.0" → "v2.0.0".
    static func tag(fromReleasePage url: URL) -> String? {
        let parts = url.pathComponents
        guard let i = parts.lastIndex(of: "tag"), i + 1 < parts.count else { return nil }
        return parts[i + 1]
    }

    /// "1.10.0" is newer than "1.9.2".
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// Release notes are Markdown; an alert shows plain text. Drops the install line (the button does that).
    static func plain(_ md: String) -> String {
        md.components(separatedBy: "\n")
            .filter { !$0.hasPrefix("**Install") }
            .joined(separator: "\n")
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^#+ +"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\n- ", with: "\n• ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func say(_ title: String, _ text: String) {
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

// MARK: - App

/// Sits over the menu bar button and accepts dropped files. Clicks go straight through to the button.
final class DropView: NSView {
    weak var owner: AppDelegate?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { owner?.draggingEntered(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { owner?.draggingUpdated(sender) ?? [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { owner?.draggingExited(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { owner?.performDragOperation(sender) ?? false }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    let popover = NSPopover()
    let store = Store()
    let updater = Updater()
    let isBundled = Bundle.main.bundleURL.pathExtension == "app"
    private var pendingOpen: [URL] = []
    private lazy var anchor: NSWindow = {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless, backing: .buffered, defer: true)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .statusBar
        w.ignoresMouseEvents = true
        return w
    }()
    private var launched = false

    func applicationDidFinishLaunching(_ n: Notification) {
        // The icon is a drop target, so it must not start out hidden: menu bar managers like Hidden Bar
        // hide new icons on the left. Start it near the right edge; ⌘-dragging it is remembered after that.
        let positionKey = "NSStatusItem Preferred Position BPMKeyFinder"
        if UserDefaults.standard.object(forKey: positionKey) == nil {
            UserDefaults.standard.set(240, forKey: positionKey)
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "BPMKeyFinder"
        guard let button = item.button else { return }
        button.image = Self.icon(busy: false)
        button.toolTip = "BPM Key Finder: drop audio here"
        button.target = self
        button.action = #selector(toggle)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // Files dropped on the icon: a transparent view over the button takes the drag.
        let drop = DropView(frame: button.bounds)
        drop.autoresizingMask = [.width, .height]
        drop.owner = self
        button.addSubview(drop)

        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: PopoverView(store: store, actions: self))

        store.$working.receive(on: RunLoop.main).sink { [weak self] w in
            self?.item.button?.image = Self.icon(busy: w != nil)
        }.store(in: &bag)
        updater.onChange = { [weak self] state in
            if case .available(let v) = state { self?.store.updateVersion = v } else { self?.store.updateVersion = nil }
        }
        updater.start()

        launched = true
        if !pendingOpen.isEmpty { open(pendingOpen); pendingOpen = [] }
    }

    private var bag = Set<AnyCancellable>()

    /// Open With… in Finder, or files dropped on the app's icon in the Dock or Finder.
    func application(_ app: NSApplication, open urls: [URL]) {
        if launched { open(urls) } else { pendingOpen += urls }
    }

    func open(_ urls: [URL]) {
        store.add(urls)
        show()
    }

    @objc func toggle() {
        popover.isShown ? popover.performClose(nil) : show()
    }

    /// Takes focus even when another app (the drag's source) is active. macOS 14's cooperative
    /// NSApp.activate() is refused then, and the popover would close as soon as focus moves.
    static func activate() {
        (NSApp as NSApplication).activate(ignoringOtherApps: true)
    }

    func show() {
        guard let button = item.button, !popover.isShown else { return }
        Self.activate()
        if let frame = button.window?.frame, let screen = NSScreen.main, screen.frame.contains(NSPoint(x: frame.midX, y: frame.midY)),
           frame.minX > screen.frame.minX + 1 {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        } else {
            // The icon is hidden (e.g. by a menu bar manager): open under the top-right of the menu bar.
            let screen = NSScreen.main ?? NSScreen.screens[0]
            let top = screen.visibleFrame.maxY
            anchor.setFrame(NSRect(x: screen.frame.maxX - 200, y: top - 1, width: 1, height: 1), display: false)
            anchor.orderFrontRegardless()
            popover.show(relativeTo: anchor.contentView!.bounds, of: anchor.contentView!, preferredEdge: .minY)
        }
        popover.contentViewController?.view.window?.makeKey()
    }

    // MARK: Drops on the menu bar icon

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !Self.fileURLs(sender).isEmpty else { return [] }
        item.button?.highlight(true)
        return .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.fileURLs(sender).isEmpty ? [] : .copy
    }

    func draggingExited(_ sender: NSDraggingInfo?) { item.button?.highlight(false) }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        item.button?.highlight(false)
        let urls = Self.fileURLs(sender)
        guard !urls.isEmpty else { return false }
        store.add(urls)
        // Open the popover once the drag has finished, or it closes again with the drag's mouse-up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.show() }
        return true
    }

    static func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    // MARK: Actions

    func chooseFiles() {
        popover.performClose(nil)
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        let panel = NSOpenPanel()
        panel.title = "Choose Audio Files"
        panel.prompt = "Analyze"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK else { return }
        open(panel.urls)
    }

    var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Updater.say("Couldn't change Open at Login", error.localizedDescription)
        }
        store.objectWillChange.send()
    }

    func checkForUpdates() {
        popover.performClose(nil)
        updater.check(userInitiated: true)
    }

    func offerUpdate() {
        popover.performClose(nil)
        updater.offer()
    }

    func about() {
        popover.performClose(nil)
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(
                string: "Tempo and key detection for audio files. Everything is analyzed on this Mac.\ngithub.com/Retromadee/bpm-key-finder",
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]),
        ])
    }

    static func icon(busy: Bool) -> NSImage? {
        let img = NSImage(systemSymbolName: busy ? "waveform" : "music.note", accessibilityDescription: "BPM Key Finder")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        img?.isTemplate = true
        return img
    }
}

// MARK: - Entry

let args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") && !$0.hasPrefix("-NS") && !$0.hasPrefix("-Apple") }
if !args.isEmpty {
    exit(CLI.run(args))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
