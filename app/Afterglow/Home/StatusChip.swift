import Metal
import SwiftUI
import UIKit
import simd

/// A small chip high on the right of the view (this fork): how hot the phone is, the battery and
/// the time. iOS gives apps the thermal state in four steps, not degrees, so heat is a coloured
/// dot and a word. Redrawn only when what it shows changes.
@MainActor
final class StatusChip {
    let panel: ScenePanel

    init(device: MTLDevice) {
        // Wide enough for heat, battery and time on one line (the first version wrapped the
        // percent onto a second line and hid the heat; owner's screenshot, 2026-11-30).
        panel = ScenePanel(device: device, pixelWidth: 1500, pixelHeight: 170)
        panel.pane.widthMeters = 0.56
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    /// The thermal state as a step 0-3 (nominal, fair, serious, critical).
    static func heatStep(_ state: ProcessInfo.ThermalState) -> Int {
        switch state {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        @unknown default: 1
        }
    }

    static func heatName(_ step: Int) -> String {
        switch step {
        case 0: String(localized: "Cool")
        case 1: String(localized: "Warm")
        case 2: String(localized: "Hot")
        default: String(localized: "Too hot")
        }
    }

    /// Hangs it up and to the right of where the head looks, level.
    func place(head: simd_float4x4) {
        let position = head.columns.3.xyz
        var forward = -head.columns.2.xyz
        forward.y = 0
        if simd_length(forward) < 1e-3 { forward = SIMD3(0, 0, -1) }
        forward = simd_normalize(forward)
        let right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        panel.pane.centre = position + forward * 1.25 + right * 0.52 + SIMD3(0, 0.36, 0)
        panel.pane.right = right
        panel.pane.up = SIMD3(0, 1, 0)
    }

    func render() {
        let step = Self.heatStep(ProcessInfo.processInfo.thermalState)
        let level = UIDevice.current.batteryLevel
        let battery = level < 0 ? nil : Int((level * 100).rounded())
        let time = Date().formatted(date: .omitted, time: .shortened)
        panel.set(buttons: [], version: "chip|\(step)|\(battery ?? -1)|\(time)")
        panel.render(StatusChipView(heat: step, battery: battery, time: time))
    }
}

struct StatusChipView: View {
    let heat: Int
    let battery: Int?
    let time: String

    private var heatColor: Color {
        [Color(red: 0.19, green: 0.82, blue: 0.35), Color(red: 1.0, green: 0.84, blue: 0.04),
         Color(red: 1.0, green: 0.58, blue: 0.0), Color(red: 1.0, green: 0.27, blue: 0.23)][min(max(heat, 0), 3)]
    }

    private var batteryIcon: String {
        guard let battery else { return "battery.50" }
        switch battery {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }

    var body: some View {
        ZStack {
            PanelStyle.glass(radius: 85)
            HStack(spacing: 34) {
                HStack(spacing: 14) {
                    Circle().fill(heatColor).frame(width: 40, height: 40)
                    Text(verbatim: StatusChip.heatName(heat)).lineLimit(1).fixedSize()
                }
                if let battery {
                    HStack(spacing: 12) {
                        Image(systemName: batteryIcon)
                        Text(verbatim: "\(battery)%").lineLimit(1).fixedSize()
                    }
                }
                Text(verbatim: time).monospacedDigit().lineLimit(1).fixedSize()
            }
            .font(.system(size: 64, weight: .semibold, design: PanelStyle.font))
            .foregroundStyle(PanelStyle.text).legible()
            .padding(.horizontal, 40)
        }
    }
}
