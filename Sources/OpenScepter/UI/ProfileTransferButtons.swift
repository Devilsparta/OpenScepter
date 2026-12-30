import SwiftUI

struct ProfileTransferButtons: View {
    let coordinator: AppCoordinator

    var body: some View {
        HStack(spacing: 8) {
            Button(action: coordinator.exportProfileWithPanel) {
                Label("导出配置", systemImage: "square.and.arrow.up")
            }
            Button(action: coordinator.importProfileWithPanel) {
                Label("导入配置", systemImage: "square.and.arrow.down")
            }
        }
        .buttonStyle(CoralPillButtonStyle())
        .fixedSize()
    }
}
