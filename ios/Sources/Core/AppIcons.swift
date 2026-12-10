import SwiftUI
import UIKit

/// Une icône d'app au choix (jeux d'icônes alternatifs du projet : Resources/Assets.xcassets).
struct AppIconOption: Identifiable {
    let id: String        // nom du jeu d'icônes ; "" = icône d'origine
    let name: String      // nom affiché (français, traduit par L)
    var preview: String { id.isEmpty ? "PreviewIconOriginal" : "Preview" + id }

    static let all: [AppIconOption] = [
        AppIconOption(id: "", name: "Original"),
        AppIconOption(id: "IconCiel", name: "Ciel"),
        AppIconOption(id: "IconNuit", name: "Nuit"),
        AppIconOption(id: "IconAurore", name: "Aurore"),
        AppIconOption(id: "IconSoleil", name: "Coucher de soleil"),
        AppIconOption(id: "IconIndigo", name: "Indigo"),
        AppIconOption(id: "IconRose", name: "Rose"),
        AppIconOption(id: "IconClair", name: "Clair")
    ]
}

/// Réglages › Icône de l'application : change l'icône sur l'écran d'accueil (iOS demande lui-même une confirmation).
struct AppIconView: View {
    @State private var current: String = UIApplication.shared.alternateIconName ?? ""
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                ForEach(AppIconOption.all) { option in
                    Button { choose(option) } label: {
                        HStack(spacing: 14) {
                            Image(option.preview)
                                .resizable()
                                .frame(width: 54, height: 54)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.12), lineWidth: 1))
                            Text(L(option.name)).foregroundColor(.primary)
                            Spacer()
                            if current == option.id {
                                Image(systemName: "checkmark").font(.system(size: 17, weight: .semibold)).foregroundColor(.brand)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text(L("iOS affiche une confirmation quand l'icône change. Le nom sous l'icône se règle dans « Nom et icône de l'application »."))
            }
        }
        .navigationTitle(L("Icône de l'application"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(L("Changement d'icône impossible"), isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    private func choose(_ option: AppIconOption) {
        guard option.id != current else { return }
        guard UIApplication.shared.supportsAlternateIcons else {
            errorText = L("Cet appareil ne permet pas de changer l'icône.")
            return
        }
        UIApplication.shared.setAlternateIconName(option.id.isEmpty ? nil : option.id) { error in
            DispatchQueue.main.async {
                if let error {
                    errorText = error.localizedDescription
                } else {
                    current = UIApplication.shared.alternateIconName ?? ""
                }
            }
        }
    }
}
