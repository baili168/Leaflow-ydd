import SwiftUI

struct CacheManageView: View {
    @EnvironmentObject private var chapterCache: ChapterCacheService
    @State private var cacheSize: String = "计算中..."
    @State private var audioCacheSize: String = "计算中..."
    @State private var mangaCacheSize: String = "计算中..."
    @State private var imageCacheSize: String = "计算中..."
    @State private var showClearCacheAlert = false
    @State private var showClearAudioCacheAlert = false
    @State private var showClearMangaCacheAlert = false
    @State private var showClearImageCacheAlert = false
    @State private var showClearAllAlert = false

    var body: some View {
        List {
            // 全部合并成一组：组内行距统一 4pt，不再分组
            Section {
                settingsCardRow {
                    HStack {
                        AppThemeSettingsLabel("章节缓存", systemImage: "doc.text")
                        Spacer()
                        Text(cacheSize)
                            .appThemeText(.secondary)
                    }
                }

                settingsCardRow {
                    Button(role: .destructive) {
                        showClearCacheAlert = true
                    } label: {
                        Text("清除章节缓存")
                    }
                }

                settingsCardRow {
                    HStack {
                        AppThemeSettingsLabel("听书音频缓存", systemImage: "waveform")
                        Spacer()
                        Text(audioCacheSize)
                            .appThemeText(.secondary)
                    }
                }

                settingsCardRow {
                    Button(role: .destructive) {
                        showClearAudioCacheAlert = true
                    } label: {
                        Text("清除音频缓存")
                    }
                }

                settingsCardRow {
                    HStack {
                        AppThemeSettingsLabel("漫画图片缓存", systemImage: "photo.on.rectangle")
                        Spacer()
                        Text(mangaCacheSize)
                            .appThemeText(.secondary)
                    }
                }

                settingsCardRow {
                    Button(role: .destructive) {
                        showClearMangaCacheAlert = true
                    } label: {
                        Text("清除漫画缓存")
                    }
                }

                settingsCardRow {
                    HStack {
                        AppThemeSettingsLabel("封面图片缓存", systemImage: "photo")
                        Spacer()
                        Text(imageCacheSize)
                            .appThemeText(.secondary)
                    }
                }

                settingsCardRow {
                    Button(role: .destructive) {
                        showClearImageCacheAlert = true
                    } label: {
                        Text("清除封面缓存")
                    }
                }

                settingsCardRow {
                    Button(role: .destructive) {
                        showClearAllAlert = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("清除全部缓存")
                            Spacer()
                        }
                    }
                }
            }
        }
        .settingsCardListStyle()
        .navigationTitle("缓存管理")
        .onAppear { updateCacheSize() }
        .alert("确认清除章节缓存", isPresented: $showClearCacheAlert) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                chapterCache.clearAllCache()
                updateCacheSize()
            }
        } message: {
            Text("清除后所有已下载的章节将被删除")
        }
        .alert("确认清除音频缓存", isPresented: $showClearAudioCacheAlert) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                Task {
                    await AudioCacheService.shared.clearAllCache()
                    updateCacheSize()
                }
            }
        } message: {
            Text("清除后听书音频需要重新下载")
        }
        .alert("确认清除漫画缓存", isPresented: $showClearMangaCacheAlert) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                Task {
                    await MangaImageCacheService.shared.clearAll()
                    updateCacheSize()
                }
            }
        } message: {
            Text("清除后漫画图片需要重新下载")
        }
        .alert("确认清除封面缓存", isPresented: $showClearImageCacheAlert) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                Task {
                    await ImageCacheService.shared.clearCache()
                    updateCacheSize()
                }
            }
        } message: {
            Text("清除后封面图片需要重新下载")
        }
        .alert("确认清除全部缓存", isPresented: $showClearAllAlert) {
            Button("取消", role: .cancel) {}
            Button("全部清除", role: .destructive) {
                Task {
                    chapterCache.clearAllCache()
                    await AudioCacheService.shared.clearAllCache()
                    await MangaImageCacheService.shared.clearAll()
                    await ImageCacheService.shared.clearCache()
                    updateCacheSize()
                }
            }
        } message: {
            Text("将清除所有类型的缓存数据，对应内容需要重新从网络加载")
        }
    }

    private func updateCacheSize() {
        Task {
            cacheSize = await chapterCache.formattedCacheSize()
            audioCacheSize = await AudioCacheService.shared.formattedCacheSize()
            mangaCacheSize = await MangaImageCacheService.shared.formattedCacheSize()
            imageCacheSize = await ImageCacheService.shared.formattedCacheSize()
        }
    }
}
