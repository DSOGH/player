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
                    if profiles.cloudBusy { ProgressView() }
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
            .task { await profiles.refreshRemote() }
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
                            if shownPhoto != nil {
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
                        newPhoto = ProfilePhotos.square(img, side: 640)
                        photoChanged = true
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
