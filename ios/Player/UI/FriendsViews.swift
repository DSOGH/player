import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI

// MARK: - the round QR code

enum QRMatrix {
    /// the QR code's modules (true = dark), without the quiet zone
    static func make(_ text: String) -> [[Bool]]? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "H"   // a third of it can be covered (by the avatar in the middle) and it still scans
        guard let img = f.outputImage, let cg = CIContext().createCGImage(img, from: img.extent) else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 255, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rows: [[Bool]] = (0..<h).map { y in (0..<w).map { x in px[y * w + x] < 128 } }
        // trim the white border
        while let f = rows.first, !f.contains(true) { rows.removeFirst() }
        while let l = rows.last, !l.contains(true) { rows.removeLast() }
        guard !rows.isEmpty else { return nil }
        var left = 0, right = rows[0].count - 1
        while left < right, !rows.contains(where: { $0[left] }) { left += 1 }
        while right > left, !rows.contains(where: { $0[right] }) { right -= 1 }
        return rows.map { Array($0[left...right]) }
    }
}

/// A QR code inside a disc: dotted modules, rounded finder eyes, scattered dots around it, the
/// profile's avatar in the middle and a slowly turning gradient ring.
struct CircleQRCode: View {
    let text: String
    let initial: String
    let colors: [Color]
    var photo: UIImage?
    @State private var matrix: [[Bool]] = []
    @State private var spin = false

    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            ZStack {
                Circle()
                    .stroke(AngularGradient(colors: colors + [Theme.accent2] + colors.prefix(1), center: .center), lineWidth: d * 0.035)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(.linear(duration: 9).repeatForever(autoreverses: false), value: spin)
                    .blur(radius: 0.5)
                Circle().fill(.white).padding(d * 0.035)
                Canvas { ctx, size in draw(ctx, size) }
                    .padding(d * 0.035)
                ProfileAvatar(initial: initial, colors: colors, size: d * 0.15, photo: photo)
                    .overlay(Circle().stroke(.white, lineWidth: d * 0.012))
            }
            .frame(width: d, height: d)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .onAppear {
            matrix = QRMatrix.make(text) ?? []
            spin = true
        }
        .onChange(of: text) { t in matrix = QRMatrix.make(t) ?? [] }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let n = matrix.count
        guard n > 0 else { return }
        let D = min(size.width, size.height)
        let R = D / 2
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let side = D * 0.6
        let m = side / CGFloat(n)
        let origin = CGPoint(x: c.x - side / 2, y: c.y - side / 2)
        let ink = Gradient(colors: [Color(hex: "#2b0b6e"), Color(hex: "#9b1037")])
        let shade = GraphicsContext.Shading.linearGradient(ink, startPoint: CGPoint(x: c.x - R, y: c.y - R), endPoint: CGPoint(x: c.x + R, y: c.y + R))

        // the middle stays clear for the avatar
        let hole = Int((CGFloat(n) * 0.26).rounded(.up)) | 1
        let h0 = (n - hole) / 2
        func inHole(_ x: Int, _ y: Int) -> Bool { x >= h0 && x < h0 + hole && y >= h0 && y < h0 + hole }
        func inEye(_ x: Int, _ y: Int) -> Bool {
            (x < 8 && y < 8) || (x >= n - 8 && y < 8) || (x < 8 && y >= n - 8)
        }

        var dots = Path()
        for y in 0..<n {
            for x in 0..<n where matrix[y][x] && !inEye(x, y) && !inHole(x, y) {
                let r = m * 0.43
                let p = CGPoint(x: origin.x + (CGFloat(x) + 0.5) * m, y: origin.y + (CGFloat(y) + 0.5) * m)
                dots.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            }
        }
        ctx.fill(dots, with: shade)

        // the three eyes: a rounded ring and a rounded centre
        for (ex, ey) in [(0, 0), (n - 7, 0), (0, n - 7)] {
            let o = CGRect(x: origin.x + CGFloat(ex) * m, y: origin.y + CGFloat(ey) * m, width: 7 * m, height: 7 * m)
            var ring = Path(roundedRect: o, cornerRadius: m * 2.2)
            ring.addPath(Path(roundedRect: o.insetBy(dx: m, dy: m), cornerRadius: m * 1.4))
            ctx.fill(ring, with: shade, style: FillStyle(eoFill: true))
            ctx.fill(Path(roundedRect: o.insetBy(dx: m * 2, dy: m * 2), cornerRadius: m), with: shade)
        }

        // decoration: faint dots on the same grid, filling the disc around the code (kept clear of it, so it scans)
        var rng = SeededRandom(stableHash(text))
        var deco = Path()
        let k = Int((R / m).rounded(.up)) - n / 2 + 1
        for y in -k..<(n + k) {
            for x in -k..<(n + k) {
                if x >= -2 && x < n + 2 && y >= -2 && y < n + 2 { continue }
                let p = CGPoint(x: origin.x + (CGFloat(x) + 0.5) * m, y: origin.y + (CGFloat(y) + 0.5) * m)
                let dist = hypot(p.x - c.x, p.y - c.y)
                guard dist < R - m * 1.1 else { continue }
                guard rng.next() < 0.5 else { continue }
                let r = m * 0.38
                deco.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            }
        }
        var faint = ctx
        faint.opacity = 0.2
        faint.fill(deco, with: .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: c.x - R, y: c.y), endPoint: CGPoint(x: c.x + R, y: c.y)))
    }
}

// MARK: - the round code (Player's own)

/// Your friend code as rings of dashes, your photo in the middle. Only Player reads it (scan it in Friends).
struct RingCodeView: View {
    let token: UInt64
    let initial: String
    let colors: [Color]
    var photo: UIImage?
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            ZStack {
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high)
                }
                ProfileAvatar(initial: initial, colors: colors, size: d * RingCode.avatar, photo: photo)
            }
            .frame(width: d, height: d)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: "\(token)-\(Int(d * scale))") {
                image = RingCode.image(token, pixels: max(64, Int(d * scale)))
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - scanning

enum ScanResult {
    case code(String)      // a QR code with a friend link
    case ring(UInt64)      // a round code's token
}

/// Reads round codes from the camera picture (on its own queue)
final class RingReader: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "player.ring-reader", qos: .userInitiated)
    var onToken: ((UInt64) -> Void)?
    private let lock = NSLock()
    private var _guide = CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
    private var frames = 0
    private var finished = false

    /// the on-screen circle, in the camera picture's own coordinates (0…1)
    var guide: CGRect {
        get { lock.lock(); defer { lock.unlock() }; return _guide }
        set { lock.lock(); _guide = newValue; lock.unlock() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frames += 1
        guard !finished, frames % 2 == 0, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferGetPlaneCount(pb) > 0, let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let rb = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let g = guide
        let gx = Double(g.midX) * Double(w), gy = Double(g.midY) * Double(h)
        let gr = (Double(g.width) * Double(w) + Double(g.height) * Double(h)) / 4
        let img = RingCode.Gray(p: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)), w: w, h: h, rb: rb)
        if let t = RingCode.decode(img, gx: gx, gy: gy, gr: gr) {
            finished = true
            onToken?(t)
        }
    }
}

struct QRScanner: UIViewControllerRepresentable {
    let onResult: (ScanResult) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let vc = ScannerController()
        vc.onResult = onResult
        return vc
    }

    func updateUIViewController(_ vc: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onResult: ((ScanResult) -> Void)?
        private let session = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        private let reader = RingReader()
        private let ring = CAShapeLayer()
        private let hint = UILabel()
        private var done = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { ok ? self.setup() : self.denied() }
            }
        }

        private func denied() {
            let l = UILabel()
            l.text = "Allow camera access in Settings to scan codes."
            l.textColor = .white
            l.numberOfLines = 0
            l.textAlignment = .center
            l.frame = view.bounds.insetBy(dx: 30, dy: 0)
            l.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(l)
        }

        private func setup() {
            guard let cam = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: cam),
                  session.canAddInput(input) else { denied(); return }
            session.beginConfiguration()
            if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
            session.addInput(input)
            if (try? cam.lockForConfiguration()) != nil {
                if cam.isAutoFocusRangeRestrictionSupported { cam.autoFocusRangeRestriction = .near }
                if cam.isFocusModeSupported(.continuousAutoFocus) { cam.focusMode = .continuousAutoFocus }
                cam.unlockForConfiguration()
            }
            // QR codes (links from the website)
            let out = AVCaptureMetadataOutput()
            if session.canAddOutput(out) {
                session.addOutput(out)
                out.setMetadataObjectsDelegate(self, queue: .main)
                out.metadataObjectTypes = [.qr]
            }
            // round codes
            let video = AVCaptureVideoDataOutput()
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            video.alwaysDiscardsLateVideoFrames = true
            if session.canAddOutput(video) {
                session.addOutput(video)
                video.setSampleBufferDelegate(reader, queue: reader.queue)
            }
            reader.onToken = { @Sendable [weak self] t in DispatchQueue.main.async { self?.finish(.ring(t)) } }
            session.commitConfiguration()

            let p = AVCaptureVideoPreviewLayer(session: session)
            p.videoGravity = .resizeAspectFill
            p.frame = view.bounds
            view.layer.addSublayer(p)
            preview = p
            ring.fillColor = UIColor.clear.cgColor
            ring.strokeColor = UIColor.white.withAlphaComponent(0.85).cgColor
            ring.lineWidth = 3
            ring.lineDashPattern = [10, 8]
            ring.lineCap = .round
            view.layer.addSublayer(ring)
            hint.text = "Fit the round code in the circle — or point at a QR code"
            hint.textColor = .white
            hint.font = .preferredFont(forTextStyle: .subheadline)
            hint.textAlignment = .center
            hint.numberOfLines = 0
            hint.layer.shadowColor = UIColor.black.cgColor
            hint.layer.shadowOpacity = 0.8
            hint.layer.shadowRadius = 4
            hint.layer.shadowOffset = .zero
            view.addSubview(hint)
            layoutGuide()
            let s = session
            DispatchQueue.global(qos: .userInitiated).async {
                s.startRunning()
                DispatchQueue.main.async { self.layoutGuide() }
            }
        }

        private func layoutGuide() {
            guard let preview else { return }
            preview.frame = view.bounds
            let d = min(view.bounds.width, view.bounds.height) * 0.74
            let rect = CGRect(x: view.bounds.midX - d / 2, y: view.bounds.midY - d / 2 - 20, width: d, height: d)
            ring.path = UIBezierPath(ovalIn: rect).cgPath
            hint.frame = CGRect(x: 24, y: rect.maxY + 18, width: view.bounds.width - 48, height: 60)
            let g = preview.metadataOutputRectConverted(fromLayerRect: rect)
            if g.width > 0, g.height > 0, g.width.isFinite { reader.guide = g }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            layoutGuide()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            let s = session
            DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() }
        }

        private func finish(_ r: ScanResult) {
            guard !done else { return }
            done = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onResult?(r)
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue,
                  FriendsService.parseCode(code) != nil else { return }
            finish(.code(code))
        }
    }
}

// MARK: - screens

struct FriendAvatar: View {
    let friend: Friend
    var size: CGFloat = 46
    var body: some View {
        Circle().fill(friend.tint.gradient)
            .overlay {
                if let img = ProfilePhotos.decode(friend.photo) {
                    Image(uiImage: img).renderingMode(.original).resizable().scaledToFill()
                } else {
                    Text(String(friend.shownName.prefix(1)).uppercased()).font(.system(size: size * 0.42, weight: .bold, design: .rounded)).foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
    }
}

struct FriendsView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var profiles: ProfileStore
    @State private var showCode = false
    @State private var scanning = false
    @State private var message: String?

    var body: some View {
        List {
            if !friends.ready {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "person.2.wave.2.fill").font(.system(size: 40)).foregroundStyle(Theme.accent)
                    Text("Listen with friends").font(.title2.bold())
                    Text("Send each other songs, chat, and see what everyone’s playing. Messages are end-to-end encrypted, and it works with friends on the Player website too.")
                        .foregroundStyle(Theme.text2)
                    Button {
                        friends.setup(name: profiles.active?.name ?? "Me")
                    } label: {
                        Text("Turn on friends").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 10)
                .listRowBackground(Color.clear)
            } else {
                Section {
                    HStack(spacing: 12) {
                        actionButton("Show my code", "qrcode") { showCode = true }
                        actionButton("Scan a code", "qrcode.viewfinder") { scanning = true }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    Button {
                        if let s = UIPasteboard.general.string { accept(s) }
                    } label: {
                        Label("Paste a friend code or link", systemImage: "doc.on.clipboard")
                    }
                    .listRowBackground(Theme.card)
                }
                if let message {
                    Text(message).font(.footnote).foregroundStyle(Theme.text2).listRowBackground(Color.clear)
                }
                Section {
                    NavigationLink(value: Route.profile("me")) {
                        HStack(spacing: 12) {
                            if let p = profiles.active { ProfileAvatar(profile: p, size: 46) }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Your profile").font(.body.weight(.semibold))
                                Text(friends.me?.bio ?? "Add a bio, a profile song and posts")
                                    .font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                            }
                        }
                    }
                    .listRowBackground(Theme.card)
                    NavigationLink(value: Route.feed) {
                        HStack(spacing: 12) {
                            Image(systemName: "photo.stack.fill").font(.title3).foregroundStyle(Theme.accent).frame(width: 46)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Posts").font(.body.weight(.semibold))
                                Text(feedLine).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                            }
                        }
                    }
                    .listRowBackground(Theme.card)
                }
                Section {
                    if friends.list.isEmpty {
                        Text("No friends yet. Show them your code, or AirDrop it from “Show my code”.")
                            .foregroundStyle(Theme.text2).listRowBackground(Color.clear)
                    }
                    ForEach(friends.list) { f in
                        NavigationLink(value: Route.chat(f.id)) { row(f) }
                            .listRowBackground(Theme.card)
                            .swipeActions {
                                Button("Remove", role: .destructive) { friends.remove(f.id) }
                            }
                    }
                } header: {
                    Text("Friends").font(.headline).foregroundStyle(.white).textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Friends")
        .task {
            // the first time there are friends, ask to show their messages as notifications
            await Notifier.shared.refreshStatus()
            if !friends.list.isEmpty, Notifier.shared.allowed == nil { Notifier.shared.ask() }
        }
        .refreshable { await friends.poll() }
        .sheet(isPresented: $showCode) { InviteSheet() }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                QRScanner { result in
                    scanning = false
                    switch result {
                    case .code(let code): accept(code)
                    case .ring(let token): acceptRing(token)
                    }
                }
                .ignoresSafeArea()
                .navigationTitle("Scan a friend’s code")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { scanning = false } } }
            }
        }
    }

    private func actionButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 28))
                Text(title).font(.footnote.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background(LinearGradient(colors: [Theme.accent.opacity(0.85), Theme.accent2.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func row(_ f: Friend) -> some View {
        HStack(spacing: 12) {
            FriendAvatar(friend: f)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.shownName).font(.body.weight(.semibold))
                if let np = f.np, let at = f.npAt, Date().timeIntervalSince1970 * 1000 - at < 30 * 60 * 1000 {
                    ListeningLine(title: np.title, artist: np.artist, at: at)
                } else if let last = friends.chats[f.id]?.last {
                    Text(preview(last)).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                }
            }
            Spacer()
            if let u = f.unread, u > 0 {
                Text("\(u)").font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 3).background(Theme.accent, in: Capsule())
            }
        }
    }

    /// what's new in Posts
    private var feedLine: String {
        let day = Date().timeIntervalSince1970 * 1000 - 86400 * 1000
        let fresh = friends.posts.filter { id, _ in friends.list.contains { $0.id == id } }.values.joined().filter { $0.at > day }.count
        return fresh > 0 ? "\(fresh) new from friends today" : "Photos and songs from you and your friends"
    }

    private func preview(_ m: ChatMessage) -> String {
        if let s = m.song { return "♫ \(s.title) · \(s.artist)" }
        if let pl = m.pl { return "🎶 Playlist · \(pl.n)" }
        return m.text ?? ""
    }

    private func acceptRing(_ token: UInt64) {
        message = "Found a code — looking it up…"
        Task {
            if let code = await friends.lookupRing(token) {
                accept(code)
            } else {
                message = "Couldn’t find that code. Ask your friend to open “Show my code” again (and check you’re both online)."
            }
        }
    }

    private func accept(_ code: String) {
        Task {
            do {
                let f = try await friends.acceptInvite(code)
                message = "You and \(f.shownName) are friends now."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

/// Your code: the round code (scan it in Player), a regular QR (for the website), or AirDrop / share the link
struct InviteSheet: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var profiles: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var invite: (code: String, link: String)?
    @State private var copied = false
    @State private var token = RingCode.newToken()
    @State private var posted: Bool?
    @State private var postProblem: String?
    @State private var showQR = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    if let invite, let p = profiles.active {
                        let photo = ProfilePhotos.image(cid: p.cid, small: p.photo)
                        Picker("Code", selection: $showQR) {
                            Text("Round code").tag(false)
                            Text("QR code").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 30)
                        Group {
                            if showQR {
                                CircleQRCode(text: invite.link, initial: p.initial, colors: p.gradient, photo: photo)
                                    .shadow(color: p.gradient.first?.opacity(0.5) ?? .clear, radius: 30)
                            } else {
                                RingCodeView(token: token, initial: p.initial, colors: p.gradient, photo: photo)
                                    .shadow(color: .black.opacity(0.6), radius: 24, y: 8)
                            }
                        }
                        .frame(maxWidth: 330)
                        .padding(.horizontal, 30)
                        .transition(.opacity)
                        VStack(spacing: 4) {
                            Text(p.name).font(.title2.bold())
                            Text(showQR ? "Scan with Player, the website, or the Camera app" : "Scan in Player › Friends › Scan a code")
                                .font(.footnote).foregroundStyle(Theme.text2)
                            if !showQR, posted == false {
                                Text("Couldn’t get the round code ready: \(postProblem ?? "no connection?"). The QR code and AirDrop still work.")
                                    .font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center).padding(.horizontal, 30)
                                Button("Try again") { publish() }
                                    .font(.caption.weight(.semibold))
                            } else if !showQR, posted == nil {
                                Text("Getting the round code ready…").font(.caption).foregroundStyle(Theme.text3)
                            }
                        }
                        if let url = URL(string: invite.link) {
                            ShareLink(item: url, subject: Text("Add me on Player"), message: Text("Add me as a friend on Player 🎧")) {
                                Label("AirDrop or share", systemImage: "square.and.arrow.up")
                                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 30)
                        }
                        Button {
                            UIPasteboard.general.string = invite.code
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        Text("Each code is a new private key for one friendship. Anyone with it can add you, so share it with people you know.")
                            .font(.caption).foregroundStyle(Theme.text3).multilineTextAlignment(.center).padding(.horizontal, 36)
                    } else {
                        ProgressView().padding(.top, 80)
                    }
                }
                .padding(.vertical, 16)
                .animation(.easeInOut(duration: 0.25), value: showQR)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
            .navigationTitle("My code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear {
                if !friends.ready { friends.setup(name: profiles.active?.name ?? "Me") }
                if invite == nil, let inv = friends.createInvite() {
                    invite = inv
                    publish()
                }
            }
        }
    }

    private func publish() {
        guard let inv = invite else { return }
        posted = nil
        let t = token
        Task {
            postProblem = await friends.publishRingStatus(token: t, code: inv.code)
            posted = postProblem == nil
        }
    }
}

struct ChatView: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let friendId: String
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var profiles: ProfileStore
    @State private var draft = ""
    @State private var renaming = false
    @State private var showProfile = false
    @State private var nick = ""

    private var friend: Friend? { friends.list.first { $0.id == friendId } }
    private var messages: [ChatMessage] { friends.chats[friendId] ?? [] }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    if let f = friend, let np = f.np, let at = f.npAt, Date().timeIntervalSince1970 * 1000 - at < 30 * 60 * 1000 {
                        ListeningLine(title: np.title, artist: np.artist, at: at, prefix: "Listening to ")
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Theme.accent.opacity(0.12), in: Capsule())
                            .padding(.bottom, 6)
                    }
                    ForEach(messages) { m in
                        bubble(m).id(m.mid)
                    }
                }
                .padding()
            }
            .onAppear { if let l = messages.last { proxy.scrollTo(l.mid, anchor: .bottom) } }
            .onChange(of: messages.count) { _ in
                if let l = messages.last { withAnimation { proxy.scrollTo(l.mid, anchor: .bottom) } }
            }
        }
        .safeAreaInset(edge: .bottom) { composer }
        .background(Theme.bg)
        .navigationTitle(friend?.shownName ?? "Chat")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showProfile) { ProfilePageView(who: friendId) }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button { showProfile = true } label: {
                    HStack(spacing: 8) {
                        if let f = friend { FriendAvatar(friend: f, size: 28) }
                        Text(friend?.shownName ?? "Chat").font(.headline).foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("View profile") { showProfile = true }
                    Button("Nickname") { nick = friend?.nick ?? ""; renaming = true }
                    Button("Remove friend", role: .destructive) { friends.remove(friendId) }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .alert("Nickname", isPresented: $renaming) {
            TextField("Nickname", text: $nick)
            Button("Save") { friends.setNickname(friendId, nick) }
            Button("Cancel", role: .cancel) {}
        }
        .onAppear { friends.viewing = friendId }
        .onDisappear { if friends.viewing == friendId { friends.viewing = nil } }
    }

    private func mine(_ m: ChatMessage) -> Bool { friends.ids.contains(m.from) }

    @ViewBuilder
    private func bubble(_ m: ChatMessage) -> some View {
        let me = mine(m)
        HStack {
            if me { Spacer(minLength: 50) }
            VStack(alignment: me ? .trailing : .leading, spacing: 4) {
                if let s = m.song {
                    songCard(s, note: m.note, mine: me)
                } else if let pl = m.pl {
                    playlistCard(pl, mine: me)
                } else if let t = m.text {
                    Text(t)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(me ? AnyShapeStyle(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(Theme.card2),
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                if me, m.state == "failed" {
                    Button("Not sent — tap to retry") { friends.retry(friendId, m.mid) }.font(.caption2).foregroundStyle(.red)
                } else if me, m.state == "sending" {
                    Text("Sending…").font(.caption2).foregroundStyle(Theme.text3)
                }
            }
            if !me { Spacer(minLength: 50) }
        }
    }

    private func playlistCard(_ pl: PlaylistWire, mine: Bool) -> some View {
        var w = pl
        if w.o == nil { w.o = mine ? "You" : friend?.shownName }
        let quick = library.resolveQuick(w)
        return NavigationLink(value: Route.shared(w)) {
            HStack(spacing: 12) {
                CoverOrMosaic(cover: w.c, tracks: { quick }, size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Playlist").font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent)
                    Text(w.n).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text("\(w.total ?? 0) songs").font(.caption).foregroundStyle(Theme.text2)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Theme.text3)
            }
            .padding(10)
            .frame(maxWidth: 300)
            .background(mine ? Theme.accent.opacity(0.25) : Theme.card2, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }

    private func songCard(_ s: SharedSong, note: String?, mine: Bool) -> some View {
        let match = friends.match(s, in: library)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ArtworkView(thumb: match?.thumb, size: 120, corner: 6).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(s.artist).font(.caption).foregroundStyle(Theme.text2).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let t = match {
                    Button { player.play([t], from: "From \(friend?.shownName ?? "a friend")", at: s.at ?? 0) } label: {
                        Image(systemName: "play.circle.fill").font(.system(size: 32)).foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(PressableStyle(scale: 0.85))
                    .contextMenu {
                        Button { player.play([t], from: "From \(friend?.shownName ?? "a friend")") } label: { Label("Play from the start", systemImage: "backward.end") }
                        Button { player.addToQueue([t]) } label: { Label("Add to Queue", systemImage: "text.append") }
                    }
                } else {
                    Text("Not in your library").font(.caption2).foregroundStyle(Theme.text3)
                }
            }
            if let at = s.at, at >= 1 {
                Label("Starts at \(formatTime(at))", systemImage: "clock").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
            }
            if let note, !note.isEmpty { Text(note).font(.subheadline) }
        }
        .padding(10)
        .frame(maxWidth: 300)
        .background(mine ? Theme.accent.opacity(0.25) : Theme.card2, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var composer: some View {
        HStack(spacing: 10) {
            if let f = friend, player.current != nil || !library.userPlaylists.isEmpty {
                Menu {
                    if let t = player.current {
                        Button { friends.sendSong(f, t) } label: { Label("Send “\(t.title)”", systemImage: "music.note") }
                        Button { friends.sendSong(f, t, at: player.position) } label: {
                            Label("Send from \(formatTime(player.position))", systemImage: "clock")
                        }
                    }
                    if !library.userPlaylists.isEmpty {
                        Menu {
                            ForEach(library.userPlaylists) { p in
                                Button(p.name) { friends.sendPlaylist(f, library.wire(p, owner: profiles.active?.name, limit: 2000)) }
                            }
                        } label: { Label("Send a playlist", systemImage: "music.note.list") }
                    }
                } label: {
                    Image(systemName: "music.note.list").font(.title3).frame(width: 38, height: 38).background(Theme.card2, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send what's playing")
            }
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Theme.card2, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            Button {
                let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty, let f = friend else { return }
                friends.sendText(f, t)
                draft = ""
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)).foregroundStyle(Theme.accent)
            }
            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}

/// "Send to a friend" from any song's menu
struct SendToFriendSheet: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let track: Track
    @EnvironmentObject var friends: FriendsService
    @EnvironmentObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var timed = false
    @State private var at: Double = 0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TrackRow(track: track).listRowBackground(Theme.card)
                    TextField("Add a note (optional)", text: $note).listRowBackground(Theme.card)
                }
                Section {
                    Toggle(isOn: $timed.animation(.spring(response: 0.3, dampingFraction: 0.8))) {
                        Label(timed ? "Start at \(formatTime(at))" : "Start at a moment", systemImage: "clock")
                    }
                    if timed {
                        Slider(value: $at, in: 0...max(1, track.duration - 1), step: 1)
                        HStack {
                            Text(formatTime(at)).monospacedDigit()
                            Spacer()
                            if player.current?.id == track.id {
                                Button("Use where I am") { at = player.position.rounded() }.font(.caption.weight(.semibold))
                            }
                        }
                        .font(.caption).foregroundStyle(Theme.text2)
                    }
                } footer: {
                    Text(timed ? "Your friend’s player jumps straight to this moment." : "Off: they hear the song from the start.")
                }
                .listRowBackground(Theme.card)
                Section {
                    ShareLink(item: SongLink.url(track, at: timed ? at : 0),
                              message: Text("\(track.title) — \(track.artist)\(timed ? " (from \(formatTime(at)))" : "")")) {
                        Label("Share outside Player…", systemImage: "square.and.arrow.up")
                    }
                }
                .listRowBackground(Theme.card)
                Section("Send to") {
                    if friends.list.isEmpty {
                        Text("Add friends from your profile menu first.").foregroundStyle(Theme.text2)
                    }
                    ForEach(friends.list) { f in
                        Button {
                            friends.sendSong(f, track, at: timed ? at : 0, note: note)
                            AppModel.shared.showToast("Sent to \(f.shownName)")
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                FriendAvatar(friend: f, size: 38)
                                Text(f.shownName).foregroundStyle(.white)
                                Spacer()
                                Image(systemName: "paperplane.fill").foregroundStyle(Theme.accent)
                            }
                        }
                        .listRowBackground(Theme.card)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Send song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear {
                if player.current?.id == track.id, player.position > 5 {
                    at = player.position.rounded()
                    timed = true
                }
            }
        }
    }
}

/// dsoghplayer://song?title=…&artist=…&at=83 — opens the song in Player (at that moment)
enum SongLink {
    static func url(_ t: Track, at: Double) -> URL {
        var c = URLComponents()
        c.scheme = "dsoghplayer"
        c.host = "song"
        var q = [URLQueryItem(name: "title", value: t.title), URLQueryItem(name: "artist", value: t.artist)]
        if !t.album.isEmpty { q.append(URLQueryItem(name: "album", value: t.album)) }
        if at >= 1 { q.append(URLQueryItem(name: "at", value: String(Int(at)))) }
        c.queryItems = q
        return c.url ?? URL(string: "dsoghplayer://song")!
    }

    static func parse(_ url: URL) -> SharedSong? {
        guard url.scheme == "dsoghplayer", url.host == "song",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let title = items.first(where: { $0.name == "title" })?.value else { return nil }
        func v(_ k: String) -> String? { items.first { $0.name == k }?.value }
        return SharedSong(title: title, artist: v("artist") ?? "", album: v("album"), year: nil, duration: nil,
                          at: v("at").flatMap(Double.init))
    }
}


/// "listening to", with bars that move while it's recent and how long ago it started
struct ListeningLine: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let title: String
    let artist: String
    /// when they started it (ms since 1970)
    let at: Double
    var prefix = ""

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let mins = max(0, Int((ctx.date.timeIntervalSince1970 * 1000 - at) / 60000))
            let live = mins < 6
            HStack(spacing: 6) {
                if live { LiveBars() } else { Image(systemName: "waveform").font(.caption2) }
                Text(prefix + "\(title) · \(artist)").lineLimit(1)
                Text(live ? "now" : "\(mins)m").foregroundStyle(Theme.text3).layoutPriority(1)
            }
            .font(.caption)
            .foregroundStyle(live ? Theme.accent : Theme.text2)
            .animation(.easeInOut(duration: 0.3), value: live)
        }
    }
}

/// three little bars bouncing, like an equalizer
struct LiveBars: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    var color: Color = Theme.accent
    @State private var up = false
    private let lows: [CGFloat] = [4, 9, 5], highs: [CGFloat] = [11, 5, 12], speeds = [0.42, 0.55, 0.48]

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                Capsule().fill(color)
                    .frame(width: 3, height: up ? highs[i] : lows[i])
                    .animation(.easeInOut(duration: speeds[i]).repeatForever(autoreverses: true), value: up)
            }
        }
        .frame(height: 12, alignment: .bottom)
        .onAppear { up = true }
    }
}
