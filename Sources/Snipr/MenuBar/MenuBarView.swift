import AppKit
import SniprCore
import SwiftUI

/// Compact, Apple-minimalist menu bar popover for Snipr.
struct MenuBarView: View {
    @Bindable var state: SniprState
    let onStartCapture: () -> Void
    let onOpenPermissions: () -> Void
    let onToggleLaunchAtLogin: (Bool) -> Void
    let onOpenLoginItems: () -> Void
    let onSetHotkeyRecording: (Bool) -> Void
    let onUpdateHotkey: (CaptureHotkey) -> Bool
    let onCheckForUpdates: () -> Void
    let onQuit: () -> Void

    @State private var isRecordingHotkey = false
    @State private var hotkeyError: String?
    @State private var keyMonitor: Any?

    private static let appVersionLabel: String = {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2"
        return "v\(short)"
    }()

    private static let shortcuts: [(keys: String, label: String)] = [
        ("V", "Mover / Editar"),
        ("R", "Cuadro"),
        ("A", "Flecha"),
        ("P", "Lápiz"),
        ("H", "Resaltar"),
        ("N", "Pasos"),
        ("T", "Texto"),
        ("B", "Ocultar"),
        ("M", "Marco / Borde"),
        ("O", "OCR"),
        ("⌘C", "Copiar"),
        ("⌘S", "Guardar"),
        ("⇧⌘S", "Guardado rápido"),
        ("Esc", "Cerrar")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection

            primaryCaptureButton

            if !state.hasScreenPermission {
                permissionBanner
            }

            preferencesSection

            shortcutsCheatSheet

            Divider()
                .opacity(0.6)

            footerSection
        }
        .padding(14)
        .frame(width: 294)
        .onDisappear {
            stopHotkeyRecording(restoreActive: true)
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 8) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Text("Snipr")
                .font(.system(size: 15, weight: .semibold))

            Text(Self.appVersionLabel)
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                }

            Spacer()

            Button(action: onCheckForUpdates) {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 10.5, weight: .medium))
                    Text("Updates")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                }
            }
            .buttonStyle(.plain)
            .help("Ver últimas versiones en GitHub Releases (sin conexión en segundo plano)")
        }
    }

    // MARK: - Primary Capture CTA

    private var primaryCaptureButton: some View {
        Button(action: onStartCapture) {
            HStack(spacing: 8) {
                Image(systemName: "viewfinder")
                    .font(.system(size: 13.5, weight: .semibold))

                Text(state.isCapturing ? "Capturando…" : "Nueva captura")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                Text(state.preferences.captureHotkey.badgeString)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.white.opacity(0.22))
                    }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(red: 0.04, green: 0.52, blue: 1.0))
            }
        }
        .buttonStyle(.plain)
        .disabled(state.isCapturing || isRecordingHotkey)
    }

    // MARK: - Screen Recording Permission Banner

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Permiso de pantalla requerido")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Activa Snipr en Grabación de Pantalla para capturar.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button(action: onOpenPermissions) {
                HStack {
                    Spacer()
                    Text("Abrir Ajustes del Sistema")
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                }
                .padding(.vertical, 5)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.orange.opacity(0.16))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.orange)
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.09))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.26), lineWidth: 0.75)
                }
        }
    }

    // MARK: - Preferences

    private var preferencesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PREFERENCIAS")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .tracking(0.6)

            // Customizable Global Capture Shortcut
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Atajo de captura")
                        .font(.system(size: 12, weight: .medium))

                    Spacer()

                    if state.preferences.captureHotkey != .defaultCapture && !isRecordingHotkey {
                        Button {
                            hotkeyError = nil
                            _ = onUpdateHotkey(.defaultCapture)
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .background {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                }
                        }
                        .buttonStyle(.plain)
                        .help("Restablecer a \(CaptureHotkey.defaultCapture.badgeString)")
                    }

                    Button {
                        if isRecordingHotkey {
                            stopHotkeyRecording(restoreActive: true)
                        } else {
                            startHotkeyRecording()
                        }
                    } label: {
                        Text(isRecordingHotkey ? "Pulsa atajo…" : state.preferences.captureHotkey.badgeString)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(isRecordingHotkey ? Color.accentColor : Color.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(
                                        isRecordingHotkey
                                            ? Color.accentColor.opacity(0.14)
                                            : Color.primary.opacity(0.08)
                                    )
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(
                                                isRecordingHotkey ? Color.accentColor : Color.primary.opacity(0.12),
                                                lineWidth: isRecordingHotkey ? 1.2 : 0.75
                                            )
                                    }
                            }
                    }
                    .buttonStyle(.plain)
                    .help("Haz clic y presiona tu combinación preferida (Esc para cancelar)")
                }

                if let hotkeyError {
                    Text(hotkeyError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Formato predeterminado")
                    .font(.system(size: 12, weight: .medium))

                Picker("Formato", selection: $state.preferences.defaultFormat) {
                    ForEach(ExportFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if state.preferences.defaultFormat.supportsLossyQuality {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Calidad")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text("\(Int(round(state.preferences.compressionQuality * 100)))%")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Slider(value: $state.preferences.compressionQuality, in: 0.5...1.0, step: 0.05)
                        .controlSize(.small)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack {
                Text("Bordes y Presentación")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Picker("Bordes y Presentación", selection: $state.preferences.presentationStyle) {
                    ForEach(PresentationStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Estilo de Blur")
                    .font(.system(size: 12, weight: .medium))

                Picker("Estilo de Blur", selection: $state.preferences.blurStyle) {
                    ForEach(BlurStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Toggle(isOn: $state.preferences.showCursorInCapture) {
                Text("Incluir cursor")
                    .font(.system(size: 12, weight: .medium))
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            if state.launchAtLoginStatus != .unavailable {
                Toggle(
                    isOn: Binding(
                        get: { state.launchAtLoginStatus.isEnabled },
                        set: { onToggleLaunchAtLogin($0) }
                    )
                ) {
                    Text("Abrir al iniciar sesión")
                        .font(.system(size: 12, weight: .medium))
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                if state.launchAtLoginStatus == .requiresApproval {
                    Button(action: onOpenLoginItems) {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 10.5))
                            Text("Aprobar en Ítems de inicio")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
                }
        }
        .animation(.easeInOut(duration: 0.18), value: state.preferences.defaultFormat)
    }

    // MARK: - Shortcut Recording

    private func startHotkeyRecording() {
        stopHotkeyRecording(restoreActive: false)
        hotkeyError = nil
        isRecordingHotkey = true
        onSetHotkeyRecording(true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels cleanly and restores the previous shortcut.
            if event.keyCode == 53 {
                stopHotkeyRecording(restoreActive: true)
                return nil
            }

            if let captured = CaptureHotkey(event: event) {
                stopHotkeyRecording(restoreActive: false)
                let applied = onUpdateHotkey(captured)
                if !applied {
                    hotkeyError = "\(captured.badgeString) ya está en uso por otra app."
                }
                return nil
            }

            hotkeyError = "Usa ⌘, ⌥ o ⌃ junto a una tecla (o F1–F12)."
            return nil
        }
    }

    private func stopHotkeyRecording(restoreActive: Bool) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if isRecordingHotkey {
            isRecordingHotkey = false
            if restoreActive {
                onSetHotkeyRecording(false)
            }
        }
    }

    // MARK: - Compact Keyboard Shortcuts Cheat-Sheet

    private var shortcutsCheatSheet: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("ATAJOS EN CAPTURA")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .tracking(0.6)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8)
                ],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(Self.shortcuts, id: \.keys) { item in
                    HStack(spacing: 6) {
                        Text(item.keys)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary.opacity(0.85))
                            .frame(minWidth: 24)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                            }

                        Text(item.label)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            if let message = state.lastStatusMessage {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text("Captura nativa · 0% CPU en reposo")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer()

            Button(action: onQuit) {
                HStack(spacing: 4) {
                    Text("Salir")
                        .font(.system(size: 12, weight: .medium))
                    Text("⌘Q")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}
