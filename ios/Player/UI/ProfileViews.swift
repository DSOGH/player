import PhotosUI
import SwiftUI

/// A round avatar: the profile's photo, or its gradient and initial
struct ProfileAvatar: View {
    let initial: String
    let colors: [Color]
    var size: CGFloat = 44
    var photo: UIImage?

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                if let photo {
                    Image(uiImage: photo).renderingMode(.original).resizable().scaledToFill()
                } else {
                    Text(initial.isEmpty ? "?" : initial).font(.system(size: size * 0.42, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
    }
}

extension ProfileAvatar {
    init(profile p: LocalProfile, size: CGFloat) {
        self.init(initial: p.initial, colors: p.gradient, size: size, photo: ProfilePhotos.image(cid: p.cid, small: p.photo))
    }
}

/// "Who's listening?" — everyone on this Plex account, including profiles made on the website or another phone
struct ProfilePickerView: View {
    @EnvironmentObject var profiles: ProfileStore
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var app: AppModel
    @State private var creating = false
    @State private var pinFor: PinTarget?
    @State private var editing = false
    @State private var editProfile: LocalProfile?

    enum PinTarget: Identifiable {
        case local(LocalProfile), remote(RemoteProfile)
        var id: String {
            switch self {
            case .local(let p): return "l" + p.id
            case .remote(let r): return "r" + r.cid
            }
        }
        var name: String {
            switch self {
            case .local(let p): return p.name
            case .remote(let r): return r.name
            }
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 22)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    Text("Who’s listening?").font(.system(size: 32, weight: .heavy)).padding(.top, 30)
                    LazyVGrid(columns: columns, spacing: 26) {
                        ForEach(profiles.profiles) { p in
                            Button {
                                if editing { editProfile = p } else if p.hasPin { pinFor = .local(p) } else { profiles.open(p) }
                            } label: {
                                tile(p.initial, p.gradient, p.name, sub: p.hasPin ? "lock.fill" : nil, wiggle: editing,
                                     photo: ProfilePhotos.image(cid: p.cid, small: p.photo))
                            }
                            .buttonStyle(.plain)
                        }
                        Button { creating = true } label: {
                            VStack(spacing: 10) {
                                Circle().strokeBorder(.white.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                                    .overlay(Image(systemName: "plus").font(.system(size: 34, weight: .semibold)).foregroundStyle(Theme.text2))
                                    .frame(width: 96, height: 96)
                                Text("Add profile").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal)

                    if !profiles.remote.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("On your other devices").font(.headline)
                            Text("Profiles saved on your Plex server by the Player website or another phone. Open one here and its likes, playlists and friends come along.")
                                .font(.footnote).foregroundStyle(Theme.text2)
                            LazyVGrid(columns: columns, spacing: 22) {
                                ForEach(profiles.remote) { r in
                                    Button {
                                        if r.pin.isEmpty { profiles.adopt(r) } else { pinFor = .remote(r) }
                                    } label: {
                                        tile(r.initial, r.gradient, r.name, sub: r.pin.isEmpty ? "icloud.and.arrow.down" : "lock.fill", wiggle: false,
                                             photo: ProfilePhotos.decode(r.photo))
                                            .opacity(0.9)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding()
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .padding(.horizontal)
                    }
                    if profiles.lookingRemote || app.status != nil {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(app.status ?? "Looking for your profiles on Plex…").font(.subheadline).foregroundStyle(Theme.text2)
                        }
                        .transition(.opacity)
                    } else if let e = profiles.remoteError, profiles.remote.isEmpty {
                        VStack(spacing: 10) {
                            Text(e).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                            Button("Try again") { Task { await profiles.refreshRemote() } }.font(.subheadline.bold())
                        }
                        .padding(.horizontal)
                    } else if profiles.remoteChecked, profiles.remote.isEmpty, profiles.profiles.isEmpty {
                        Text("No saved profiles on this Plex server yet. Add one, and it'll be saved there for your other devices.")
                            .font(.footnote).foregroundStyle(Theme.text2).multilineTextAlignment(.center).padding(.horizontal, 30)
                    }
                }
                .padding(.bottom, 40)
            }
            .background(Theme.bg)
            .toolbar {
                if !profiles.profiles.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(editing ? "Done" : "Edit") { withAnimation { editing.toggle() } }
                    }
                }
            }
            .refreshable { await profiles.refreshRemote() }
            // again once the server's address is known (a fresh install picks the server before it connects)
            .task(id: app.endpoint?.base) { await profiles.refreshRemote() }
            .animation(.easeInOut(duration: 0.25), value: profiles.lookingRemote)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: profiles.remote.map(\.cid))
            .sheet(isPresented: $creating) {
                ProfileEditor(profile: nil, suggestedName: profiles.profiles.isEmpty ? (AppModel.shared.account?.username ?? "") : "")
            }
            .sheet(item: $editProfile) { p in ProfileEditor(profile: p, suggestedName: "") }
            .sheet(item: $pinFor) { t in
                PinPad(title: "Enter \(t.name)’s PIN") { pin in
                    switch t {
                    case .local(let p):
                        guard profiles.checkPin(p, pin) else { return false }
                        profiles.open(p)
                    case .remote(let r):
                        guard profiles.checkPin(r, pin) else { return false }
                        profiles.adopt(r)
                    }
                    return true
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    private func tile(_ initial: String, _ colors: [Color], _ name: String, sub: String?, wiggle: Bool, photo: UIImage?) -> some View {
        VStack(spacing: 10) {
            ProfileAvatar(initial: initial, colors: colors, size: 96, photo: photo)
                .shadow(color: colors.first?.opacity(0.45) ?? .clear, radius: 16, y: 6)
                .overlay(alignment: .bottomTrailing) {
                    if wiggle {
                        Image(systemName: "pencil.circle.fill").font(.title).foregroundStyle(.white, Theme.card2)
                    } else if let sub {
                        Image(systemName: sub).font(.caption.weight(.bold)).padding(7).background(Theme.card2, in: Circle())
                    }
                }
            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
        }
    }
}

/// New profile, or edit one (name, colour, PIN)
struct ProfileEditor: View {
    let profile: LocalProfile?
    let suggestedName: String
    @EnvironmentObject var profiles: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = 1
    @State private var usePin = false
    @State private var pin = ""
    @State private var confirmDelete = false
    @State private var pick: PhotosPickerItem?
    @State private var newPhoto: UIImage?
    @State private var photoChanged = false
    @State private var loadingPhoto = false
    /// the picture being framed (zoom / move / turn) before it becomes the photo
    @State private var cropping: CropSource?

    private var shownPhoto: UIImage? {
        if photoChanged { return newPhoto }
        return profile.flatMap { ProfilePhotos.image(cid: $0.cid, small: $0.photo) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        ProfileAvatar(initial: String(name.prefix(1)).uppercased(), colors: ProfileColors.gradient(color), size: 110, photo: shownPhoto)
                            .overlay { if loadingPhoto { ProgressView().tint(.white) } }
                        HStack(spacing: 18) {
                            PhotosPicker(selection: $pick, matching: .images) {
                                Label(shownPhoto == nil ? "Add photo" : "Change photo", systemImage: "camera.fill")
                                    .font(.subheadline.weight(.semibold))
                            }
                            if let img = shownPhoto {
                                Button {
                                    cropping = CropSource(image: img)
                                } label: {
                                    Label("Adjust", systemImage: "crop").font(.subheadline.weight(.semibold))
                                }
                                Button("Remove", role: .destructive) {
                                    newPhoto = nil
                                    photoChanged = true
                                }
                                .font(.subheadline.weight(.semibold))
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    TextField("Name", text: $name).font(.title3)
                }
                Section("Colour") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 14) {
                        ForEach(0..<ProfileColors.all.count, id: \.self) { i in
                            Button { color = i } label: {
                                Circle().fill(LinearGradient(colors: ProfileColors.gradient(i), startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(width: 46, height: 46)
                                    .overlay(Circle().stroke(.white, lineWidth: color == i ? 3 : 0).padding(-4))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    Toggle("Lock with a PIN", isOn: $usePin)
                    if usePin {
                        SecureField(profile?.hasPin == true ? "New PIN (leave empty to keep)" : "4–8 digit PIN", text: $pin)
                            .keyboardType(.numberPad)
                    }
                } footer: {
                    Text("Works on the website too — it’s the same profile everywhere. Your photo shows for your friends in Player.")
                }
                if let p = profile {
                    Section {
                        Button("Remove from this iPhone", role: .destructive) { Task { await profiles.remove(p, everywhere: false); dismiss() } }
                        Button("Delete everywhere", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(profile == nil ? "New profile" : "Edit profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(profile == nil ? "Create" : "Save") { done() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (usePin && profile?.hasPin != true && pin.count < 4))
                }
            }
            .fullScreenCover(item: $cropping) { src in
                PhotoCropper(image: src.image) { out in
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
                        newPhoto = out
                        photoChanged = true
                    }
                }
            }
            .confirmationDialog("Delete this profile on every device? Its likes, playlists and friends go too.", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete everywhere", role: .destructive) {
                    if let p = profile { Task { await profiles.remove(p, everywhere: true); dismiss() } }
                }
            }
            .onChange(of: pick) { item in
                guard let item else { return }
                loadingPhoto = true
                Task {
                    if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) {
                        // big photos are shrunk first so framing stays smooth
                        cropping = CropSource(image: PhotoCropper.fit(img, max: 2000))
                    }
                    loadingPhoto = false
                    pick = nil
                }
            }
            .onAppear {
                name = profile?.name ?? suggestedName
                color = profile?.color ?? Int.random(in: 0..<ProfileColors.all.count)
                usePin = profile?.hasPin ?? false
            }
        }
    }

    private func done() {
        let n = name.trimmingCharacters(in: .whitespaces)
        if let p = profile {
            let newPin: String?? = !usePin ? .some(nil) : (pin.isEmpty ? nil : .some(pin))
            profiles.update(p.id, name: n, color: color, pin: newPin)
            if photoChanged { profiles.setPhoto(p.id, newPhoto) }
        } else {
            let p = profiles.create(name: n, color: color, pin: usePin ? pin : nil)
            if photoChanged, let newPhoto { profiles.setPhoto(p.id, newPhoto) }
        }
        dismiss()
    }
}

/// A big friendly number pad
struct PinPad: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let title: String
    let check: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var shake: CGFloat = 0

    var body: some View {
        VStack(spacing: 22) {
            Text(title).font(.title3.bold()).padding(.top, 28)
            HStack(spacing: 14) {
                ForEach(0..<max(4, pin.count), id: \.self) { i in
                    Circle().fill(i < pin.count ? Color.white : Color.white.opacity(0.2)).frame(width: 14, height: 14)
                }
            }
            .modifier(Shake(amount: shake))
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(84)), count: 3), spacing: 14) {
                ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9", "⌫", "0", "OK"], id: \.self) { k in
                    Button { tap(k) } label: {
                        Text(k).font(.system(size: k == "OK" ? 20 : 28, weight: k == "OK" ? .bold : .medium, design: .rounded))
                            .frame(width: 72, height: 66)
                            .background(k == "OK" ? Theme.accent : Theme.card2, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .background(Theme.bg)
    }

    private func tap(_ k: String) {
        if k == "⌫" { if !pin.isEmpty { pin.removeLast() }; return }
        if k == "OK" {
            if !check(pin) { wrong() } else { dismiss() }
            return
        }
        guard pin.count < 8 else { return }
        pin += k
        // the right PIN opens straight away; a wrong one waits for OK (PINs can be 4–8 digits)
        if pin.count >= 4, check(pin) { dismiss() }
    }

    private func wrong() {
        withAnimation(.default) { shake += 1 }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { pin = "" }
    }
}

struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(amount * .pi * 4), y: 0))
    }
}


struct CropSource: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Frame a profile picture: pinch to zoom, drag to move, turn it a quarter at a time
struct PhotoCropper: View {
    /// redraws when the accent color moves (RGB / Album colors)
    @ObservedObject private var accentLive = AccentLive.shared
    let image: UIImage
    let done: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var img: UIImage
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var offsetBase: CGSize = .zero

    init(image: UIImage, done: @escaping (UIImage) -> Void) {
        self.image = image
        self.done = done
        _img = State(initialValue: image)
    }

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width - 40, g.size.height - 260)
            let base = side / max(1, min(img.size.width, img.size.height))
            let shown = CGSize(width: img.size.width * base * zoom, height: img.size.height * base * zoom)
            VStack(spacing: 22) {
                HStack {
                    Button("Cancel") { dismiss() }
                    Spacer()
                    Text("Move and scale").font(.headline)
                    Spacer()
                    Button("Use") {
                        done(render(side: side, base: base))
                        dismiss()
                    }
                    .font(.headline)
                }
                .padding(.horizontal)
                Spacer(minLength: 0)
                ZStack {
                    Image(uiImage: img)
                        .resizable()
                        .frame(width: shown.width, height: shown.height)
                        .offset(offset)
                    // everything outside the circle is dimmed
                    Rectangle().fill(.black.opacity(0.6))
                        .mask(
                            ZStack {
                                Rectangle()
                                Circle().frame(width: side, height: side).blendMode(.destinationOut)
                            }
                            .compositingGroup()
                        )
                        .allowsHitTesting(false)
                    Circle().stroke(.white.opacity(0.85), lineWidth: 2).frame(width: side, height: side).allowsHitTesting(false)
                }
                .frame(width: g.size.width, height: side + 120)
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    SimultaneousGesture(
                        DragGesture()
                            .onChanged { v in
                                offset = clamped(CGSize(width: offsetBase.width + v.translation.width, height: offsetBase.height + v.translation.height),
                                                 shown: shown, side: side)
                            }
                            .onEnded { _ in offsetBase = offset },
                        MagnificationGesture()
                            .onChanged { m in zoom = min(6, max(1, zoomBase * m)) }
                            .onEnded { _ in
                                zoomBase = zoom
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                    offset = clamped(offset, shown: CGSize(width: img.size.width * base * zoom, height: img.size.height * base * zoom), side: side)
                                }
                                offsetBase = offset
                            }
                    )
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        zoom = zoom > 1.05 ? 1 : 2
                        zoomBase = zoom
                        offset = clamped(offset, shown: CGSize(width: img.size.width * base * zoom, height: img.size.height * base * zoom), side: side)
                        offsetBase = offset
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 30) {
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            img = Self.turn(img)
                            zoom = 1; zoomBase = 1; offset = .zero; offsetBase = .zero
                        }
                    } label: {
                        Label("Turn", systemImage: "rotate.left").font(.subheadline.weight(.semibold))
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "minus.magnifyingglass")
                        Slider(value: Binding(get: { zoom }, set: { z in
                            zoom = z
                            zoomBase = z
                            offset = clamped(offset, shown: CGSize(width: img.size.width * base * z, height: img.size.height * base * z), side: side)
                            offsetBase = offset
                        }), in: 1...6)
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .foregroundStyle(Theme.text2)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .padding(.top, 12)
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(Theme.accent)
    }

    /// the picture always covers the circle
    private func clamped(_ o: CGSize, shown: CGSize, side: CGFloat) -> CGSize {
        let mx = max(0, (shown.width - side) / 2), my = max(0, (shown.height - side) / 2)
        return CGSize(width: min(mx, max(-mx, o.width)), height: min(my, max(-my, o.height)))
    }

    /// the framed square, 640 px
    private func render(side: CGFloat, base: CGFloat) -> UIImage {
        let scale = base * zoom                          // view points per image point
        let cropSide = side / scale                      // in image points
        let cx = img.size.width / 2 - offset.width / scale
        let cy = img.size.height / 2 - offset.height / scale
        let origin = CGPoint(x: cx - cropSide / 2, y: cy - cropSide / 2)
        let out: CGFloat = 640
        let k = out / cropSide
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: out, height: out), format: f).image { _ in
            img.draw(in: CGRect(x: -origin.x * k, y: -origin.y * k, width: img.size.width * k, height: img.size.height * k))
        }
    }

    static func turn(_ i: UIImage) -> UIImage {
        let s = CGSize(width: i.size.height, height: i.size.width)
        let f = UIGraphicsImageRendererFormat()
        f.scale = i.scale
        return UIGraphicsImageRenderer(size: s, format: f).image { ctx in
            ctx.cgContext.translateBy(x: 0, y: s.height)
            ctx.cgContext.rotate(by: -.pi / 2)
            i.draw(in: CGRect(origin: .zero, size: i.size))
        }
    }

    static func fit(_ i: UIImage, max m: CGFloat) -> UIImage {
        let big = max(i.size.width, i.size.height)
        guard big > m else { return i }
        let k = m / big
        let s = CGSize(width: (i.size.width * k).rounded(), height: (i.size.height * k).rounded())
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: s, format: f).image { _ in i.draw(in: CGRect(origin: .zero, size: s)) }
    }
}
