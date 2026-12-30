//
//  ViewController.swift
//  DemoApp
//
//  Purpose: the demo screen: collects group, port, key, interface, hop limit and payload
//  limit, sends a typed message through LCLogCaster, and surfaces the error a real app has
//  to handle.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

import Darwin
import LogCast
import UIKit

final class ViewController: UIViewController {

    private enum Constants {
        // Legacy default key, kept so this demo interoperates with receivers
        // that still expect the flipped indexed-XOR default. Set to nil for a
        // clear-text receiver.
        static let defaultEncryptionKey: String? = "LogCast"
        static let preferredInterfaceName = "en0"
        static let maximumPayloadSize: UInt = 5_000
    }

    private struct Endpoint: Equatable {
        let group: String
        let port: UInt
        let source: String
        let timeToLive: UInt
    }

    private struct PendingSend {
        let message: String
        let endpoint: Endpoint
    }

    private enum StatusStyle {
        case ready
        case waiting
        case success
        case error

        var color: UIColor {
            switch self {
            case .ready:
                return .systemGray
            case .waiting:
                return .systemOrange
            case .success:
                return .systemGreen
            case .error:
                return .systemRed
            }
        }
    }

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let groupField = UITextField()
    private let portField = UITextField()
    private let sourceField = UITextField()
    private let timeToLiveField = UITextField()
    private let messageTextView = UITextView()
    private let messagePlaceholderLabel = UILabel()
    private let sendButton = UIButton(type: .system)
    private let statusIndicator = UIView()
    private let statusTitleLabel = UILabel()
    private let statusDetailLabel = UILabel()
    private let settingsButton = UIButton(type: .system)

    private var caster: LCLogCaster?
    private var activeEndpoint: Endpoint?
    private var notificationObservers: [NSObjectProtocol] = []
    private var pendingSendRetry: DispatchWorkItem?
    private var pendingPermissionSend: PendingSend?

    override func viewDidLoad() {
        super.viewDidLoad()
        configureView()
        configureKeyboardHandling()
        updateStatus(.ready, title: "Ready to send", detail: "Enter a message and send it to the multicast receiver.")
    }

    deinit {
        pendingSendRetry?.cancel()
        caster?.stop()
        notificationObservers.forEach(NotificationCenter.default.removeObserver)
    }

    private func configureView() {
        title = "LogCast"
        view.backgroundColor = .systemGroupedBackground

        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 20
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 24),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor)
        ])

        let preferredWidth = contentStack.widthAnchor.constraint(
            equalTo: scrollView.frameLayoutGuide.widthAnchor,
            constant: -40
        )
        preferredWidth.priority = .defaultHigh
        preferredWidth.isActive = true

        contentStack.addArrangedSubview(makeHeader())
        contentStack.addArrangedSubview(makeEndpointSection())
        contentStack.addArrangedSubview(makeMessageSection())

        configureSendButton()
        contentStack.addArrangedSubview(sendButton)
        contentStack.addArrangedSubview(makeStatusView())

        let tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tapRecognizer.cancelsTouchesInView = false
        view.addGestureRecognizer(tapRecognizer)
    }

    private func makeHeader() -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = "LogCast Sender"
        titleLabel.font = .preferredFont(forTextStyle: .largeTitle)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0

        let subtitleLabel = UILabel()
        subtitleLabel.text = "Send a diagnostic message over IPv4 multicast."
        subtitleLabel.font = .preferredFont(forTextStyle: .subheadline)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.numberOfLines = 0

        return makeStack([titleLabel, subtitleLabel], spacing: 6)
    }

    private func makeEndpointSection() -> UIView {
        configureTextField(groupField, placeholder: "238.2.3.8", value: "238.2.3.8")
        groupField.keyboardType = .numbersAndPunctuation
        groupField.textContentType = nil
        groupField.accessibilityLabel = "Multicast group"

        configureTextField(portField, placeholder: "2380", value: "2380")
        portField.keyboardType = .numberPad
        portField.accessibilityLabel = "Port"

        configureTextField(sourceField, placeholder: "DemoApp", value: "DemoApp")
        sourceField.autocapitalizationType = .none
        sourceField.autocorrectionType = .no
        sourceField.textContentType = nil
        sourceField.returnKeyType = .next
        sourceField.accessibilityLabel = "Source name"

        configureTextField(timeToLiveField, placeholder: "1", value: "1")
        timeToLiveField.keyboardType = .numberPad
        timeToLiveField.accessibilityLabel = "Time to live"

        groupField.returnKeyType = .next
        groupField.delegate = self
        sourceField.delegate = self

        let portContainer = makeField(label: "Port", field: portField)
        portContainer.widthAnchor.constraint(equalToConstant: 120).isActive = true

        let addressRow = UIStackView(arrangedSubviews: [
            makeField(label: "Multicast group", field: groupField),
            portContainer
        ])
        addressRow.axis = .horizontal
        addressRow.alignment = .fill
        addressRow.spacing = 12

        let timeToLiveContainer = makeField(label: "Time to live", field: timeToLiveField)
        timeToLiveContainer.widthAnchor.constraint(equalToConstant: 120).isActive = true

        let timeToLiveHint = UILabel()
        timeToLiveHint.text = """
        One keeps every datagram on this link. Raise it only when the sender and \
        the receivers sit on different subnets whose routers forward the group.
        """
        timeToLiveHint.font = .preferredFont(forTextStyle: .caption1)
        timeToLiveHint.adjustsFontForContentSizeCategory = true
        timeToLiveHint.textColor = .secondaryLabel
        timeToLiveHint.numberOfLines = 0

        let timeToLiveRow = UIStackView(arrangedSubviews: [timeToLiveContainer, timeToLiveHint])
        timeToLiveRow.axis = .horizontal
        timeToLiveRow.alignment = .top
        timeToLiveRow.spacing = 12

        let fields = makeStack([
            makeSectionTitle("Destination"),
            addressRow,
            makeField(label: "Source name", field: sourceField),
            timeToLiveRow
        ], spacing: 14)

        return makePanel(containing: fields)
    }

    private func makeMessageSection() -> UIView {
        messageTextView.text = "DemoApp diagnostic message"
        messageTextView.font = .preferredFont(forTextStyle: .body)
        messageTextView.adjustsFontForContentSizeCategory = true
        messageTextView.backgroundColor = .tertiarySystemGroupedBackground
        messageTextView.layer.cornerRadius = 8
        messageTextView.layer.borderWidth = 1
        messageTextView.layer.borderColor = UIColor.separator.cgColor
        messageTextView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        messageTextView.delegate = self
        messageTextView.accessibilityLabel = "Message"
        messageTextView.translatesAutoresizingMaskIntoConstraints = false
        messageTextView.heightAnchor.constraint(greaterThanOrEqualToConstant: 132).isActive = true

        messagePlaceholderLabel.text = "Message to send"
        messagePlaceholderLabel.font = .preferredFont(forTextStyle: .body)
        messagePlaceholderLabel.textColor = .placeholderText
        messagePlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        messagePlaceholderLabel.isHidden = !messageTextView.text.isEmpty
        messageTextView.addSubview(messagePlaceholderLabel)
        NSLayoutConstraint.activate([
            messagePlaceholderLabel.topAnchor.constraint(equalTo: messageTextView.topAnchor, constant: 12),
            messagePlaceholderLabel.leadingAnchor.constraint(equalTo: messageTextView.leadingAnchor, constant: 15),
            messagePlaceholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: messageTextView.trailingAnchor, constant: -12)
        ])

        let stack = makeStack([makeSectionTitle("Message"), messageTextView], spacing: 12)
        return makePanel(containing: stack)
    }

    private func configureSendButton() {
        sendButton.setTitle("Send Message", for: .normal)
        sendButton.setImage(UIImage(systemName: "paperplane.fill"), for: .normal)
        sendButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        sendButton.titleLabel?.adjustsFontForContentSizeCategory = true
        sendButton.tintColor = .white
        sendButton.backgroundColor = .systemBlue
        sendButton.layer.cornerRadius = 8
        sendButton.contentEdgeInsets = UIEdgeInsets(top: 13, left: 16, bottom: 13, right: 16)
        sendButton.imageEdgeInsets = UIEdgeInsets(top: 0, left: -6, bottom: 0, right: 6)
        sendButton.addTarget(self, action: #selector(sendMessage), for: .touchUpInside)
        sendButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
        sendButton.accessibilityHint = "Sends the message using the destination settings above"
    }

    private func makeStatusView() -> UIView {
        statusIndicator.layer.cornerRadius = 6
        statusIndicator.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusIndicator.widthAnchor.constraint(equalToConstant: 12),
            statusIndicator.heightAnchor.constraint(equalToConstant: 12)
        ])

        statusTitleLabel.font = .preferredFont(forTextStyle: .headline)
        statusTitleLabel.adjustsFontForContentSizeCategory = true
        statusTitleLabel.numberOfLines = 0

        statusDetailLabel.font = .preferredFont(forTextStyle: .footnote)
        statusDetailLabel.adjustsFontForContentSizeCategory = true
        statusDetailLabel.textColor = .secondaryLabel
        statusDetailLabel.numberOfLines = 0

        settingsButton.setTitle("Open Settings", for: .normal)
        settingsButton.setImage(UIImage(systemName: "gearshape"), for: .normal)
        settingsButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        settingsButton.titleLabel?.adjustsFontForContentSizeCategory = true
        settingsButton.contentHorizontalAlignment = .leading
        settingsButton.imageEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 6)
        settingsButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        settingsButton.isHidden = true

        let labels = makeStack([statusTitleLabel, statusDetailLabel, settingsButton], spacing: 8)
        let row = UIStackView(arrangedSubviews: [statusIndicator, labels])
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = 12
        return makePanel(containing: row)
    }

    private func makeSectionTitle(_ title: String) -> UILabel {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    private func makeField(label title: String, field: UITextField) -> UIView {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .secondaryLabel
        label.adjustsFontForContentSizeCategory = true
        return makeStack([label, field], spacing: 6)
    }

    private func configureTextField(_ field: UITextField, placeholder: String, value: String) {
        field.text = value
        field.placeholder = placeholder
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.backgroundColor = .tertiarySystemGroupedBackground
        field.layer.cornerRadius = 8
        field.layer.borderWidth = 1
        field.layer.borderColor = UIColor.separator.cgColor
        field.clearButtonMode = .whileEditing
        field.borderStyle = .none
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true

        let padding = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        field.leftView = padding
        field.leftViewMode = .always
    }

    private func makePanel(containing content: UIView) -> UIView {
        let panel = UIView()
        panel.backgroundColor = .secondarySystemGroupedBackground
        panel.layer.cornerRadius = 8
        panel.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: panel.topAnchor, constant: 16),
            content.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -16),
            content.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -16)
        ])
        return panel
    }

    private func makeStack(_ views: [UIView], spacing: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = spacing
        return stack
    }

    @objc private func sendMessage() {
        view.endEditing(true)
        pendingSendRetry?.cancel()
        pendingSendRetry = nil
        pendingPermissionSend = nil
        settingsButton.isHidden = true
        sendButton.isEnabled = false

        do {
            let endpoint = try readEndpoint()
            let sender = try sender(for: endpoint)
            let message = messageTextView.text ?? ""
            let pendingSend = PendingSend(message: message, endpoint: endpoint)
            attemptSend(
                pendingSend,
                using: sender,
                retryUntil: Date().addingTimeInterval(12)
            )
        } catch {
            finishSendFailure(error)
        }
    }

    private func attemptSend(
        _ pendingSend: PendingSend,
        using sender: LCLogCaster,
        retryUntil deadline: Date
    ) {
        do {
            try sender.sendMessage(pendingSend.message)
            pendingSendRetry = nil
            pendingPermissionSend = nil
            settingsButton.isHidden = true
            sendButton.isEnabled = true

            let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            updateStatus(
                .success,
                title: "Message sent",
                detail: "\(pendingSend.message.utf8.count) bytes sent to \(pendingSend.endpoint.group):\(pendingSend.endpoint.port) at \(time)."
            )
        } catch {
            guard Date() < deadline, isRetryableNetworkError(error) else {
                finishSendFailure(error, pendingSend: pendingSend)
                return
            }

            if pendingSendRetry == nil {
                updateStatus(
                    .waiting,
                    title: "Waiting for Local Network access",
                    detail: "Respond to the system permission prompt. Retrying \(pendingSend.endpoint.group):\(pendingSend.endpoint.port)..."
                )
            }

            let retry = DispatchWorkItem { [weak self] in
                guard let self, self.pendingSendRetry?.isCancelled == false else { return }
                self.attemptSend(pendingSend, using: sender, retryUntil: deadline)
            }
            pendingSendRetry = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: retry)
        }
    }

    private func finishSendFailure(_ error: Error, pendingSend: PendingSend? = nil) {
        pendingSendRetry?.cancel()
        pendingSendRetry = nil
        sendButton.isEnabled = true
        let canOpenSettings = isLocalNetworkAccessError(error)
        pendingPermissionSend = canOpenSettings ? pendingSend : nil
        settingsButton.isHidden = !canOpenSettings
        updateStatus(.error, title: "Unable to send", detail: failureDetail(for: error))
    }

    private func isRetryableNetworkError(_ error: Error) -> Bool {
        guard let posixError = underlyingPOSIXError(from: error) else { return false }
        switch posixError.code {
        case Int(EACCES), Int(EPERM), Int(ENETDOWN), Int(ENETUNREACH),
             Int(EHOSTUNREACH), Int(EAGAIN), Int(ENOBUFS):
            return true
        default:
            return false
        }
    }

    private func isLocalNetworkAccessError(_ error: Error) -> Bool {
        guard let posixError = underlyingPOSIXError(from: error) else { return false }
        switch posixError.code {
        case Int(EACCES), Int(EPERM), Int(ENETDOWN), Int(ENETUNREACH), Int(EHOSTUNREACH):
            return true
        default:
            return false
        }
    }

    private func failureDetail(for error: Error) -> String {
        guard let posixError = underlyingPOSIXError(from: error) else {
            return error.localizedDescription
        }

        let hint: String
        switch posixError.code {
        case Int(EACCES), Int(EPERM):
            hint = "Enable DemoApp under Settings > Privacy & Security > Local Network."
        case Int(ENETDOWN), Int(ENETUNREACH), Int(EHOSTUNREACH):
            hint = "Check Wi-Fi and DemoApp's Local Network permission in Settings."
        case Int(EAGAIN), Int(ENOBUFS):
            hint = "The nonblocking UDP socket could not queue the datagram."
        default:
            hint = ""
        }

        return hint.isEmpty ? error.localizedDescription : "\(error.localizedDescription) \(hint)"
    }

    private func underlyingPOSIXError(from error: Error) -> NSError? {
        var current = error as NSError
        while true {
            if current.domain == NSPOSIXErrorDomain {
                return current
            }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError,
                  underlying !== current else {
                return nil
            }
            current = underlying
        }
    }

    private func readEndpoint() throws -> Endpoint {
        let group = groupField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let portText = portField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = sourceField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let timeToLiveText = timeToLiveField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard let port = UInt(portText), (1...65_535).contains(port) else {
            throw InputError("Port must be a number from 1 to 65535.")
        }
        guard !source.isEmpty else {
            throw InputError("Source name is required.")
        }
        guard let timeToLive = UInt(timeToLiveText), (1...255).contains(timeToLive) else {
            throw InputError("Time to live must be a number from 1 to 255.")
        }

        return Endpoint(group: group, port: port, source: source, timeToLive: timeToLive)
    }

    private func sender(for endpoint: Endpoint) throws -> LCLogCaster {
        if endpoint == activeEndpoint, let caster, caster.isRunning {
            return caster
        }

        caster?.stop()
        caster = nil
        activeEndpoint = nil

        let newCaster: LCLogCaster
        do {
            newCaster = try makeStartedSender(
                for: endpoint,
                interfaceName: Constants.preferredInterfaceName
            )
        } catch {
            guard isInterfaceSelectionError(error) else { throw error }
            newCaster = try makeStartedSender(for: endpoint, interfaceName: nil)
        }
        caster = newCaster
        activeEndpoint = endpoint
        return newCaster
    }

    private func makeStartedSender(for endpoint: Endpoint, interfaceName: String?) throws -> LCLogCaster {
        let configuration = try LCLogCastConfiguration(
            multicastGroup: endpoint.group,
            port: endpoint.port,
            sourceIdentifier: endpoint.source,
            encryptionKey: Constants.defaultEncryptionKey,
            interfaceName: interfaceName,
            multicastTimeToLive: endpoint.timeToLive,
            maximumPayloadSize: Constants.maximumPayloadSize
        )
        let sender = try LCLogCaster(configuration: configuration)
        try sender.start()
        return sender
    }

    private func isInterfaceSelectionError(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == LCLogCastError.errorDomain &&
            (error.code == LCLogCastError.interfaceUnavailable.rawValue ||
                error.code == LCLogCastError.interfaceConfigurationFailed.rawValue)
    }

    private func updateStatus(_ style: StatusStyle, title: String, detail: String) {
        statusIndicator.backgroundColor = style.color
        statusTitleLabel.text = title
        statusTitleLabel.textColor = style == .error ? .systemRed : .label
        statusDetailLabel.text = detail
        statusIndicator.accessibilityLabel = title
        UIAccessibility.post(notification: .announcement, argument: "\(title). \(detail)")
    }

    private func configureKeyboardHandling() {
        let center = NotificationCenter.default
        notificationObservers.append(
            center.addObserver(
                forName: UIResponder.keyboardWillChangeFrameNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.updateKeyboardInset(notification)
            }
        )
        notificationObservers.append(
            center.addObserver(
                forName: UIResponder.keyboardWillHideNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.scrollView.contentInset.bottom = 0
                self?.scrollView.verticalScrollIndicatorInsets.bottom = 0
            }
        )
        notificationObservers.append(
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.retryPendingPermissionSend()
            }
        )
    }

    @objc private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func retryPendingPermissionSend() {
        guard let pendingSend = pendingPermissionSend,
              pendingSendRetry == nil else {
            return
        }

        pendingPermissionSend = nil
        settingsButton.isHidden = true
        sendButton.isEnabled = false
        do {
            let sender = try sender(for: pendingSend.endpoint)
            attemptSend(pendingSend, using: sender, retryUntil: Date().addingTimeInterval(12))
        } catch {
            finishSendFailure(error, pendingSend: pendingSend)
        }
    }

    private func updateKeyboardInset(_ notification: Notification) {
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let keyboardFrame = view.convert(frame, from: nil)
        let overlap = max(0, view.bounds.maxY - keyboardFrame.minY - view.safeAreaInsets.bottom)
        scrollView.contentInset.bottom = overlap
        scrollView.verticalScrollIndicatorInsets.bottom = overlap
    }

    @objc private func dismissKeyboard() {
        view.endEditing(true)
    }
}

extension ViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === groupField {
            sourceField.becomeFirstResponder()
        } else {
            messageTextView.becomeFirstResponder()
        }
        return true
    }
}

extension ViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        messagePlaceholderLabel.isHidden = !textView.text.isEmpty
    }
}

private struct InputError: LocalizedError {
    let errorDescription: String?

    init(_ description: String) {
        errorDescription = description
    }
}
