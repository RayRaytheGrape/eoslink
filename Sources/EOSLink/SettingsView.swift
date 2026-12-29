import SwiftUI

/// Everything the camera lets the phone change right now, plus the app's own options.
struct SettingsView: View {
    @ObservedObject var camera: CameraModel
    @ObservedObject var gallery: GalleryModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsLog = false

    var body: some View {
        NavigationStack {
            Form {
                ForEach(CameraSetting.groups) { group in
                    let settings = group.settings.filter { (camera.choices[$0.property]?.count ?? 0) > 1 }
                    if !settings.isEmpty {
                        Section(group.title) {
                            ForEach(settings) { picker($0) }
                        }
                    }
                }
                Section {
                    Picker("Save new pictures", selection: $gallery.autoSave) {
                        ForEach(GalleryModel.AutoSave.allCases) { Text($0.rawValue).tag($0) }
                    }
                } header: {
                    Text("iPhone")
                } footer: {
                    Text("Copies each new picture to Photos while connected. The camera keeps its own copy.")
                }
                Section("Camera") {
                    LabeledContent("Model", value: camera.name)
                    LabeledContent("Firmware", value: camera.firmware)
                    if !camera.lens.isEmpty { LabeledContent("Lens", value: camera.lens) }
                    LabeledContent("Card free", value: gallery.freeSpace)
                    Button("Set the camera's clock to this iPhone") {
                        camera.setClock()
                        dismiss()
                    }
                }
                Section {
                    Button("Log") { showsLog = true }
                    Button("Disconnect", role: .destructive) {
                        dismiss()
                        camera.disconnect()
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .sheet(isPresented: $showsLog) { LogView() }
        }
        .tint(Theme.accent)
    }

    private func picker(_ setting: CameraSetting) -> some View {
        let property = setting.property
        let current = camera.values[property]
        var list = camera.choices[property] ?? []
        if let current, !list.contains(current) { list.insert(current, at: 0) }
        let chosen = Binding<CanonValue?>(
            get: { current },
            set: { if let value = $0 { camera.set(property, to: value) } })
        return Picker(selection: chosen) {
            ForEach(list, id: \.self) { value in
                Text(CanonLabel.text(property, value)).tag(Optional(value))
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(setting.title)
                Text(setting.hint).font(.caption).foregroundStyle(Theme.dim)
            }
        }
        .pickerStyle(.navigationLink)
    }
}
