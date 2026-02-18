import SwiftUI

struct OverlayTimingSettingsView: View {
    var viewModel: AppViewModel

    var body: some View {
        @Bindable var vm = viewModel

        Form {
            Section("Telemetry Alignment") {
                LabeledContent("Telemetry Advance") {
                    Stepper(
                        value: $vm.overlayTimeOffsetMilliseconds,
                        in: -1500...1500,
                        step: 10
                    ) {
                        Text(timingOffsetLabel(vm.overlayTimeOffsetMilliseconds))
                            .monospacedDigit()
                            .frame(width: 120, alignment: .leading)
                    }
                }

                HStack(spacing: 10) {
                    Button("-1f") {
                        vm.overlayTimeOffsetMilliseconds = max(-1500, vm.overlayTimeOffsetMilliseconds - (1000.0 / 30.0))
                    }
                    .buttonStyle(.bordered)

                    Button("+1f") {
                        vm.overlayTimeOffsetMilliseconds = min(1500, vm.overlayTimeOffsetMilliseconds + (1000.0 / 30.0))
                    }
                    .buttonStyle(.bordered)

                    Button("Reset") {
                        vm.overlayTimeOffsetMilliseconds = 0
                    }
                    .buttonStyle(.bordered)
                }

                Text("Positive values make telemetry appear earlier. Negative values delay telemetry.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Debug") {
                Toggle("Show timing debug HUD in exported highlights", isOn: $vm.isOverlayTimingDebugHUDEnabled)
            }
        }
        .formStyle(.grouped)
        .padding(18)
        .frame(minWidth: 560)
    }

    private func timingOffsetLabel(_ milliseconds: Double) -> String {
        String(format: "%+.0f ms", milliseconds)
    }
}
