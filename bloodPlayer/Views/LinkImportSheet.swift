import SwiftUI

struct LinkImportSheet: View {
    @Environment(PlayerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var downloadMode = false
    @State private var playlistName = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("YouTube (видео и плейлисты), SoundCloud или прямая ссылка на аудио.")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.dim)

                // URL Input with built-in Paste button
                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .foregroundStyle(Palette.faint)
                    TextField("https://...", text: $urlText)
                        .foregroundStyle(Palette.text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)

                    PasteIconButton { pasted in
                        urlText = pasted
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(Palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                // Mode Switch: Stream vs Download & Save
                Toggle(isOn: $downloadMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(downloadMode ? "Скачать и сохранить в плейлист" : "Поток без скачивания")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.text)
                        Text(downloadMode
                             ? "Сохраняет файлы локально в папку приложения."
                             : "Временный кэш, очищается перед новым треком.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.dim)
                    }
                }
                .tint(Palette.blood)
                .padding(14)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if downloadMode {
                    TextField("Название плейлиста (необязательно)", text: $playlistName)
                        .foregroundStyle(Palette.text)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(Palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if let errorMessage, !errorMessage.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Palette.bright)
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.bright)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.blood.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Spacer()

                Button {
                    submit()
                } label: {
                    HStack {
                        if isLoading {
                            ProgressView()
                                .tint(.white)
                        }
                        Text(downloadMode ? "Скачать и сохранить" : "Запустить поток")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Palette.blood, in: Capsule())
                }
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
                .opacity(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1.0)
            }
            .padding(20)
            .background(Palette.secondaryBackground.ignoresSafeArea())
            .navigationTitle("По ссылке")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Закрыть") { dismiss() }
                        .foregroundStyle(Palette.dim)
                }
            }
        }
        .onAppear {
            if !store.prefilledLinkURL.isEmpty {
                urlText = store.prefilledLinkURL
            }
        }
    }

    private func submit() {
        let target = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        errorMessage = nil
        isLoading = true
        Task {
            let err = await store.importFromLink(
                urlString: target,
                downloadToLibrary: downloadMode,
                targetPlaylistTitle: playlistName.isEmpty ? nil : playlistName
            )
            isLoading = false
            if let err {
                errorMessage = err
            } else {
                dismiss()
            }
        }
    }
}
