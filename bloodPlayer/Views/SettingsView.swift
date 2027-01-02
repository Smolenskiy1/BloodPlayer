import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(PlayerStore.self) private var store
    @Environment(\.openURL) private var openURL

    @State private var showYMTokenSheet = false
    @State private var ymTokenInput = ""

    private let ymOAuthURL = URL(string: "https://oauth.yandex.ru/authorize?response_type=token&client_id=23cabbbdc6cd418abb4b39c32c41195d")!

    var body: some View {
        @Bindable var bindableStore = store

        Form {
            // Theme Selection
            Section {
                Picker("Тема", selection: Binding(
                    get: { store.appTheme },
                    set: { store.setAppTheme($0) }
                )) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
                .tint(Palette.blood)
            } header: {
                Text("Оформление")
            }
            .listRowBackground(Palette.surface)

            // Yandex Music Module
            Section {
                Toggle("Включить модуль Яндекс Музыки", isOn: Binding(
                    get: { store.ymEnabled },
                    set: { store.setYandexModuleEnabled($0) }
                ))
                .tint(Palette.blood)

                if store.ymEnabled {
                    Toggle("Анти-цензура (поиск Explicit)", isOn: Binding(
                        get: { store.ymAntiCensor },
                        set: { store.setYMAntiCensor($0) }
                    ))
                    .tint(Palette.blood)

                    if let user = store.ymUser {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Подключён")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.green)
                                Text(user.shownName)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Palette.text)
                            }
                            Spacer()
                            Button("Выйти", role: .destructive) {
                                store.signOutYandexMusic()
                            }
                        }

                        Button("Синхронизировать сейчас") {
                            Task { await store.syncYandexMusic() }
                        }
                        .foregroundStyle(Palette.bright)
                    } else {
                        Button {
                            ymTokenInput = ""
                            showYMTokenSheet = true
                        } label: {
                            Label("Войти по OAuth-токену", systemImage: "key.fill")
                                .foregroundStyle(Palette.bright)
                        }
                    }
                }
            } header: {
                Text("Яндекс Музыка")
            }
            .listRowBackground(Palette.surface)

            // Local Library
            Section {
                Button {
                    #if canImport(UIKit)
                    DocumentPickerPresenter.shared.presentAudioFilesPicker { urls in
                        store.importAudioFiles(urls: urls)
                    }
                    #endif
                } label: {
                    Label("Импортировать аудиофайлы", systemImage: "doc.badge.plus")
                        .foregroundStyle(Palette.text)
                }

                Button {
                    Task { await store.rescanLocalLibrary(showToastOnComplete: true) }
                } label: {
                    Label("Пересканировать медиатеку (\(store.localSongIDs.count))", systemImage: "arrow.clockwise")
                        .foregroundStyle(Palette.text)
                }

                if !store.offlineFiles.isEmpty {
                    HStack {
                        Label("Офлайн-загрузки (\(store.offlineFiles.count))", systemImage: "arrow.down.circle.fill")
                            .foregroundStyle(.green)
                        Spacer()
                        Text(Formatters.byteSize(store.offlineStorageTotalBytes))
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(Palette.dim)
                    }

                    Button(role: .destructive) {
                        store.clearAllOfflineDownloads()
                    } label: {
                        Label("Удалить офлайн-загрузки", systemImage: "trash.fill")
                    }
                }

                HStack {
                    Label("Кэш потоков и обложек", systemImage: "internaldrive")
                        .foregroundStyle(Palette.text)
                    Spacer()
                    Text(Formatters.byteSize(store.cacheStorageTotalBytes))
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(Palette.dim)
                }

                Button(role: .destructive) {
                    Task { await store.clearAllCaches() }
                } label: {
                    Label("Очистить кэш потоков и обложек", systemImage: "trash")
                }
            } header: {
                Text("Локальная медиатека")
            }
            .listRowBackground(Palette.surface)

            // Audio & Visuals
            Section {
                Toggle("Бесшовный переход (Gapless)", isOn: Binding(
                    get: { store.gaplessEnabled },
                    set: { store.setGapless($0) }
                ))
                .tint(Palette.blood)

                Button {
                    store.isEqualizerPresented = true
                } label: {
                    HStack {
                        Text("Эквалайзер")
                            .foregroundStyle(Palette.text)
                        Spacer()
                        Text(store.eqEnabled ? store.eqPreset.displayName : "Выкл")
                            .foregroundStyle(Palette.dim)
                    }
                }

                Toggle("Экономия энергии", isOn: Binding(
                    get: { store.batterySaver },
                    set: { store.setBatterySaver($0) }
                ))
                .tint(Palette.blood)

                Toggle("Экономия трафика (MP3 вместо FLAC)", isOn: Binding(
                    get: { store.dataSaver },
                    set: { store.setDataSaver($0) }
                ))
                .tint(Palette.blood)

                Toggle("Metal-шейдеры (визуализатор)", isOn: Binding(
                    get: { store.shadersEnabled },
                    set: { store.setShadersEnabled($0) }
                ))
                .tint(Palette.blood)

                if store.shadersEnabled {
                    Picker("Визуализатор", selection: $bindableStore.selectedVisualizer) {
                        ForEach(VisualizerPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    .onChange(of: store.selectedVisualizer) { _, _ in
                        store.schedulePersist()
                    }
                }
            } header: {
                Text("Звук и визуализаторы")
            }
            .listRowBackground(Palette.surface)
        }
        .scrollContentBackground(.hidden)
        .background(Palette.secondaryBackground.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            Color.clear.frame(height: 120)
        }
        .navigationTitle("Настройки")
        .onAppear {
            store.refreshStorageSizes()
        }
        .sheet(isPresented: $showYMTokenSheet) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Войдите в браузере и вставьте токен или полную ссылку с access_token=...")
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.dim)

                    Button {
                        openURL(ymOAuthURL)
                    } label: {
                        Label("Открыть страницу авторизации ЯМ", systemImage: "safari")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    HStack(spacing: 8) {
                        TextField("y0_AgA... или https://...#access_token=...", text: $ymTokenInput)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.asciiCapable)
                            .textContentType(.none)
                            .foregroundStyle(Palette.text)
                        PasteIconButton { pasted in
                            ymTokenInput = pasted
                        }
                    }
                    .padding(12)
                    .background(Palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    if ymTokenInput.contains("://") || ymTokenInput.lowercased().contains("access_token") {
                        let extracted = PlayerStore.extractOAuthToken(from: ymTokenInput)
                        if !extracted.isEmpty {
                            Text("Токен извлечён из ссылки (\(String(extracted.prefix(6)))…)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.green)
                        }
                    }

                    Button {
                        let raw = ymTokenInput
                        showYMTokenSheet = false
                        Task { await store.connectYandexMusic(rawTokenOrURL: raw) }
                    } label: {
                        Text("Подключить")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Palette.blood, in: Capsule())
                    }
                    .disabled(ymTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Spacer()
                }
                .padding(20)
                .background(Palette.secondaryBackground.ignoresSafeArea())
                .navigationTitle("Токен Яндекс Музыки")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Закрыть") { showYMTokenSheet = false }
                            .foregroundStyle(Palette.dim)
                    }
                }
            }
            .presentationDetents([.medium])
            .presentationCornerRadius(24)
        }
    }
}
