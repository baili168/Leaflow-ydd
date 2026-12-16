import SwiftUI
import UIKit

extension View {
    func settingsTextInputAlert(
        _ title: String,
        isPresented: Binding<Bool>,
        text: Binding<String>,
        placeholder: String,
        confirmTitle: String,
        message: String? = nil,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void = {}
    ) -> some View {
        modifier(SettingsTextInputAlertModifier(
            title: title, isPresented: isPresented, text: text,
            placeholder: placeholder, confirmTitle: confirmTitle,
            message: message, onConfirm: onConfirm, onCancel: onCancel
        ))
    }
}

private struct SettingsTextInputAlertModifier: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    @Binding var text: String
    let placeholder: String
    let confirmTitle: String
    let message: String?
    let onConfirm: () -> Void
    let onCancel: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.alert(title, isPresented: $isPresented) {
                TextField(placeholder, text: $text)
                Button(confirmTitle, action: onConfirm)
                Button("取消", role: .cancel, action: onCancel)
            } message: {
                if let message { Text(message) }
            }
        } else {
            content.background {
                SettingsLegacyTextInputAlert(
                    title: title, isPresented: $isPresented, text: $text,
                    placeholder: placeholder, confirmTitle: confirmTitle,
                    message: message, onConfirm: onConfirm, onCancel: onCancel
                )
            }
        }
    }
}

private struct SettingsLegacyTextInputAlert: UIViewControllerRepresentable {
    let title: String
    @Binding var isPresented: Bool
    @Binding var text: String
    let placeholder: String
    let confirmTitle: String
    let message: String?
    let onConfirm: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> Presenter {
        Presenter()
    }

    func updateUIViewController(_ controller: Presenter, context: Context) {
        let coordinator = context.coordinator
        controller.onAppear = { [weak controller] in
            if let controller { coordinator.update(self, in: controller) }
        }
        DispatchQueue.main.async { coordinator.update(self, in: controller) }
    }

    final class Presenter: UIViewController {
        var onAppear: (() -> Void)?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onAppear?()
        }
    }

    final class Coordinator {
        weak var alert: UIAlertController?

        func update(_ input: SettingsLegacyTextInputAlert, in controller: Presenter) {
            guard input.isPresented else {
                alert?.dismiss(animated: true)
                alert = nil
                return
            }
            guard alert == nil, controller.viewIfLoaded?.window != nil,
                  controller.presentedViewController == nil else { return }

            let alert = UIAlertController(title: input.title, message: input.message, preferredStyle: .alert)
            alert.addTextField {
                $0.placeholder = input.placeholder
                $0.text = input.text
            }
            alert.addAction(UIAlertAction(title: input.confirmTitle, style: .default) { [weak self, weak alert] _ in
                input.text = alert?.textFields?.first?.text ?? input.text
                input.onConfirm()
                input.isPresented = false
                self?.alert = nil
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
                input.isPresented = false
                self?.alert = nil
                input.onCancel()
            })
            self.alert = alert
            controller.present(alert, animated: true)
        }
    }
}
