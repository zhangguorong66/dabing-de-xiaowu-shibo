import SwiftUI
import AppKit

private let captureAccent = Color(red: 0.06, green: 0.46, blue: 0.35)
private let panel = Color.white
private let edge = Color.black.opacity(0.09)
private let soft = Color(red: 0.33, green: 0.38, blue: 0.43)
private func mono(_ size: CGFloat) -> Font { .system(size: size, weight: .medium, design: .monospaced) }
private func action(_ text: String, _ icon: String, _ fn: @escaping () -> Void) -> some View {
    Button(action: fn) { Label(text, systemImage: icon) }
}

private struct CalibrationFrame: Identifiable {
    let id = UUID()
    let image: CGImage
}

struct Studio: View {
    @ObservedObject var model: Recorder
    @State private var calibration: CalibrationFrame?
    @State private var videoOnly = false

    var status: String {
        switch model.phase {
        case .idle: return model.lastFolder == nil ? "待机" : "场次已结束"
        case .connecting: return "正在连接"
        case .ready: return "窗口已连接"
        case .starting: return "正在启动"
        case .recording: return "录制中"
        case .saving: return "正在保存"
        }
    }

    var body: some View {
        dashboard
            .tint(captureAccent)
        .sheet(item: $calibration) { frame in
            RegionsView(image: frame.image, existing: model.regions) { model.regions = $0 }
        }
        .alert("录制提示", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("好") { model.notice = nil }
        } message: { Text(model.notice ?? "") }
        .confirmationDialog("尚未标记采集区域", isPresented: $videoOnly) {
            Button("标记采集区域") { if let image = model.preview { calibration = CalibrationFrame(image: image) } }
            Button("仅录制视频和声音") { model.start() }
            Button("取消", role: .cancel) {}
        } message: { Text("框选弹幕和指标后，工具会同步保存识别到的文字。") }
    }

    var dashboard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("窗口录制").font(.system(size: 27, weight: .bold))
                Spacer()
                Circle().fill(model.phase == .recording ? Color.red : (model.phase == .ready ? captureAccent : soft)).frame(width: 7, height: 7)
                Text(status).font(.system(size: 12, weight: .medium)).foregroundStyle(soft)
            }
            HStack {
                if let room = model.selectedRoom {
                    Label(room.name + " · " + room.platform, systemImage: "person.crop.circle").foregroundStyle(soft)
                    Button("解除账号关联") {
                        model.disconnect()
                        model.selectedRoom = nil
                    }.disabled(model.phase.busy || model.phase == .connecting)
                } else {
                Picker("直播平台", selection: $model.platform) {
                    Text("抖音").tag("抖音"); Text("快手").tag("快手")
                }.labelsHidden().pickerStyle(.segmented).frame(width: 142).disabled(model.phase.busy)
                }
                Spacer()
                if model.phase == .idle, let url = model.selectedRoom?.url ?? URL(string: model.platform == "抖音" ? "https://live.douyin.com/" : "https://live.kuaishou.com/") {
                    Link(destination: url) { Label("打开" + model.platform + "直播", systemImage: "arrow.up.right.square") }.foregroundStyle(soft)
                }
                if model.phase == .ready {
                    action("更换窗口", "macwindow") { model.pick() }
                    action("标记区域 · \(model.regions.count)/4", "viewfinder") { if let image = model.preview { calibration = CalibrationFrame(image: image) } }.disabled(model.preview == nil)
                }
            }
            monitor.frame(minHeight: 175, maxHeight: 280)
            HStack(spacing: 10) {
                ForEach(Field.metrics) { f in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack { Image(systemName: f.icon).foregroundStyle(captureAccent); Text(f.rawValue).foregroundStyle(soft) }.font(.caption)
                        Text(model.counts[f] ?? "—").font(mono(23))
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 15).padding(.vertical, 11)
                        .background(panel, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("弹幕时间线").font(.headline)
                    Text("\(model.messageTotal) 条").font(.caption).foregroundStyle(soft)
                    Spacer()
                    Text("录像时间").font(.caption2).foregroundStyle(soft)
                }
                Divider()
                if model.messages.isEmpty {
                    HStack {
                        Image(systemName: "text.bubble")
                        Text(model.phase == .recording ? (model.regions[.chat] == nil ? "本场未标记弹幕区域" : "等待画面中出现弹幕") : "框选直播间的弹幕列表后，识别到的文字会出现在这里。")
                    }.font(.callout).foregroundStyle(soft).frame(maxHeight: .infinity)
                } else {
                    ScrollView { VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(model.messages.reversed().enumerated()), id: \.offset) { _, row in
                            HStack(alignment: .firstTextBaseline, spacing: 13) {
                                Text(row.0).font(mono(11)).foregroundStyle(captureAccent); Text(row.1).font(.callout); Spacer()
                            }
                        }
                    } }
                }
            }.padding(13).frame(height: 103).background(panel, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(timecode(model.duration)).font(mono(21))
                    Text("录像时长").font(.caption2).foregroundStyle(soft)
                }
                Spacer()
                if let folder = model.lastFolder, !model.phase.busy { Button("查看上次录制") { model.showFolder(folder) } }
                Button {
                    if model.phase == .recording { model.stop() }
                    else if model.phase == .ready {
                        if model.regions.isEmpty { videoOnly = true } else { model.start() }
                    } else { model.pick() }
                } label: {
                    HStack { Image(systemName: model.phase == .recording ? "stop.fill" : model.phase == .ready ? "record.circle" : "macwindow.badge.plus")
                        Text(primaryTitle) }.font(.system(size: 14, weight: .bold)).frame(minWidth: 104).padding(.horizontal, 13).padding(.vertical, 10)
                    .foregroundStyle(.white).background(model.phase == .recording ? Color(red: 0.75, green: 0.21, blue: 0.20) : captureAccent, in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain)
                 .disabled([.starting, .saving, .connecting].contains(model.phase) || (model.phase == .ready && model.preview == nil))
            }
        }
    }

    var primaryTitle: String {
        switch model.phase {
        case .idle: return "选择直播窗口"
        case .connecting: return "连接中…"
        case .ready: return "开始录制"
        case .starting: return "启动中…"
        case .recording: return "停止并保存"
        case .saving: return "保存中…"
        }
    }

    var monitor: some View {
        ZStack {
            Color(red: 0.91, green: 0.94, blue: 0.93)
            if let img = model.preview {
                Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else {
                Canvas { ctx, size in
                    var grid = Path()
                    for x in stride(from: 0, to: size.width, by: 28) { grid.move(to: .init(x: x, y: 0)); grid.addLine(to: .init(x: x, y: size.height)) }
                    for y in stride(from: 0, to: size.height, by: 28) { grid.move(to: .init(x: 0, y: y)); grid.addLine(to: .init(x: size.width, y: y)) }
                    ctx.stroke(grid, with: .color(.black.opacity(0.036)), lineWidth: 1)
                }
                VStack(spacing: 9) {
                    Image(systemName: "viewfinder").font(.system(size: 36, weight: .thin)).foregroundStyle(captureAccent)
                    Text("等待直播画面").font(.system(size: 16, weight: .semibold))
                    Text("先在独立窗口播放\(model.platform)直播，再选择该窗口。").font(.callout).foregroundStyle(soft)
                }
            }
            VStack { HStack {
                Label("窗口预览", systemImage: "rectangle.inset.filled").font(.caption2).foregroundStyle(Color(white: 0.8)).padding(.horizontal, 8).padding(.vertical, 4).background(.black.opacity(0.72), in: Capsule())
                Spacer()
                if model.phase == .ready {
                    Button { model.disconnect() } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).help("断开窗口")
                }
            }; Spacer() }.padding(10)
        }.clipShape(RoundedRectangle(cornerRadius: 11)).overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(edge))
    }

}

struct RegionsView: View {
    @Environment(\.dismiss) private var dismiss
    let image: CGImage
    let apply: ([Field: CGRect]) -> Void
    @State private var regions: [Field: CGRect]
    @State private var field = Field.chat
    @State private var drag: CGRect?
    init(image: CGImage, existing: [Field: CGRect], apply: @escaping ([Field: CGRect]) -> Void) {
        self.image = image; self.apply = apply
        _regions = State(initialValue: existing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("标记采集区域").font(.title2.bold())
            Text("选一项，在画面上拖出矩形。弹幕框住聊天列表，指标各框一个数字和单位。").font(.callout).foregroundStyle(soft)
            HStack {
                Picker("字段", selection: $field) {
                    ForEach(Field.allCases) { f in Text(f.rawValue + (regions[f] == nil ? "" : " ✓")).tag(f) }
                }.labelsHidden().pickerStyle(.segmented)
                Button("清除此项") { regions[field] = nil }.disabled(regions[field] == nil)
            }
            GeometryReader { geo in
                let ratio = min(geo.size.width / CGFloat(image.width), geo.size.height / CGFloat(image.height))
                let w = CGFloat(image.width) * ratio, h = CGFloat(image.height) * ratio
                ZStack(alignment: .topLeading) {
                    Image(decorative: image, scale: 1).resizable().frame(width: w, height: h)
                    ForEach(Field.allCases) { f in
                        if let rect = (field == f ? drag : nil) ?? regions[f] {
                            let color: Color = f == field ? .yellow : .cyan
                            ZStack(alignment: .topLeading) {
                                Rectangle().fill(color.opacity(0.14))
                                Rectangle().strokeBorder(color, lineWidth: 2)
                            }.frame(width: rect.width*w, height: rect.height*h).offset(x: rect.minX*w, y: rect.minY*h)
                        }
                    }
                }.frame(width: w, height: h).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .local).onChanged { value in
                    func clamp(_ v: CGFloat) -> CGFloat { min(1, max(0, v)) }
                    let x = clamp(value.startLocation.x / w), y = clamp(value.startLocation.y / h)
                    let x2 = clamp(value.location.x / w), y2 = clamp(value.location.y / h)
                    drag = CGRect(x: min(x,x2), y: min(y,y2), width: abs(x2-x), height: abs(y2-y))
                }.onEnded { _ in
                    if let drag, drag.width*w >= 4, drag.height*h >= 4 { regions[field] = drag }
                    drag = nil
                }).frame(maxWidth: .infinity, maxHeight: .infinity)
            }.background(Color.black)
            HStack {
                Text("没有显示的指标可以留空。录制期间请保持窗口布局。").font(.caption).foregroundStyle(soft)
                Spacer(); Button("取消") { dismiss() }
                Button("保存区域") { apply(regions); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(minWidth: 635, idealWidth: 850, maxWidth: 960, minHeight: 410, idealHeight: 570, maxHeight: 700)
        .preferredColorScheme(.light)
    }
}
