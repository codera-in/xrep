import AppKit
import SwiftUI
import XRepMacCore

/// Settings: up to 3 photos of the owner for "Comic with me" images on any LinkedIn account.
/// Kept on this Mac; sent to fal only when a comic image is made.
struct OwnerPhotosView: View {
    @ObservedObject var store: AppStateStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your photos for comics").fontWeight(.semibold)
            Text("1–3 clear photos of your face: front-facing, good light, nobody else in them. Used for Comic with me on any LinkedIn account. Kept on this Mac; sent to fal only when you make a comic image.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                ForEach(store.ownerPhotos, id: \.self) { file in
                    ZStack(alignment: .topTrailing) {
                        if let image = store.ownerPhoto(file) {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                                .frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        Button { store.removeOwnerPhoto(file) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 6, y: -6)
                        .help("Remove this photo")
                    }
                }
                if store.ownerPhotos.count < 3 {
                    Button(action: pick) {
                        VStack(spacing: 2) {
                            Image(systemName: "plus")
                            Text("Add").font(.caption)
                        }
                        .frame(width: 72, height: 72)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4])))
                        // A plain button only takes clicks on drawn pixels; this makes the whole tile clickable.
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .help("Choose 1–3 photos of your face")
                }
            }
            Divider().padding(.vertical, 4)
            characterSection
        }
    }

    private var cost: String {
        String(format: "~$%.2f", AppStateStore.caricatureUsd * Double(AppStateStore.caricatureCount))
    }

    /// Your comic character: create options → pick one → every comic is drawn from it.
    @ViewBuilder
    private var characterSection: some View {
        Text("Your comic character").fontWeight(.semibold)
        if let error = store.characterError, !store.characterBusy {
            Label("Could not draw the options: \(error)", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        if store.characterBusy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Drawing \(AppStateStore.caricatureCount) options… usually 20–40 seconds").font(.caption).foregroundStyle(.secondary)
            }
        } else if !store.characterOptions.isEmpty {
            Text("Pick the one that feels like you.").font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 10) {
                ForEach(store.characterOptions, id: \.self) { option in
                    VStack(spacing: 6) {
                        if let image = store.ownerPhoto(option) {
                            Image(nsImage: image).resizable().aspectRatio(4.0 / 5.0, contentMode: .fill)
                                .frame(width: 130, height: 162).clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        Button("Use this") { store.chooseCharacter(option) }
                    }
                }
            }
            HStack(spacing: 12) {
                Button("↻ \(AppStateStore.caricatureCount) more · \(cost)") { Task { await store.createCharacterOptions() } }
                if store.hasComicCharacter {
                    Button("Keep my current character") { store.discardCharacterOptions() }.buttonStyle(.link)
                }
            }
        } else if let character = store.comicCharacterImage() {
            HStack(alignment: .top, spacing: 12) {
                Image(nsImage: character).resizable().aspectRatio(4.0 / 5.0, contentMode: .fill)
                    .frame(width: 120, height: 150).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 8) {
                    Text("Every comic draws this character: same face, navy hoodie and style. Only the reaction and the scene change.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        Button("Change character… · \(cost)") { Task { await store.createCharacterOptions() } }
                            .disabled(!store.hasOwnerPhotos)
                        Button("Forget") { store.clearComicCharacter() }.buttonStyle(.link)
                            .help("Comic with me is hidden until you create a character again")
                    }
                }
            }
        } else {
            Text("A caricature of you, drawn once from your photos. Every comic uses it, so people start to recognise you.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Create my character · \(AppStateStore.caricatureCount) options · \(cost)") { Task { await store.createCharacterOptions() } }
                .buttonStyle(.borderedProminent)
                .disabled(!store.hasOwnerPhotos)
            if !store.hasOwnerPhotos {
                Text("Add a photo above first.").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.title = "Choose photos of your face"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls.prefix(3 - store.ownerPhotos.count) {
            // Sandbox: read the chosen file while its access is open.
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            if !store.addOwnerPhoto(from: url) {
                store.log(level: .warn, source: "Photos", message: "Could not add \(url.lastPathComponent): \(store.statusMessage)")
            }
        }
    }
}
