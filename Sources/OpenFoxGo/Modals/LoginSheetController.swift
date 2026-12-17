import AppKit
import Combine
import CoreImage
import Foundation
import YehuGoKit

/// Native macOS sheet for authenticating with FoxWQ (Password / SMS / Email / Token / QR + Multi-account selection).
@MainActor
final class LoginSheetController: NSViewController {
    private let store: AppStore
    private let addingAccount: Bool
    private var cancellables = Set<AnyCancellable>()
    private var isSubmitting = false
    private var requestingCode = false
    private var switchingUID: Int64?
    private var hasSubmitted = false
    private var isBusy: Bool { isSubmitting || requestingCode || store.context.isLoggingIn }

    private let savedAccountPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let methodSegment = NSSegmentedControl(labels: ["密码", "短信", "邮箱", "Token", "扫码"], trackingMode: .selectOne, target: nil, action: nil)
    private let formHost = NSView()

    // Password fields
    private let pwPane = NSView()
    private let pwAccountField = UIFactory.textField(placeholder: "用户名 / 手机号")
    private let pwPasswordField = UIFactory.textField(placeholder: "密码", secure: true)

    // SMS fields
    private let smsPane = NSView()
    private let smsAreaField = UIFactory.textField(placeholder: "86")
    private let smsPhoneField = UIFactory.textField(placeholder: "手机号码")
    private let smsCodeField = UIFactory.textField(placeholder: "6 位短信验证码")
    private let smsSendBtn = UIFactory.button(title: "获取验证码", controlSize: .small)

    // Email fields
    private let emailPane = NSView()
    private let emailField = UIFactory.textField(placeholder: "电子邮箱地址")
    private let emailCodeField = UIFactory.textField(placeholder: "邮箱验证码")
    private let emailSendBtn = UIFactory.button(title: "发送验证码", controlSize: .small)

    // Token fields
    private let tokenPane = NSView()
    private let uidField = UIFactory.textField(placeholder: "数字 UID")
    private let tokenField = UIFactory.textField(placeholder: "会话 Token", secure: true)

    // QR pane
    private let qrPane = NSView()
    private let qrImageView = NSImageView()
    private let qrRefreshBtn = UIFactory.button(title: "刷新二维码", symbol: "qrcode", controlSize: .small)

    // Multi-account picker (shown only when a phone number has 2+ FoxWQ accounts)
    private let multiCard = CardView()
    private let multiStack = UIFactory.vStack(spacing: 6, alignment: .leading)

    // Persistence & actions
    private let rememberCheck = NSButton(checkboxWithTitle: "在本机记住此账号", target: nil, action: nil)
    private let autoLoginCheck = NSButton(checkboxWithTitle: "启动时自动重连", target: nil, action: nil)
    private let feedbackLabel = UIFactory.label("", size: 12, color: StudioTheme.secondaryText, lines: 2)
    private let submitBtn = UIFactory.button(title: "登录并连接", prominent: true)
    private let cancelBtn = UIFactory.button(title: "取消")
    private let spinner = NSProgressIndicator()

    init(store: AppStore, addingAccount: Bool = false, retry: Bool = false) {
        self.store = store
        self.addingAccount = addingAccount
        self.hasSubmitted = retry
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 420))
        setupUI()
        prefillSaved()
        bindStore()
        renderState()
    }

    private func setupUI() {
        let title = UIFactory.label(addingAccount ? "添加野狐账号" : "登录野狐围棋", size: 18, weight: .bold)
        savedAccountPicker.autoenablesItems = false
        savedAccountPicker.target = self
        savedAccountPicker.action = #selector(pickSavedAccount)
        savedAccountPicker.setAccessibilityLabel("已保存账号")

        methodSegment.segmentStyle = .rounded
        methodSegment.selectedSegment = 0
        methodSegment.target = self
        methodSegment.action = #selector(methodChanged)

        buildSubPanes()
        for p in [pwPane, smsPane, emailPane, tokenPane, qrPane] {
            formHost.addAutoLayoutSubview(p)
            p.pinEdges(to: formHost)
            p.isHidden = (p !== pwPane)
        }

        // Multi-account container
        multiCard.cornerRadius = 10
        multiCard.fillColor = StudioTheme.indigo.withAlphaComponent(0.07)
        multiCard.borderColor = StudioTheme.indigo.withAlphaComponent(0.3)
        multiCard.isHidden = true
        multiCard.addAutoLayoutSubview(multiStack)
        multiStack.pinEdges(to: multiCard, insets: .init(top: 10, left: 10, bottom: 10, right: 10))

        rememberCheck.controlSize = .small
        autoLoginCheck.controlSize = .small
        rememberCheck.target = self
        rememberCheck.action = #selector(rememberChanged)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        cancelBtn.target = self
        cancelBtn.action = #selector(closeSheet)
        cancelBtn.keyEquivalent = "\u{1b}"
        submitBtn.target = self
        submitBtn.action = #selector(submitLogin)
        submitBtn.keyEquivalent = "\r"

        let footerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            spinner, feedbackLabel, UIFactory.spacer(), cancelBtn, submitBtn
        ])

        let mainStack = UIFactory.vStack(spacing: 12, alignment: .leading, views: [
            title,
            savedAccountPicker,
            methodSegment,
            formHost,
            multiCard,
            UIFactory.hStack(spacing: 14, views: [rememberCheck, autoLoginCheck]),
            UIFactory.divider(),
            footerRow,
        ])
        for v in [savedAccountPicker, methodSegment, formHost, multiCard, footerRow] {
            v.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        }
        formHost.heightAnchor.constraint(greaterThanOrEqualToConstant: 118).isActive = true

        view.addAutoLayoutSubview(mainStack)
        mainStack.pinEdges(to: view, insets: .init(top: 20, left: 22, bottom: 18, right: 22))
    }

    private func buildSubPanes() {
        // 1. Password
        let pwStack = UIFactory.vStack(spacing: 10, alignment: .leading, views: [
            UIFactory.label("账号 / 手机号", size: 11, weight: .medium, color: StudioTheme.secondaryText),
            pwAccountField,
            UIFactory.label("密码", size: 11, weight: .medium, color: StudioTheme.secondaryText),
            pwPasswordField,
        ])
        pwAccountField.widthAnchor.constraint(equalTo: pwStack.widthAnchor).isActive = true
        pwPasswordField.widthAnchor.constraint(equalTo: pwStack.widthAnchor).isActive = true
        pwPane.addAutoLayoutSubview(pwStack)
        pwStack.pinEdges(to: pwPane)

        // 2. SMS
        smsAreaField.widthAnchor.constraint(equalToConstant: 56).isActive = true
        smsSendBtn.target = self
        smsSendBtn.action = #selector(sendSMSCode)
        let phoneRow = UIFactory.hStack(spacing: 8, views: [smsAreaField, smsPhoneField])
        let codeRow = UIFactory.hStack(spacing: 8, views: [smsCodeField, smsSendBtn])
        let smsStack = UIFactory.vStack(spacing: 10, alignment: .leading, views: [
            UIFactory.label("区号与手机号", size: 11, weight: .medium, color: StudioTheme.secondaryText),
            phoneRow,
            UIFactory.label("短信验证码", size: 11, weight: .medium, color: StudioTheme.secondaryText),
            codeRow,
        ])
        phoneRow.widthAnchor.constraint(equalTo: smsStack.widthAnchor).isActive = true
        codeRow.widthAnchor.constraint(equalTo: smsStack.widthAnchor).isActive = true
        smsPane.addAutoLayoutSubview(smsStack)
        smsStack.pinEdges(to: smsPane)

        // 3. Email
        emailSendBtn.target = self
        emailSendBtn.action = #selector(sendEmailCode)
        let eCodeRow = UIFactory.hStack(spacing: 8, views: [emailCodeField, emailSendBtn])
        let emailStack = UIFactory.vStack(spacing: 10, alignment: .leading, views: [
            UIFactory.label("电子邮箱", size: 11, weight: .medium, color: StudioTheme.secondaryText),
            emailField,
            UIFactory.label("邮箱验证码", size: 11, weight: .medium, color: StudioTheme.secondaryText),
            eCodeRow,
        ])
        emailField.widthAnchor.constraint(equalTo: emailStack.widthAnchor).isActive = true
        eCodeRow.widthAnchor.constraint(equalTo: emailStack.widthAnchor).isActive = true
        emailPane.addAutoLayoutSubview(emailStack)
        emailStack.pinEdges(to: emailPane)

        // 4. Token
        let tokStack = UIFactory.vStack(spacing: 10, alignment: .leading, views: [
            UIFactory.label("野狐 UID", size: 11, weight: .medium, color: StudioTheme.secondaryText),
            uidField,
            UIFactory.label("会话 Token", size: 11, weight: .medium, color: StudioTheme.secondaryText),
            tokenField,
        ])
        uidField.widthAnchor.constraint(equalTo: tokStack.widthAnchor).isActive = true
        tokenField.widthAnchor.constraint(equalTo: tokStack.widthAnchor).isActive = true
        tokenPane.addAutoLayoutSubview(tokStack)
        tokStack.pinEdges(to: tokenPane)

        // 5. QR
        qrImageView.imageScaling = .scaleProportionallyUpOrDown
        qrImageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            qrImageView.widthAnchor.constraint(equalToConstant: 120),
            qrImageView.heightAnchor.constraint(equalToConstant: 120),
        ])
        qrRefreshBtn.target = self
        qrRefreshBtn.action = #selector(refreshQR)
        let qrStack = UIFactory.hStack(spacing: 14, alignment: .centerY, views: [
            qrImageView,
            UIFactory.vStack(spacing: 8, alignment: .leading, views: [
                UIFactory.label("请使用野狐围棋移动端扫码登录", size: 13, weight: .semibold),
                UIFactory.label("点击右侧按钮拉取最新登录二维码", size: 11, color: StudioTheme.secondaryText),
                qrRefreshBtn,
            ]),
        ])
        qrPane.addAutoLayoutSubview(qrStack)
        qrStack.pinEdges(to: qrPane)
    }

    private func prefillSaved() {
        let c = store.context.savedCredentials
        rememberCheck.state = c.rememberCredentials ? .on : .off
        autoLoginCheck.state = c.rememberCredentials && c.autoLoginOnLaunch ? .on : .off
        smsAreaField.stringValue = "86"
        guard !addingAccount else { return }
        pwAccountField.stringValue = c.loginAccount
        smsAreaField.stringValue = c.smsAreaCode.isEmpty ? "86" : c.smsAreaCode
        smsPhoneField.stringValue = c.smsPhone
        emailField.stringValue = c.email
        uidField.stringValue = c.lastUID
    }

    private func bindStore() {
        store.didChange
            .filter { $0 == .auth }
            .sink { [weak self] _ in self?.renderState() }
            .store(in: &cancellables)
    }

    private func renderSavedAccounts() {
        let accounts = store.context.savedAccounts
        savedAccountPicker.isHidden = accounts.isEmpty
        savedAccountPicker.removeAllItems()
        guard !accounts.isEmpty else { return }
        let current = store.context.isConnectedFGW ? store.context.myUID : nil
        savedAccountPicker.addItem(withTitle: "选择已保存的账号…")
        savedAccountPicker.lastItem?.isEnabled = false
        for account in accounts {
            let name = account.displayName
            savedAccountPicker.addItem(withTitle: account.uid == current ? "\(name)（当前账号）" : name)
            savedAccountPicker.lastItem?.tag = Int(account.uid)
            savedAccountPicker.lastItem?.isEnabled = account.uid != current
        }
        if let uid = switchingUID ?? current {
            savedAccountPicker.selectItem(withTag: Int(uid))
        }
        savedAccountPicker.isEnabled = !isBusy && accounts.contains { $0.uid != current }
    }

    private func renderState() {
        renderSavedAccounts()
        feedbackLabel.stringValue = addingAccount && !hasSubmitted ? "" : store.context.authFeedback
        let controls: [NSControl] = [methodSegment, submitBtn, smsSendBtn, emailSendBtn, qrRefreshBtn, rememberCheck]
        for control in controls {
            control.isEnabled = !isBusy
        }
        autoLoginCheck.isEnabled = !isBusy && rememberCheck.state == .on
        cancelBtn.isEnabled = !isSubmitting
        if isBusy {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }

        // Render multi-account choices if any
        for v in multiStack.arrangedSubviews {
            multiStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        if (!addingAccount || hasSubmitted) && !store.context.pendingMultiAccounts.isEmpty {
            multiCard.isHidden = false
            multiStack.addArrangedSubview(UIFactory.label("请选择要登录的野狐子账号：", size: 12, weight: .semibold))
            for (idx, acct) in store.context.pendingMultiAccounts.enumerated() {
                let btn = UIFactory.button(
                    title: "\(acct.displayName)  (UID \(acct.uid))",
                    symbol: "person.crop.circle",
                    prominent: idx == 0,
                    controlSize: .small,
                    target: self,
                    action: #selector(pickMultiAccount(_:))
                )
                btn.tag = Int(acct.uid)
                btn.isEnabled = !isBusy && acct.isSelectable
                multiStack.addArrangedSubview(btn)
                btn.widthAnchor.constraint(equalTo: multiStack.widthAnchor).isActive = true
            }
        } else {
            multiCard.isHidden = true
        }

        if let urlStr = store.context.qrCodeURL, let img = Self.makeQRImage(from: urlStr) {
            qrImageView.image = img
        }
    }

    private static func makeQRImage(from text: String) -> NSImage? {
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        let rep = NSCIImageRep(ciImage: scaled)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }

    // MARK: - Actions

    @objc private func methodChanged() {
        let panes = [pwPane, smsPane, emailPane, tokenPane, qrPane]
        let idx = max(0, min(panes.count - 1, methodSegment.selectedSegment))
        for (i, p) in panes.enumerated() { p.isHidden = (i != idx) }
        submitBtn.isHidden = (idx == 4)
        if idx == 4 && store.context.qrCodeURL == nil {
            refreshQR()
        }
    }

    @objc private func rememberChanged() {
        if rememberCheck.state == .off { autoLoginCheck.state = .off }
        autoLoginCheck.isEnabled = !isBusy && rememberCheck.state == .on
    }

    private func requestCode(_ request: @escaping @MainActor (AppStore) async -> Void) {
        guard !isBusy else { return }
        requestingCode = true
        hasSubmitted = true
        renderState()
        Task { [weak self, store] in
            await request(store)
            self?.requestingCode = false
            self?.renderState()
        }
    }

    @objc private func sendSMSCode() {
        let area = smsAreaField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let phone = smsPhoneField.stringValue
        requestCode { _ = await $0.requestSMSCode(phone: phone, nationCode: area.isEmpty ? "86" : area) }
    }

    @objc private func sendEmailCode() {
        let email = emailField.stringValue
        requestCode { _ = await $0.requestEmailCode(email: email) }
    }

    @objc private func refreshQR() {
        requestCode { await $0.fetchLoginQRCode() }
    }

    private func performLogin(_ login: @escaping @MainActor (AppStore, AppStore.LoginPreferences) async -> Void) {
        guard !isBusy else { return }
        isSubmitting = true
        hasSubmitted = true
        let preferences = AppStore.LoginPreferences(remember: rememberCheck.state == .on, autoLogin: autoLoginCheck.state == .on)
        renderState()
        Task { [weak self, store] in
            let revision = store.loginRevision
            await login(store, preferences)
            guard let self else { return }
            self.isSubmitting = false
            self.switchingUID = nil
            if store.loginRevision != revision {
                self.closeSheet()
            } else {
                self.renderState()
            }
        }
    }

    @objc private func pickSavedAccount() {
        guard !isBusy, let item = savedAccountPicker.selectedItem else { return }
        let uid = Int64(item.tag)
        guard store.context.savedAccounts.contains(where: { $0.uid == uid }),
              !store.context.isConnectedFGW || store.context.myUID != uid else { return }
        switchingUID = uid
        for field in [pwAccountField, pwPasswordField, smsPhoneField, smsCodeField, emailField, emailCodeField, tokenField] {
            field.stringValue = ""
        }
        uidField.stringValue = String(uid)
        performLogin { store, _ in await store.switchAccount(to: uid) }
    }

    @objc private func submitLogin() {
        guard !isBusy else { return }
        switch methodSegment.selectedSegment {
        case 0:
            let account = pwAccountField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let password = pwPasswordField.stringValue
            guard !account.isEmpty, !password.isEmpty else {
                feedbackLabel.stringValue = "请输入账号与密码"
                return
            }
            performLogin { await $0.loginWithPassword(account: account, password: password, preferences: $1) }
        case 1:
            let area = smsAreaField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let phone = smsPhoneField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let code = smsCodeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phone.isEmpty, !code.isEmpty else {
                feedbackLabel.stringValue = "请输入手机号和短信验证码"
                return
            }
            performLogin { await $0.loginWithSMS(phone: phone, code: code, nationCode: area.isEmpty ? "86" : area, preferences: $1) }
        case 2:
            let email = emailField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let code = emailCodeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !email.isEmpty, !code.isEmpty else {
                feedbackLabel.stringValue = "请输入邮箱和验证码"
                return
            }
            performLogin { await $0.loginWithEmail(email: email, code: code, preferences: $1) }
        case 3:
            let uid = Int64(uidField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            let token = tokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard uid > 0, !token.isEmpty else {
                feedbackLabel.stringValue = "请输入有效的 UID 与 Token"
                return
            }
            performLogin { await $0.loginWithToken(uid: uid, token: token, preferences: $1) }
        default:
            break
        }
    }

    @objc private func pickMultiAccount(_ sender: NSButton) {
        guard let account = store.context.pendingMultiAccounts.first(where: { $0.uid == Int64(sender.tag) }),
              account.isSelectable else { return }
        performLogin { await $0.selectMultiAccount(account, preferences: $1) }
    }

    @objc private func closeSheet() {
        guard !isSubmitting else { return }
        dismiss(nil)
    }
}
