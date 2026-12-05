import SwiftUI

@main
struct RahmanChatApp: App {
    @StateObject private var store = ChatStore()

    var body: some Scene {
        WindowGroup {
            Group {
                if store.user == nil { LoginScreen() } else { InboxScreen() }
            }
            .environmentObject(store)
            .tint(Palette.blue)
            .preferredColorScheme(.light)
            .task { await store.restore() }
            .alert("Rahman Chat", isPresented: Binding(
                get: { store.error != nil },
                set: { if !$0 { store.error = nil } }
            )) {
                Button("OK", role: .cancel) { store.error = nil }
            } message: { Text(store.error ?? "") }
        }
    }
}

enum Palette {
    static let blue = Color(red: 0.13, green: 0.34, blue: 0.89)
    static let ink = Color(red: 0.07, green: 0.10, blue: 0.18)
    static let muted = Color(red: 0.34, green: 0.40, blue: 0.50)
    static let wash = Color(red: 0.94, green: 0.96, blue: 1)
    static let line = Color(red: 0.89, green: 0.92, blue: 0.97)
}

struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 47)
            .foregroundStyle(.white)
            .background(Palette.blue.opacity(configuration.isPressed ? 0.76 : 1), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct BrandMark: View {
    var size: CGFloat = 46

    var body: some View {
        Image(systemName: "bubble.left.and.bubble.right.fill")
            .font(.system(size: size * 0.46, weight: .semibold))
            .frame(width: size, height: size)
            .foregroundStyle(.white)
            .background(Palette.blue.gradient, in: RoundedRectangle(cornerRadius: size * 0.27))
            .accessibilityHidden(true)
    }
}

struct MemberAvatar: View {
    let member: Member?
    var size: CGFloat = 43
    var group = false

    var body: some View {
        ZStack {
            Circle().fill(Palette.wash)
            if let image = imageFromPhoto(member?.avatar) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if group {
                Image(systemName: "person.2.fill").font(.system(size: size * 0.39, weight: .semibold))
            } else {
                Text(member?.initials ?? "?").font(.system(size: size * 0.31, weight: .bold))
            }
        }
        .foregroundStyle(Palette.blue)
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct LoginScreen: View {
    @EnvironmentObject private var store: ChatStore
    @State private var email = ""
    @State private var password = ""
    @State private var invite = ""
    @State private var showInvite = false

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    banner
                    VStack(alignment: .leading, spacing: 17) {
                        Text(showInvite ? "Activate your invite" : "Welcome back")
                            .font(.system(size: 33, weight: .bold))
                            .tracking(-1.45)
                            .accessibilityAddTraits(.isHeader)
                        Text(showInvite ? "Enter the code from your invitation and choose a password." : "Sign in to your private circle.")
                            .foregroundStyle(Palette.muted).font(.subheadline)
                        field("Server address", icon: "server.rack") {
                            TextField("https://chat.example.com", text: $store.server)
                                .accessibilityIdentifier("serverField").keyboardType(.URL)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                        field("Email address", icon: "envelope") {
                            TextField("you@example.com", text: $email)
                                .accessibilityIdentifier("emailField").keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textContentType(.username)
                        }
                        field("Password", icon: "lock") {
                            SecureField("Enter your password", text: $password)
                                .accessibilityIdentifier("passwordField")
                                .textContentType(showInvite ? .newPassword : .password)
                        }
                        if showInvite {
                            field("Invitation code", icon: "key") {
                                TextField("Paste your invitation code", text: $invite)
                                    .accessibilityIdentifier("inviteField")
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                        }
                        Button {
                            let chosen = showInvite ? invite : ""
                            if showInvite && chosen.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                store.error = "Enter your invitation code."
                                return
                            }
                            store.perform {
                                try await store.login(email: email, password: password, invitation: chosen)
                                password = ""
                            }
                        } label: {
                            if store.busy { ProgressView().tint(.white) }
                            else { Label(showInvite ? "Activate and sign in" : "Sign in", systemImage: "arrow.right") }
                        }
                        .buttonStyle(PrimaryButton()).disabled(store.busy)
                        .accessibilityIdentifier("signIn")
                        Button(showInvite ? "Back to sign in" : "I have an invitation") { showInvite.toggle() }
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("showInvite")
                        Label("Invite-only access", systemImage: "lock.shield")
                            .font(.footnote).foregroundStyle(Palette.muted)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(24)
                }
                .frame(maxWidth: 490)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, geometry.size.width > 590 ? 32 : 0)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(.white)
        .foregroundStyle(Palette.ink)
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 11) {
                BrandMark(size: 39)
                Text("Rahman Chat").font(.headline).tracking(-0.4)
            }
            Text("Closer together.\nJust between us.")
                .font(.system(size: 33, weight: .bold)).tracking(-1.6)
                .fixedSize(horizontal: false, vertical: true)
            Label("End-to-end encrypted messages", systemImage: "checkmark.shield")
                .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.84))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 25).padding(.vertical, 24)
        .foregroundStyle(.white)
        .background {
            ZStack(alignment: .trailing) {
                LinearGradient(colors: [Palette.ink, Color(red: 0.10, green: 0.25, blue: 0.61)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RoundedRectangle(cornerRadius: 30).strokeBorder(.white.opacity(0.19))
                    .frame(width: 141, height: 141).rotationEffect(.degrees(-24)).offset(x: 47, y: -14)
                Image(systemName: "lock.shield")
                    .font(.system(size: 72, weight: .thin)).rotationEffect(.degrees(-14))
                    .foregroundStyle(.white.opacity(0.2)).padding(.trailing, 18)
            }
        }
        .clipped()
    }

    private func field<Field: View>(_ label: String, icon: String, @ViewBuilder content: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.footnote.weight(.semibold))
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(Palette.muted).accessibilityHidden(true)
                content().font(.subheadline).accessibilityLabel(label)
            }
            .padding(.horizontal, 12).frame(minHeight: 45)
            .background(Palette.wash, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
