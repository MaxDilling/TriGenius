import SwiftUI

// MARK: - Garmin Login Section

/// Garmin sign-in, or once connected the account row, `connected` (the rows that
/// need the account) and Sign out last.
struct GarminLoginSection<Connected: View>: View {
    @ObservedObject var settings: AppSettings
    @ViewBuilder let connected: Connected

    @State private var password = ""
    @State private var mfaCode = ""
    @State private var needsMFA = false
    @State private var working: Step?
    @State private var statusMessage: String?
    @State private var isError = false
    @State private var isConnected = false

    private enum Step { case login, mfa }

    var body: some View {
        Group {
            if isConnected {
                Label {
                    Text(settings.garminEmail.isEmpty ? "Connected" : "Connected as \(settings.garminEmail)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.Palette.success)
                }
                connected
                Button(role: .destructive) {
                    Task { await logout() }
                } label: {
                    Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                        .foregroundStyle(Theme.Palette.danger)
                }
            } else {
                TextField("Garmin email", text: $settings.garminEmail)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    #endif
                    .textContentType(.username)
                    .disableAutocorrection(true)
                    .disabled(needsMFA)

                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .disabled(needsMFA)

                if needsMFA {
                    TextField("MFA code (from email)", text: $mfaCode)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .textContentType(.oneTimeCode)
                    Button {
                        Task { await submitMFA() }
                    } label: {
                        if working == .mfa {
                            ProgressView()
                        } else {
                            Label("Confirm code", systemImage: "key.fill")
                        }
                    }
                    .disabled(working != nil || mfaCode.isEmpty)
                }
                Button {
                    Task { await login() }
                } label: {
                    if working == .login {
                        ProgressView()
                    } else if needsMFA {
                        Label("Resend code", systemImage: "arrow.clockwise")
                    } else {
                        Label("Connect to Garmin", systemImage: "link")
                    }
                }
                .disabled(working != nil || settings.garminEmail.isEmpty || password.isEmpty)
            }

            if let statusMessage {
                Label(statusMessage, systemImage: isError ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(isError ? .orange : .secondary)
                    .font(.caption)
            }
        }
        .task { isConnected = await GarminAuth.shared.isAuthenticated }
    }

    private func login() async {
        working = .login
        // Garmin's Cloudflare WAF forces a 5–20s delay between the sign-in page
        // load and the credential submit, so the login deliberately takes a while.
        statusMessage = "Connecting to Garmin… this takes about 5–20 seconds."
        isError = false
        defer { working = nil }
        do {
            try await GarminAuth.shared.login(email: settings.garminEmail, password: password)
            await finishConnected()
        } catch GarminAuthError.mfaRequired {
            needsMFA = true
            mfaCode = ""
            statusMessage = GarminAuthError.mfaRequired.errorDescription
            isError = false
        } catch {
            // A failed login drops GarminAuth's pending challenge — an old code can't be confirmed.
            needsMFA = false
            statusMessage = error.localizedDescription
            isError = true
        }
    }

    private func submitMFA() async {
        working = .mfa
        statusMessage = nil
        isError = false
        defer { working = nil }
        do {
            try await GarminAuth.shared.resumeLogin(code: mfaCode)
            await finishConnected()
        } catch {
            statusMessage = (error as? GarminAuthError)?.errorDescription ?? error.localizedDescription
            isError = true
        }
    }

    private func finishConnected() async {
        password = ""
        mfaCode = ""
        needsMFA = false
        isConnected = true
        isError = false
        statusMessage = nil
    }

    private func logout() async {
        await GarminAuth.shared.logout()
        isConnected = false
        statusMessage = "Signed out."
        isError = false
    }
}

extension GarminLoginSection where Connected == EmptyView {
    init(settings: AppSettings) { self.init(settings: settings) { EmptyView() } }
}
