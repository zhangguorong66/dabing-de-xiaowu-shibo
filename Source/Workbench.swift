import SwiftUI
import AppKit

struct LiveRoom: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var platform: String
    var address: String
    var url: URL? { URL(string: address) }
}

private let ink = Color(red: 0.10, green: 0.16, blue: 0.19)
private let muted = Color(red: 0.32, green: 0.38, blue: 0.43)
private let jade = Color(red: 0.06, green: 0.46, blue: 0.35)
private let mint = Color(red: 0.89, green: 0.95, blue: 0.92)
private let paper = Color(red: 0.947, green: 0.957, blue: 0.958)
private let rule = Color(red: 0.87, green: 0.90, blue: 0.91)

private enum Page: String, CaseIterable {
    case overview = "监控总览", rooms = "监控账号", capture = "窗口录制", recordings = "录制素材", comments = "评论时间轴", metrics = "直播数据", settings = "采集设置"
    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .rooms: return "person.2"
        case .capture: return "record.circle"
        case .recordings: return "rectangle.stack"
        case .comments: return "text.bubble"
        case .metrics: return "chart.bar.xaxis"
        case .settings: return "gearshape"
        }
    }
}

private struct Archive: Identifiable {
    var id: URL { folder }
    let folder: URL
    let info: SessionInfo
    let bytes: Int64
    var title: String { info.roomName ?? info.platform + "直播" }
    var video: URL { folder.appendingPathComponent("直播录像.mp4") }
    var csv: URL { folder.appendingPathComponent("直播数据.csv") }
    var comments: URL { folder.appendingPathComponent("弹幕.jsonl") }
    init?(_ url: URL) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url.appendingPathComponent("场次.json")),
              let info = try? decoder.decode(SessionInfo.self, from: data) else { return nil }
        folder = url
        self.info = info
        let urls = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        bytes = urls.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

private struct CommentEntry: Decodable {
    let timecode: String
    let text: String
}

private struct RoomForm: Identifiable {
    let id = UUID()
    let room: LiveRoom?
}

private enum RoomFilter: String, CaseIterable {
    case all = "全部状态", connected = "已连接", waiting = "待连接"
}

struct Workbench: View {
    @ObservedObject var model: Recorder
    @AppStorage("RoomCapture.Rooms") private var roomData = Data()
    @State private var page = Page.overview
    @State private var platform = "全部平台"
    @State private var filter = RoomFilter.all
    @State private var search = ""
    @State private var archives: [Archive] = []
    @State private var freeSpace: Int64?
    @State private var refreshed = Date()
    @State private var selection: URL?
    @State private var commentRows: [CommentEntry] = []
    @State private var form: RoomForm?
    @State private var removal: LiveRoom?

    private var rooms: [LiveRoom] { (try? JSONDecoder().decode([LiveRoom].self, from: roomData)) ?? [] }
    private var connected: Bool { [.ready, .starting, .recording, .saving].contains(model.phase) }
    private var writing: Bool { model.phase.busy }
    private var attached: UUID? { connected ? model.selectedRoom?.id : nil }
    private var visibleRooms: [LiveRoom] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return rooms.filter { room in
            let matches = term.isEmpty || room.name.localizedCaseInsensitiveContains(term) || room.address.localizedCaseInsensitiveContains(term)
            return matches && (platform == "全部平台" || room.platform == platform) &&
                (filter == .all || (filter == .connected ? attached == room.id : attached != room.id))
        }
    }
    private var activeArchive: Archive? { archives.first { $0.id == selection } ?? archives.first }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(rule).frame(width: 1)
            VStack(spacing: 0) {
                topBar
                Rectangle().fill(rule).frame(height: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch page {
                        case .overview, .rooms: overview
                        case .capture: Studio(model: model)
                        case .recordings: recordingList
                        case .comments, .metrics: archiveDetail
                        case .settings: settings
                        }
                    }
                    .frame(maxWidth: 1100, alignment: .leading)
                    .padding(.horizontal, 22).padding(.vertical, 19)
                    .frame(maxWidth: .infinity)
                }
            }
            .background(paper)
        }
        .font(.system(size: 13))
        .foregroundStyle(ink)
        .preferredColorScheme(.light)
        .tint(jade)
        .frame(minWidth: 820, minHeight: 540)
        .onAppear(perform: refresh)
        .onChange(of: model.history) { _, files in updateArchives(files) }
        .sheet(item: $form) { entry in
            AccountEditor(room: entry.room) { room in
                var updated = rooms
                if let index = updated.firstIndex(where: { $0.id == room.id }) { updated[index] = room }
                else { updated.append(room) }
                if model.selectedRoom?.id == room.id, !writing {
                    model.disconnect()
                    model.selectedRoom = room
                    model.platform = room.platform
                }
                saveRooms(updated)
                search = ""; platform = "全部平台"; filter = .all
            }
        }
        .alert("移除监控账号？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            Button("取消", role: .cancel) { removal = nil }
            Button("移除", role: .destructive) {
                if let room = removal {
                    if model.selectedRoom?.id == room.id, !writing { model.disconnect(); model.selectedRoom = nil }
                    saveRooms(rooms.filter { $0.id != room.id })
                }
                removal = nil
            }
        } message: { Text(removal?.name ?? "") }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: "waveform").font(.system(size: 17, weight: .semibold))
                    .frame(width: 33, height: 33).foregroundStyle(.white).background(jade, in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text("拾播").font(.system(size: 17, weight: .bold))
                    Text("直播监控工作台").font(.system(size: 11)).foregroundStyle(muted)
                }
            }.padding(.horizontal, 8).padding(.bottom, 15)
            ForEach(Page.allCases.filter { $0 != .settings }, id: \.self, content: nav)
            Divider().padding(.vertical, 7)
            nav(.settings)
            Spacer(minLength: 8)
            Divider().padding(.bottom, 5)
            Label("本地存储", systemImage: "internaldrive").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 8)
            if let freeSpace {
                Text("剩余 " + sizeText(freeSpace)).font(.system(size: 11)).foregroundStyle(muted).padding(.horizontal, 8)
            }
            Button { model.showFolder(model.outputRoot) } label: {
                Label("打开素材目录", systemImage: "arrow.up.right").font(.system(size: 11))
            }.buttonStyle(.link).padding(.horizontal, 8).padding(.top, 3)
        }
        .padding(.horizontal, 11).padding(.vertical, 16).frame(width: 169, alignment: .leading)
        .background(Color.white)
    }

    private func nav(_ destination: Page) -> some View {
        Button { page = destination } label: {
            HStack(spacing: 9) {
                Image(systemName: destination.icon).frame(width: 16)
                Text(destination.rawValue)
                Spacer()
                if destination == .capture && writing { Circle().fill(.red).frame(width: 6, height: 6) }
            }
            .font(.system(size: 13, weight: page == destination ? .semibold : .regular))
            .foregroundStyle(page == destination ? jade : muted)
            .padding(.horizontal, 9).frame(height: 35)
            .background(page == destination ? mint : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Text("工作台").foregroundStyle(muted)
            Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(muted)
            Text(page.rawValue).fontWeight(.medium)
            Spacer()
            Label(writing ? "正在写入 · " + timecode(model.duration) : connected ? "窗口已连接" : "本地工作台", systemImage: writing ? "record.circle.fill" : "circle.fill")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(writing ? .red : jade)
            Text(refreshed.formatted(date: .omitted, time: .shortened)).monospacedDigit().foregroundStyle(muted)
        }
        .padding(.horizontal, 22).frame(height: 43).background(.white)
    }

    @ViewBuilder private var overview: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(page.rawValue).font(.system(size: 25, weight: .bold))
                Text("管理抖音、快手直播间和本地录制素材").font(.system(size: 12)).foregroundStyle(muted)
            }
            Spacer()
            Button(action: refresh) { Label("刷新数据", systemImage: "arrow.clockwise") }.buttonStyle(DeskButton())
            Button { form = RoomForm(room: nil) } label: { Label("添加监控", systemImage: "plus") }.buttonStyle(DeskButton(primary: true))
        }

        if page == .overview {
            HStack(spacing: 10) {
                stat("监控账号", "\(rooms.count)", "person.2", jade, "本地保存的直播间")
                stat("已连接窗口", connected ? "1" : "0", "dot.radiowaves.left.and.right", .orange, "当前窗口采集")
                stat("正在写入", writing ? "1" : "0", "record.circle", .purple, "当前录制任务")
                stat("已采集素材", archives.isEmpty ? "0 KB" : sizeText(archives.reduce(0) { $0 + $1.bytes }), "film.stack", .blue, "\(archives.count) 场录制 · \(archives.reduce(0) { $0 + $1.info.commentCount }) 条评论")
            }
        }

        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Text("直播监控").font(.system(size: 16, weight: .bold))
                Text("\(rooms.count)").font(.system(size: 11, weight: .medium)).foregroundStyle(jade).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(mint, in: RoundedRectangle(cornerRadius: 4))
                Spacer()
                Text("打开直播间后，选中窗口开始采集").font(.system(size: 11)).foregroundStyle(muted)
            }
            HStack(spacing: 8) {
                Picker("平台", selection: $platform) {
                    ForEach(["全部平台", "抖音", "快手"], id: \.self) { Text($0).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 190)
                Spacer()
                TextField("搜索账号名称或直播间地址", text: $search).textFieldStyle(.roundedBorder).frame(width: 190)
                Picker("状态", selection: $filter) {
                    ForEach(RoomFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 94)
            }
            if rooms.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    platformCard("抖音", "music.note", jade, "https://live.douyin.com/")
                    platformCard("快手", "video", Color(red: 0.63, green: 0.36, blue: 0.16), "https://live.kuaishou.com/")
                    VStack(alignment: .leading, spacing: 9) {
                        Image(systemName: "plus.circle").font(.system(size: 20)).foregroundStyle(jade)
                        Text("保存常用直播间").fontWeight(.semibold)
                        Text("添加链接后，可在这里打开和录制。").font(.system(size: 11)).foregroundStyle(muted)
                        Button("添加监控") { form = RoomForm(room: nil) }.buttonStyle(DeskButton())
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12).deskCard()
                }
            } else if visibleRooms.isEmpty {
                empty("没有匹配的账号", "试试清空搜索词，或切换平台和状态。", "magnifyingglass")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 340), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(visibleRooms, content: roomCard)
                }
            }
        }
        if page == .overview && !archives.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("最近录制").font(.system(size: 16, weight: .bold))
                    Spacer()
                    Button("全部素材") { page = .recordings }.buttonStyle(DeskButton())
                }
                ForEach(archives.prefix(2)) { archive in
                    HStack(spacing: 9) {
                        Image(systemName: "film").foregroundStyle(jade)
                        Text(archive.title).fontWeight(.semibold).lineLimit(1)
                        Spacer()
                        Text(archive.info.startedAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(muted)
                        Text(timecode(archive.info.durationSeconds)).monospacedDigit().foregroundStyle(muted)
                        Button("查看文件") { model.showFolder(archive.folder) }.buttonStyle(DeskButton())
                    }.padding(.horizontal, 10).padding(.vertical, 5).deskCard()
                }
            }
        }
    }

    private func stat(_ name: String, _ value: String, _ icon: String, _ tint: Color, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).font(.system(size: 12)).foregroundStyle(muted)
                Spacer(minLength: 0)
                Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 25, height: 25).background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
            }
            Text(value).font(.system(size: 24, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            Text(note).font(.system(size: 10)).foregroundStyle(muted).lineLimit(1)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).deskCard()
    }

    private func platformCard(_ name: String, _ icon: String, _ tint: Color, _ address: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint).frame(height: 20)
            Text(name + "直播").fontWeight(.semibold)
            Text("在浏览器打开平台直播页").font(.system(size: 11)).foregroundStyle(muted)
            Button { if let url = URL(string: address) { NSWorkspace.shared.open(url) } } label: {
                Label("打开直播", systemImage: "arrow.up.right")
            }.buttonStyle(DeskButton())
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).deskCard()
    }

    private func roomCard(_ room: LiveRoom) -> some View {
        let active = attached == room.id
        let isDouyin = room.platform == "抖音"
        let tint = isDouyin ? jade : Color(red: 0.63, green: 0.36, blue: 0.16)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(room.platform, systemImage: isDouyin ? "music.note" : "video").font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                Spacer()
                Text(active ? (writing ? "录制任务进行中" : "窗口已连接") : "待连接").font(.system(size: 10, weight: .medium)).foregroundStyle(active ? jade : muted)
                    .padding(.horizontal, 7).padding(.vertical, 4).background(.white, in: Capsule())
            }.padding(10).background(tint.opacity(0.085))
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Text(String(room.name.prefix(1))).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                        .frame(width: 28, height: 28).background(tint.opacity(0.1), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(room.name).fontWeight(.semibold).lineLimit(1)
                        Text(room.url?.lastPathComponent.isEmpty == false ? (room.url?.lastPathComponent ?? "") : (room.url?.host ?? "")).font(.system(size: 10)).foregroundStyle(muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Button("编辑账号") { form = RoomForm(room: room) }
                        Button("移除账号", role: .destructive) { removal = room }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .disabled(writing && model.selectedRoom?.id == room.id)
                }
                HStack(spacing: 5) {
                    ForEach(Field.metrics) { field in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(field.rawValue).font(.system(size: 10)).foregroundStyle(muted)
                            Text(active ? (model.counts[field] ?? "—") : "—").monospacedDigit().lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Divider()
                HStack(spacing: 5) {
                    Button { if let url = room.url { NSWorkspace.shared.open(url) } } label: { Text("打开直播") }.buttonStyle(DeskButton())
                    Spacer(minLength: 0)
                    Button(active ? "查看录制台" : "去录制") { prepare(room) }.buttonStyle(DeskButton(primary: true))
                        .disabled(writing && !active)
                }
            }.padding(10)
        }.deskCard()
    }

    private var recordingList: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("录制素材").font(.system(size: 25, weight: .bold))
                Spacer()
                Button { model.showFolder(model.outputRoot) } label: { Label("打开素材目录", systemImage: "folder") }.buttonStyle(DeskButton())
            }
            if archives.isEmpty { empty("还没有录制素材", "完成录制后，录像和数据会自动出现在这里。", "film.stack") }
            ForEach(archives) { archive in
                HStack(spacing: 11) {
                    Image(systemName: "film").foregroundStyle(jade).frame(width: 29, height: 29).background(mint, in: RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(archive.title).fontWeight(.semibold).lineLimit(1)
                        Text(archive.info.startedAt.formatted(date: .abbreviated, time: .shortened) + " · " + timecode(archive.info.durationSeconds) + " · " + sizeText(archive.bytes))
                            .font(.system(size: 11)).foregroundStyle(muted)
                    }
                    Spacer()
                    Button("播放") { NSWorkspace.shared.open(archive.video) }.buttonStyle(DeskButton())
                        .disabled(!FileManager.default.fileExists(atPath: archive.video.path))
                    Button("查看文件") { model.showFolder(archive.folder) }.buttonStyle(DeskButton())
                }.padding(10).deskCard()
            }
        }
    }

    private var archiveDetail: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(page.rawValue).font(.system(size: 25, weight: .bold))
                Spacer()
                if let activeArchive {
                    Picker("场次", selection: Binding(get: { Optional(activeArchive.id) }, set: { selection = $0 })) {
                        ForEach(archives) { archive in
                            Text(archive.title + " · " + archive.info.startedAt.formatted(date: .abbreviated, time: .shortened)).tag(Optional(archive.id))
                        }
                    }.labelsHidden().frame(maxWidth: 300)
                }
            }
            if let activeArchive {
                if page == .comments {
                    HStack {
                        Text("已采集 \(activeArchive.info.commentCount) 条").foregroundStyle(muted)
                        Spacer()
                        Button("打开完整弹幕文件") { NSWorkspace.shared.activateFileViewerSelecting([activeArchive.comments]) }.buttonStyle(DeskButton())
                    }
                    if commentRows.isEmpty { empty("本场没有识别到评论", "采集到的弹幕会带有对应的录像时间。", "text.bubble") }
                    else {
                        if activeArchive.info.commentCount > commentRows.count {
                            Text("此处显示前 \(commentRows.count) 条，完整记录见弹幕文件。").font(.caption).foregroundStyle(muted)
                        }
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(commentRows.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: 14) {
                                    Text(item.timecode).monospacedDigit().font(.system(size: 11, weight: .semibold)).foregroundStyle(jade)
                                    Text(item.text).textSelection(.enabled)
                                    Spacer()
                                }.padding(.horizontal, 12).padding(.vertical, 7)
                                Divider()
                            }
                        }.deskCard()
                    }
                } else {
                    HStack {
                        Text("在线人数、点赞和累计观看，随录像时间记录。").foregroundStyle(muted)
                        Spacer()
                        Button("打开 CSV") { NSWorkspace.shared.open(activeArchive.csv) }.buttonStyle(DeskButton())
                    }
                    MetricTable(archive: activeArchive).id(activeArchive.id)
                }
            } else { empty("还没有录制场次", "完成一场录制后即可查看这里的数据。", page.icon) }
        }.onChange(of: activeArchive?.id, initial: true) { _, _ in loadComments() }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("采集设置").font(.system(size: 25, weight: .bold))
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("保存位置").fontWeight(.semibold)
                    Text(model.outputRoot.path).font(.system(size: 11)).foregroundStyle(muted).textSelection(.enabled)
                }
                Spacer()
                Button("更改目录") { model.changeDirectory(); refresh() }.buttonStyle(DeskButton()).disabled(writing)
            }.padding(12).deskCard()
            VStack(alignment: .leading, spacing: 6) {
                Text("采集方式").fontWeight(.semibold)
                Text("选择已播放的直播窗口可录制声音和画面。标记区域后，同时识别画面上的弹幕和指标。").foregroundStyle(muted)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12).deskCard()
        }
    }

    private func empty(_ title: String, _ text: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).fontWeight(.semibold)
            Text(text).font(.system(size: 12)).foregroundStyle(muted)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).deskCard()
    }

    private func prepare(_ room: LiveRoom) {
        if model.selectedRoom?.id != room.id {
            guard !writing else { return }
            model.disconnect()
            model.selectedRoom = room
            model.platform = room.platform
        }
        page = .capture
    }

    private func saveRooms(_ rooms: [LiveRoom]) {
        if let data = try? JSONEncoder().encode(rooms) { roomData = data }
    }

    private func updateArchives(_ files: [URL]) {
        archives = files.compactMap(Archive.init).sorted { $0.info.startedAt > $1.info.startedAt }
    }

    private func refresh() {
        model.refreshHistory()
        updateArchives(model.history)
        let root = FileManager.default.fileExists(atPath: model.outputRoot.path) ? model.outputRoot : FileManager.default.homeDirectoryForCurrentUser
        freeSpace = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        refreshed = Date()
    }

    private func loadComments() {
        guard page == .comments, let archive = activeArchive, let handle = try? FileHandle(forReadingFrom: archive.comments) else { commentRows = []; return }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 512 * 1024)) ?? Data()
        let decoder = JSONDecoder()
        commentRows = data.split(separator: 10).prefix(500).compactMap { try? decoder.decode(CommentEntry.self, from: Data($0)) }
    }
}

private struct MetricTable: View {
    let archive: Archive
    private var rows: [[String]] {
        guard let handle = try? FileHandle(forReadingFrom: archive.csv) else { return [] }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 128 * 1024)) ?? Data()
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).dropFirst().prefix(120).compactMap {
            // Exported numeric strings may contain commas, so preserve quoted fields.
            let fields = $0.matches(of: /(?:^|,)(?:"([^"]*)"|([^,]*))/).map { String($0.1 ?? $0.2 ?? "") }
            return fields.count == 6 ? [fields[1], fields[3], fields[4], fields[5]] : nil
        }
    }
    var body: some View {
        let values = rows
        VStack(alignment: .leading, spacing: 0) {
            row(["录像时间", "在线人数", "点赞", "累计观看"]).fontWeight(.semibold).background(mint)
            if values.isEmpty { Text("本场暂无指标记录。").foregroundStyle(muted).padding(12) }
            ForEach(Array(values.enumerated()), id: \.offset) { _, values in
                Divider()
                row(values.map { $0.isEmpty ? "—" : $0 }).monospacedDigit()
            }
            if values.count == 120 { Text("此处显示前 120 条，完整记录见 CSV。").font(.caption).foregroundStyle(muted).padding(8) }
        }.deskCard()
    }
    private func row(_ values: [String]) -> some View {
        HStack(spacing: 10) {
            ForEach(values.indices, id: \.self) { index in
                Text(values[index]).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(.horizontal, 12).padding(.vertical, 7)
    }
}

private struct AccountEditor: View {
    @Environment(\.dismiss) private var dismiss
    let room: LiveRoom?
    let save: (LiveRoom) -> Void
    @State private var name: String
    @State private var address: String
    @State private var platform: String

    init(room: LiveRoom?, save: @escaping (LiveRoom) -> Void) {
        self.room = room; self.save = save
        _name = State(initialValue: room?.name ?? "")
        _address = State(initialValue: room?.address ?? "")
        _platform = State(initialValue: room?.platform ?? "抖音")
    }

    private var sanitized: (String, String)? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let url = URL(string: link), let host = url.host?.lowercased(), url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else { return nil }
        let domain = platform == "抖音" ? "douyin.com" : "kuaishou.com"
        guard host == domain || host.hasSuffix("." + domain) else { return nil }
        return (title, url.absoluteString)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(room == nil ? "添加监控账号" : "编辑监控账号").font(.title2.bold())
            Picker("平台", selection: $platform) { Text("抖音").tag("抖音"); Text("快手").tag("快手") }.pickerStyle(.segmented)
            TextField("账号名称", text: $name).textFieldStyle(.roundedBorder)
            TextField("粘贴直播间 HTTPS 链接", text: $address).textFieldStyle(.roundedBorder)
            HStack {
                Text("请填写所选平台的直播间链接。").font(.caption).foregroundStyle(muted)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard let (title, link) = sanitized else { return }
                    save(LiveRoom(id: room?.id ?? UUID(), name: title, platform: platform, address: link))
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(sanitized == nil)
            }
        }.padding(20).frame(width: 405)
    }
}

private struct DeskButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 9).frame(height: 30)
            .foregroundStyle(primary ? .white : ink)
            .background(primary ? jade : .white, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(primary ? .clear : rule))
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.44)
            .contentShape(Rectangle())
    }
}

private func sizeText(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }

private extension View {
    func deskCard() -> some View {
        background(.white, in: RoundedRectangle(cornerRadius: 9))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(rule).allowsHitTesting(false))
    }
}
