// 栖造量尺 · 单文件版
// 用法：Playgrounds 新建 App 项目 → 打开第一个 .swift 文件 → 全选删掉 → 粘这段 → 运行
import SwiftUI
import PhotosUI
import UIKit
import Foundation
import AVFoundation


// ===== Models.swift =====
/// 一段墙。坐标单位毫米，src 记录这个数是实测还是照图纸填的。
struct Wall: Identifiable, Codable, Hashable {
    var id = UUID()
    var x1: Double
    var y1: Double
    var x2: Double
    var y2: Double
    var len: Double
    var src: String = "实测"

    var mid: CGPointMM { CGPointMM(x: (x1 + x2) / 2, y: (y1 + y2) / 2) }
    var isHorizontal: Bool { abs(y2 - y1) < abs(x2 - x1) }
}

struct CGPointMM: Hashable {
    var x: Double
    var y: Double
}

/// 柜位。x/y 是左下角，w 沿墙方向，d 是进深。
struct Cab: Identifiable, Codable, Hashable {
    var id = UUID()
    var x: Double
    var y: Double
    var w: Double
    var d: Double
    var name: String = "地柜"
    /// 现场扣减：门套、踢脚、留缝，出图时一起记着
    var cut: Double = 0
}

struct NoteItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var x: Double
    var y: Double
    var text: String
}

struct Room: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String = "厨房"
    var h: Double = 2780
    var walls: [Wall] = []
    var cabinets: [Cab] = []
    var notes: [NoteItem] = []

    /// 已围合的净尺寸（按最外接矩形算，够报价用了）
    var extent: (w: Double, d: Double) {
        guard !walls.isEmpty else { return (0, 0) }
        let xs = walls.flatMap { [$0.x1, $0.x2] }
        let ys = walls.flatMap { [$0.y1, $0.y2] }
        return ((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0))
    }

    var area: Double {
        let e = extent
        return e.w * e.d / 1_000_000
    }

    var closed: Bool {
        guard walls.count >= 3 else { return false }
        let f = walls.first!, l = walls.last!
        return hypot(f.x1 - l.x2, f.y1 - l.y2) < 30
    }
}

struct MeasureDoc: Codable {
    var title: String = ""
    var client: String = ""
    var address: String = ""
    var phone: String = ""
    var note: String = ""
    var rooms: [Room] = []

    enum CodingKeys: String, CodingKey {
        case title, client, address, phone, note, rooms
    }

    init() {}

    // 老存档没有客户字段也能读进来，不丢量好的数据
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        client = try c.decodeIfPresent(String.self, forKey: .client) ?? ""
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
        phone = try c.decodeIfPresent(String.self, forKey: .phone) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        rooms = try c.decodeIfPresent([Room].self, forKey: .rooms) ?? []
    }
}

/// 一家客户 = 一个项目。所有项目都躺在 iPad 的同一个文件夹里，随时切回来接着量。
struct Project: Identifiable, Codable {
    var id = UUID()
    var doc: MeasureDoc = MeasureDoc()
    var updated: Date = Date()
    var name: String {
        let t = doc.title.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { return t }
        let c = doc.client.trimmingCharacters(in: .whitespaces)
        return c.isEmpty ? "未命名客户" : c
    }
    var sub: String {
        let a = doc.address.trimmingCharacters(in: .whitespaces)
        return a.isEmpty ? "没填地址" : a
    }
}

/// 标注颜色。工地上彩色比黑白好认，红=要改，绿=已复尺。
enum MarkColor: String, CaseIterable, Identifiable {
    case amber = "C88E5B"
    case red = "E0574B"
    case blue = "4A8FE0"
    case green = "3FA96B"
    case violet = "9A6BD6"
    case white = "F2F2F2"
    var id: String { rawValue }
    var ui: Color { Color(hex: rawValue) }
    var name: String {
        switch self {
        case .amber: return "棕"
        case .red: return "红"
        case .blue: return "蓝"
        case .green: return "绿"
        case .violet: return "紫"
        case .white: return "白"
        }
    }
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xFF) / 255
        let g = Double((v >> 8) & 0xFF) / 255
        let b = Double(v & 0xFF) / 255
        self = Color(red: r, green: g, blue: b)
    }
}


// ===== DXF.swift =====
/// 跟电脑端 dxf.js 完全一样的规则：R12、单位毫米、中文走 \U+ 转义、纯 ASCII
enum DXFBuilder {

    static let layers: [(String, Int)] = [
        ("WALL", 7), ("CAB", 30), ("DIM", 8), ("NOTE", 2), ("DOOR", 4)
    ]

    static func esc(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            if u.value < 128 {
                out.unicodeScalars.append(u)
            } else if u.value <= 0xFFFF {
                out += "\\U+" + String(u.value, radix: 16, uppercase: true)
                    .paddingLeft(4, "0")
            } else {
                out += "?"
            }
        }
        return out.replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    static func num(_ v: Double) -> String {
        String(format: "%.1f", v.isFinite ? v : 0)
    }

    static func line(_ layer: String, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> String {
        t("0") + t("LINE") + t("8") + t(layer)
            + t("10") + t(num(x1)) + t("20") + t(num(y1)) + t("30") + t("0.0")
            + t("11") + t(num(x2)) + t("21") + t(num(y2)) + t("31") + t("0.0")
    }

    static func text(_ layer: String, _ x: Double, _ y: Double, _ h: Double, _ s: String) -> String {
        t("0") + t("TEXT") + t("8") + t(layer)
            + t("10") + t(num(x)) + t("20") + t(num(y)) + t("30") + t("0.0")
            + t("40") + t(num(h)) + t("1") + t(esc(s))
    }

    static func rect(_ layer: String, _ x: Double, _ y: Double, _ w: Double, _ d: Double) -> String {
        line(layer, x, y, x + w, y) + line(layer, x + w, y, x + w, y + d)
            + line(layer, x + w, y + d, x, y + d) + line(layer, x, y + d, x, y)
    }

    static func t(_ s: String) -> String { s + "\r\n" }

    static func head() -> String {
        var s = ""
        s += t("0") + t("SECTION") + t("2") + t("HEADER")
        s += t("9") + t("$ACADVER") + t("1") + t("AC1009")
        s += t("9") + t("$INSUNITS") + t("70") + t("4")
        s += t("9") + t("$EXTMIN") + t("10") + t("0.0") + t("20") + t("0.0") + t("30") + t("0.0")
        s += t("9") + t("$EXTMAX") + t("10") + t("100000.0") + t("20") + t("100000.0") + t("30") + t("0.0")
        s += t("0") + t("ENDSEC")

        s += t("0") + t("SECTION") + t("2") + t("TABLES")
        s += t("0") + t("TABLE") + t("2") + t("LTYPE") + t("70") + t("1")
        s += t("0") + t("LTYPE") + t("2") + t("CONTINUOUS") + t("70") + t("0")
            + t("3") + t("Solid line") + t("72") + t("65") + t("73") + t("0") + t("40") + t("0.0")
        s += t("0") + t("ENDTAB")

        s += t("0") + t("TABLE") + t("2") + t("LAYER") + t("70") + t("\(layers.count)")
        for (name, color) in layers {
            s += t("0") + t("LAYER") + t("2") + t(name) + t("70") + t("0")
                + t("62") + t("\(color)") + t("6") + t("CONTINUOUS")
        }
        s += t("0") + t("ENDTAB") + t("0") + t("ENDSEC")
        return s
    }

    static func build(_ doc: MeasureDoc) -> String {
        var body = t("0") + t("SECTION") + t("2") + t("ENTITIES")
        var oy = 0.0
        let gap = 1500.0

        for r in doc.rooms {
            var minx = 0.0, miny = 0.0, maxx = 0.0, maxy = 0.0

            for (i, w) in r.walls.enumerated() {
                body += line("WALL", w.x1, w.y1 + oy, w.x2, w.y2 + oy)

                if i == 0 {
                    minx = min(w.x1, w.x2); maxx = max(w.x1, w.x2)
                    miny = min(w.y1, w.y2); maxy = max(w.y1, w.y2)
                }
                minx = min(minx, w.x1, w.x2); maxx = max(maxx, w.x1, w.x2)
                miny = min(miny, w.y1, w.y2); maxy = max(maxy, w.y1, w.y2)

                let len = w.len > 0 ? w.len : hypot(w.x2 - w.x1, w.y2 - w.y1)
                let mx = (w.x1 + w.x2) / 2
                let my = (w.y1 + w.y2) / 2
                let dx: Double = w.isHorizontal ? 0 : 90
                let dy: Double = w.isHorizontal ? -90 : 0
                body += text("DIM", mx + dx, my + oy + dy, 70, "\(Int(len.rounded()))")
            }

            for c in r.cabinets {
                body += rect("CAB", c.x, c.y + oy, c.w, c.d)
                if !c.name.isEmpty {
                    body += text("NOTE", c.x + 30, c.y + oy + 30, 60, c.name)
                }
            }

            for n in r.notes {
                body += text("NOTE", n.x, n.y + oy, 70, n.text)
            }

            let area = abs((maxx - minx) * (maxy - miny)) / 1_000_000
            body += text("NOTE", minx, maxy + oy + 220, 140, r.name)
            body += text("NOTE", minx, maxy + oy + 90, 80,
                         "层高 \(Int(r.h))  面积约 " + String(format: "%.2f", area) + "㎡")

            oy += (maxy - miny) + gap
        }

        body += t("0") + t("ENDSEC") + t("0") + t("EOF")
        return head() + body
    }
}

extension String {
    func paddingLeft(_ n: Int, _ pad: String) -> String {
        var s = self
        while s.count < n { s = pad + s }
        return s
    }
}


// ===== Net.swift =====
enum Net {
    /// 问电脑“这是哪一家”
    static func info(host: String) async -> (Bool, String) {
        guard let url = URL(string: "http://\(host)/measure/info") else { return (false, "地址填错了") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            if let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let p = j["project"] as? String {
                return (true, p)
            }
            return (false, "电脑回了，但不是栖造")
        } catch {
            return (false, "连不上，检查同一个 WiFi 和端口")
        }
    }

    /// 把整份量尺推给栖造
    static func upload(host: String, doc: MeasureDoc) async -> (Bool, String) {
        guard let url = URL(string: "http://\(host)/measure") else { return (false, "地址填错了") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        guard let body = try? JSONEncoder().encode(doc) else { return (false, "数据打包失败") }
        req.httpBody = body
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            if let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let ok = (j["ok"] as? Bool) ?? false
                let msg = (j["msg"] as? String) ?? "没有回话"
                return (ok, msg)
            }
            return (false, "回来的是乱码")
        } catch {
            return (false, "发送失败：" + error.localizedDescription)
        }
    }
}


// ===== Store.swift =====
@MainActor
final class Store: ObservableObject {
    @Published var projects: [Project] = []
    @Published var currentID: UUID? = nil
    @Published var doc = MeasureDoc()
    @Published var roomIndex = 0
    @Published var showNewProject = false
    @Published var host: String {
        didSet { UserDefaults.standard.set(host, forKey: "qz.host") }
    }
    @Published var status = "未连接"
    @Published var syncing = false
    @Published var lastSync = ""

    init() {
        host = UserDefaults.standard.string(forKey: "qz.host") ?? ""
        loadProjects()
        if let f = projects.first {
            openProject(f.id)
        } else {
            showNewProject = true
        }
    }

    var current: Project? { projects.first(where: { $0.id == currentID }) }
    var currentName: String {
        let t = doc.title.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { return t }
        let c = doc.client.trimmingCharacters(in: .whitespaces)
        return c.isEmpty ? "新客户" : c
    }

    var room: Room {
        get {
            if doc.rooms.isEmpty { return Room() }
            return doc.rooms[min(max(roomIndex, 0), doc.rooms.count - 1)]
        }
        set {
            guard !doc.rooms.isEmpty else { return }
            doc.rooms[min(max(roomIndex, 0), doc.rooms.count - 1)] = newValue
            save()
        }
    }

    // MARK: - 本地存档（所有客户都在同一个 projects.json）

    var docDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var fileURL: URL { docDir.appendingPathComponent("projects.json") }

    func save() {
        if let i = projects.firstIndex(where: { $0.id == currentID }) {
            projects[i].doc = doc
            projects[i].updated = Date()
        }
        do {
            let data = try JSONEncoder().encode(projects)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            status = "存档失败：" + error.localizedDescription
        }
    }

    func loadProjects() {
        if let data = try? Data(contentsOf: fileURL),
           let ps = try? JSONDecoder().decode([Project].self, from: data) {
            projects = ps
            return
        }
        // 老版本只有一个 doc，搬过来当一个项目，不丢东西
        let old = docDir.appendingPathComponent("qizao-measure.json")
        if let data = try? Data(contentsOf: old),
           let od = try? JSONDecoder().decode(MeasureDoc.self, from: data) {
            var p = Project()
            p.doc = od
            projects = [p]
            currentID = p.id
            doc = od
        }
    }

    // MARK: - 项目

    func openProject(_ id: UUID) {
        save()
        guard let p = projects.first(where: { $0.id == id }) else { return }
        currentID = id
        doc = p.doc
        roomIndex = 0
        if doc.rooms.isEmpty { doc.rooms = [Room(name: "厨房")] }
    }

    @discardableResult
    func newProject() -> UUID {
        save()
        var p = Project()
        p.doc.rooms = [Room(name: "厨房")]
        projects.insert(p, at: 0)
        currentID = p.id
        doc = p.doc
        roomIndex = 0
        save()
        return p.id
    }

    func deleteProject(_ id: UUID) {
        projects.removeAll { $0.id == id }
        if currentID == id {
            if let f = projects.first {
                currentID = nil
                openProject(f.id)
            } else {
                currentID = nil
                doc = MeasureDoc()
                showNewProject = true
            }
        }
        save()
    }

    func touchProject() { save() }

    // MARK: - 房间

    func addRoom(_ name: String = "新空间") {
        doc.rooms.append(Room(name: name))
        roomIndex = doc.rooms.count - 1
        save()
    }

    func deleteRoom() {
        guard doc.rooms.count > 1 else { return }
        doc.rooms.remove(at: min(roomIndex, doc.rooms.count - 1))
        roomIndex = max(0, roomIndex - 1)
        save()
    }

    // MARK: - 同步

    func ping() async {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { status = "先在设置里填电脑地址"; return }
        status = "正在找电脑…"
        let (ok, msg) = await Net.info(host: h)
        status = ok ? "已连上：" + msg : msg
    }

    func sync() async {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { status = "先在设置里填电脑地址"; return }
        guard !doc.rooms.isEmpty else { status = "还没有量到东西"; return }
        syncing = true
        status = "正在传…"
        let (ok, msg) = await Net.upload(host: h, doc: doc)
        syncing = false
        status = ok ? "已同步：" + msg : msg
        if ok {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            lastSync = f.string(from: Date())
        }
    }

    /// 本地直接出一份 DXF，没网也能带走
    func dxfText() -> String {
        DXFBuilder.build(doc)
    }

    func dxfFileURL() -> URL? {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let raw = currentName.replacingOccurrences(of: "/", with: "-")
        let name = (raw.isEmpty ? "量尺" : raw) + ".dxf"
        let u = d.appendingPathComponent(name)
        do {
            try dxfText().write(to: u, atomically: true, encoding: .ascii)
            return u
        } catch {
            return nil
        }
    }
}


// ===== Keypad.swift =====
/// 大数字键盘：站着量、戴手套也能按准
struct KeypadSheet: View {
    var title: String = "输入实测长度"
    var initial: String = ""
    var quick: [Int] = [600, 650, 700, 780, 850]
    var onDone: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""

    private let keys: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        [".", "0", "del"]
    ]

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(title).font(.system(size: 14)).foregroundColor(.secondary)
                Spacer()
                Button("关了") { dismiss() }.font(.system(size: 14))
            }
            .padding(.horizontal, 22)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(text.isEmpty ? "0" : text)
                    .font(.system(size: 62, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                Text("mm").font(.system(size: 16)).foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 22)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(quick, id: \.self) { q in
                        Button("\(q)") { text = "\(q)" }
                            .font(.system(size: 15, weight: .medium))
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(Capsule().fill(Color.white.opacity(0.10)))
                    }
                }
                .padding(.horizontal, 22)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(keys.flatMap { $0 }, id: \.self) { k in
                    Button {
                        tap(k)
                    } label: {
                        Group {
                            if k == "del" {
                                Image(systemName: "delete.left").font(.system(size: 22))
                            } else {
                                Text(k).font(.system(size: 30, weight: .regular, design: .rounded))
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 62)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.09)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22)

            Button {
                if let v = Double(text), v > 0 { onDone(v); dismiss() }
            } label: {
                Text("确认")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 58)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.79, green: 0.56, blue: 0.36)))
                    .foregroundColor(Color(red: 0.10, green: 0.07, blue: 0.04))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 22)
            .padding(.bottom, 10)
        }
        .padding(.top, 16)
        .background(Color(red: 0.05, green: 0.06, blue: 0.07))
        .onAppear { text = initial }
    }

    private func tap(_ k: String) {
        if k == "del" {
            if !text.isEmpty { text.removeLast() }
            return
        }
        if k == "." && text.contains(".") { return }
        if text.count >= 6 { return }
        text += k
    }
}


// ===== CameraPicker.swift =====
/// 系统相机（拍完直接进来标）
struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.cameraCaptureMode = .photo
        p.delegate = context.coordinator
        return p
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coord { Coord(self) }

    final class Coord: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage {
                parent.onImage(img)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}


// ===== PhotoMarkView.swift =====
struct PickLine: Identifiable, Codable, Equatable {
    var id = UUID()
    var a: CGPoint     // 归一化 0..1
    var b: CGPoint
    var len: Double = 0
    var hex: String = "C88E5B"   // 这一条用什么色
    var arc: Bool = false        // 弧形标注（转角、弧窗）
    var mid: CGPoint? = nil      // 弧的中点，归一化
}

private enum ActiveSheet: Identifiable {
    case camera
    case keypad(PickLine)
    var id: String {
        switch self {
        case .camera: return "camera"
        case .keypad(let l): return l.id.uuidString
        }
    }
}

/// 拍一张，直接在照片上拉线、填数字
struct PhotoMarkView: View {
    @EnvironmentObject var store: Store

    @State private var image: UIImage?
    @State private var lines: [PickLine] = []
    @State private var draft: PickLine? = nil
    @State private var active: ActiveSheet? = nil
    @State private var showLibrary = false
    @State private var item: PhotosPickerItem? = nil
    @State private var hint = "先拍一张，或者在照片上拉一条线"
    @State private var showDenied = false
    @State private var hex = MarkColor.amber.rawValue
    @State private var arcMode = false
    @State private var arcPts: [CGPoint] = []
    @State private var fontStep = 1

    var body: some View {
        GeometryReader { geo in
            let rect = fitRect(image: image, in: geo.size)

            ZStack {
                Color(red: 0.04, green: 0.05, blue: 0.06)

                if let img = image {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 44, weight: .light))
                            .foregroundColor(Color(red: 0.79, green: 0.56, blue: 0.36))
                        Text(hint).font(.system(size: 14)).foregroundColor(.secondary)
                    }
                }

                if image != nil {
                    Canvas { ctx, _ in
                        for l in lines {
                            drawMark(ctx, l, rect, label: Int(l.len))
                        }
                        if let d = draft {
                            drawMark(ctx, d, rect, label: nil, dashed: true)
                        }
                    }
                    .allowsHitTesting(false)

                    // 拉线手势：直的、弧的、笔和手指都行
                    GeometryReader { _ in
                        Color.clear.contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 6)
                                    .onChanged { v in
                                        let a = norm(v.startLocation, rect)
                                        let b = norm(v.location, rect)
                                        if arcMode { arcPts.append(b) }
                                        var d = PickLine(a: a, b: b)
                                        d.hex = hex
                                        d.arc = arcMode
                                        if arcMode, arcPts.count > 2 {
                                            d.mid = arcPts[arcPts.count / 2]
                                        }
                                        draft = d
                                    }
                                    .onEnded { v in
                                        guard let d0 = draft else { return }
                                        draft = nil
                                        let a = d0.a, b = d0.b
                                        arcPts = []
                                        if hypot(b.x - a.x, b.y - a.y) < 0.02 && !arcMode { return }
                                        var l = PickLine(a: a, b: b)
                                        l.hex = hex
                                        l.arc = arcMode
                                        if arcMode {
                                            l.mid = d0.mid ?? CGPoint(x: (a.x + b.x) / 2,
                                                                      y: (a.y + b.y) / 2 - 0.10)
                                        }
                                        active = .keypad(l)
                                    }
                            )
                    }
                }

                VStack {
                    HStack(spacing: 10) {
                        Button {
                            openCamera()
                        } label: {
                            Label("拍一张", systemImage: "camera")
                        }
                        .buttonStyle(ChipStyle())

                        PhotosPicker(selection: $item, matching: .images) {
                            Label("相册", systemImage: "photo")
                        }
                        .buttonStyle(ChipStyle())

                        Button {
                            lines.removeAll()
                            image = nil
                        } label: {
                            Label("重来", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(ChipStyle())

                        Spacer()

                        if !lines.isEmpty {
                            Button {
                                toRoom()
                            } label: {
                                Label("存进这间房", systemImage: "tray.and.arrow.down")
                            }
                            .buttonStyle(ChipStyle(strong: true))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                    // 第二排：颜色 / 直弧 / 字号
                    HStack(spacing: 9) {
                        ForEach(MarkColor.allCases) { c in
                            Circle()
                                .fill(c.ui)
                                .frame(width: 21, height: 21)
                                .overlay(
                                    Circle().stroke(Color.white,
                                                    lineWidth: hex == c.rawValue ? 2 : 0)
                                )
                                .onTapGesture { hex = c.rawValue }
                        }

                        Rectangle().fill(Color.white.opacity(0.15))
                            .frame(width: 1, height: 18).padding(.horizontal, 2)

                        Button {
                            arcMode.toggle()
                        } label: {
                            Text(arcMode ? "弧形" : "直线")
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Capsule().fill(Color.white.opacity(arcMode ? 0.28 : 0.10)))
                                .foregroundColor(.white)
                        }
                        .buttonStyle(.plain)

                        Button {
                            fontStep = fontStep == 1 ? 2 : (fontStep == 2 ? 0 : 1)
                        } label: {
                            Text(["小字", "中字", "大字"][fontStep])
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                                .foregroundColor(.white)
                        }
                        .buttonStyle(.plain)

                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    Spacer()

                    if image != nil {
                        Text(arcMode
                             ? "弧形：顺着转角弯着拖一笔，松手填弧长"
                             : "手指或笔在照片上拉一条线，松手填数字")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.55))
                            .padding(.bottom, 12)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .padding(10)
        .sheet(item: $active) { s in
            switch s {
            case .camera:
                CameraPicker { img in
                    image = img
                    lines.removeAll()
                    savePhoto()
                }
                .ignoresSafeArea()
            case .keypad(let line):
                KeypadSheet(title: line.arc ? "这段弧多长" : "这条多长", initial: "") { v in
                    var l = line
                    l.len = v
                    lines.append(l)
                    var r = store.room
                    let tag = line.arc ? "弧形" : "直线"
                    r.notes.append(NoteItem(x: 200, y: Double(lines.count) * 120,
                                            text: "照片 · 第\(lines.count)条\(tag) \(Int(v))"))
                    store.room = r
                }
            }
        }
        .onChange(of: item) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    await MainActor.run {
                        image = img
                        lines.removeAll()
                        savePhoto()
                    }
                }
            }
        }
        .onAppear { loadPhoto() }
        .onChange(of: lines) { _ in savePhoto() }
        .alert("相机没开权限", isPresented: $showDenied) {
            Button("去设置里打开") {
                if let u = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(u)
                }
            }
            Button("先算了", role: .cancel) {}
        } message: {
            Text("设置 → 栖造量尺 → 相机，打开后再回来拍。也可以先用「相册」选照片。")
        }
    }

    // MARK: - 相机

    private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            hint = "这台设备没有相机，点右边「相册」选照片"
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            active = .camera
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    if ok { active = .camera } else { showDenied = true }
                }
            }
        default:
            showDenied = true
        }
    }

    // MARK: - 存档（照片 + 标注，退出再进还在）

    private var photoDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var imgURL: URL { photoDir.appendingPathComponent("photo-current.jpg") }
    private var linesURL: URL { photoDir.appendingPathComponent("photo-marks.json") }

    private func savePhoto() {
        if let img = image, let d = img.jpegData(compressionQuality: 0.8) {
            try? d.write(to: imgURL)
        } else if image == nil {
            try? FileManager.default.removeItem(at: imgURL)
        }
        if let d = try? JSONEncoder().encode(lines) {
            try? d.write(to: linesURL)
        }
    }

    private func loadPhoto() {
        if let d = try? Data(contentsOf: linesURL),
           let ls = try? JSONDecoder().decode([PickLine].self, from: d) {
            lines = ls
        }
        if let d = try? Data(contentsOf: imgURL), let img = UIImage(data: d) {
            image = img
            hint = "接着在照片上拉线"
        }
    }

    // MARK: - 坐标

    private func fitRect(image: UIImage?, in size: CGSize) -> CGRect {
        guard let image, image.size.width > 0, image.size.height > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        let ar = image.size.width / image.size.height
        if size.width / size.height > ar {
            let h = size.height
            let w = h * ar
            return CGRect(x: (size.width - w) / 2, y: 0, width: w, height: h)
        } else {
            let w = size.width
            let h = w / ar
            return CGRect(x: 0, y: (size.height - h) / 2, width: w, height: h)
        }
    }

    private func norm(_ p: CGPoint, _ r: CGRect) -> CGPoint {
        guard r.width > 0, r.height > 0 else { return .zero }
        return CGPoint(x: min(max((p.x - r.minX) / r.width, 0), 1),
                       y: min(max((p.y - r.minY) / r.height, 0), 1))
    }

    private func pt(_ n: CGPoint, _ r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + n.x * r.width, y: r.minY + n.y * r.height)
    }

    private func drawMark(_ ctx: GraphicsContext, _ l: PickLine, _ r: CGRect,
                          label: Int?, dashed: Bool = false) {
        let col = Color(hex: l.hex)
        let A = pt(l.a, r)
        let B = pt(l.b, r)
        var p = Path()
        var midP = CGPoint(x: (A.x + B.x) / 2, y: (A.y + B.y) / 2)

        if l.arc, let m = l.mid {
            let M = pt(m, r)
            let ctrl = CGPoint(x: 2 * M.x - (A.x + B.x) / 2,
                              y: 2 * M.y - (A.y + B.y) / 2)
            p.move(to: A)
            p.addQuadCurve(to: B, control: ctrl)
            midP = CGPoint(x: 0.25 * A.x + 0.5 * ctrl.x + 0.25 * B.x,
                           y: 0.25 * A.y + 0.5 * ctrl.y + 0.25 * B.y)
        } else {
            p.move(to: A)
            p.addLine(to: B)
        }

        let style = StrokeStyle(lineWidth: dashed ? 2 : 2.6,
                                lineCap: .round,
                                dash: dashed ? [6, 4] : [])
        ctx.stroke(p, with: .color(dashed ? col.opacity(0.55) : col), style: style)

        for q in [A, B] {
            let dot = Path(ellipseIn: CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8))
            ctx.fill(dot, with: .color(dashed ? col.opacity(0.55) : col))
        }

        if let label, label > 0 {
            let fs = [11.0, 14.0, 18.0][fontStep]
            let s = (l.arc ? "弧 " : "") + "\(label)"
            let txt = Text(s)
                .font(.system(size: fs, weight: .semibold))
                .foregroundColor(col)
            ctx.draw(txt, at: CGPoint(x: midP.x, y: midP.y - fs * 0.95))
        }
    }

    private func toRoom() {
        var r = store.room
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
        for (i, l) in lines.enumerated() {
            let tag = l.arc ? "弧形" : "直线"
            r.notes.append(NoteItem(x: 200, y: Double(i) * 120,
                                    text: "照片标注 \(i + 1) \(tag)：\(Int(l.len))  \(stamp)"))
        }
        store.room = r
        lines.removeAll()
        image = nil
        savePhoto()
        hint = "已存进这间房，可以换下一面墙"
    }
}

struct ChipStyle: ButtonStyle {
    var strong = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                Capsule().fill(strong
                               ? Color(red: 0.79, green: 0.56, blue: 0.36)
                               : Color.white.opacity(configuration.isPressed ? 0.20 : 0.10))
            )
            .foregroundColor(strong ? Color(red: 0.10, green: 0.07, blue: 0.04) : .white)
    }
}


// ===== SketchView.swift =====
struct SketchSheet: Identifiable {
    enum Kind { case length, cabinet }
    let kind: Kind
    var id: Int { kind == .length ? 0 : 1 }
}

/// 自由量房：点两下成一面墙，输长度自动定尺，连续画会自动接上
struct SketchView: View {
    @EnvironmentObject var store: Store

    @State private var start: CGPointMM? = nil
    @State private var from: CGPointMM? = nil
    @State private var dir: (dx: Double, dy: Double)? = nil
    @State private var sheet: SketchSheet? = nil
    @State private var cabDepth = "600"
    @State private var penFrom: CGPoint? = nil
    @State private var penTo: CGPoint? = nil
    @State private var penEst = ""

    var body: some View {
        GeometryReader { geo in
            let t = transform(in: geo.size)

            ZStack {
                Color(red: 0.96, green: 0.96, blue: 0.955)

                Canvas { ctx, size in
                    drawGrid(ctx, size, t)
                    drawWalls(ctx, t)
                    drawCabs(ctx, t)
                    if let s = start {
                        let p = toScreen(s, t)
                        ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)),
                                   with: .color(Color(red: 0.79, green: 0.56, blue: 0.36)), lineWidth: 2)
                    }
                    if let a = penFrom, let b = penTo {
                        var pp = Path()
                        pp.move(to: a)
                        pp.addLine(to: b)
                        ctx.stroke(pp, with: .color(Color(red: 0.79, green: 0.56, blue: 0.36)),
                                   style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [8, 5]))
                    }
                }
                .allowsHitTesting(false)

                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { v in
                                let w = toWorld(v.location, t)
                                handleTap(w)
                            }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 16)
                            .onChanged { v in
                                if penFrom == nil { penFrom = v.startLocation }
                                penTo = v.location
                            }
                            .onEnded { v in
                                penFrom = nil
                                penTo = nil
                                drawByDrag(from: v.startLocation, to: v.location, t)
                            }
                    )

                VStack {
                    HStack(spacing: 10) {
                        Text(store.room.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.black.opacity(0.75))

                        Text("\(Int(store.room.extent.w)) × \(Int(store.room.extent.d))  \(String(format: "%.2f", store.room.area))㎡")
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundColor(.black.opacity(0.45))

                        Spacer()

                        if store.room.closed {
                            Label("已闭合", systemImage: "checkmark.seal")
                                .font(.system(size: 12))
                                .foregroundColor(Color(red: 0.15, green: 0.55, blue: 0.35))
                        }

                        Button {
                            sheet = SketchSheet(kind: .cabinet)
                        } label: {
                            Label("加柜位", systemImage: "rectangle.split.1x2")
                        }
                        .buttonStyle(LightChip())

                        Button {
                            undo()
                        } label: {
                            Label("撤销", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(LightChip())
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                    Spacer()

                    Text(start == nil
                         ? "笔或手指直接拖一笔就是一面墙；也能点两下画"
                         : "接着拖下一面墙；拖回起点附近自动闭合")
                        .font(.system(size: 12))
                        .foregroundColor(.black.opacity(0.42))
                        .padding(.bottom, 12)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .padding(10)
        .sheet(item: $sheet) { s in
            switch s.kind {
            case .length:
                KeypadSheet(title: "这面墙多长", initial: penEst, quick: [600, 900, 1200, 1500, 1800, 2400, 3000]) { v in
                    commit(v)
                }
            case .cabinet:
                KeypadSheet(title: "柜位进深", initial: cabDepth, quick: [350, 400, 550, 600, 650]) { v in
                    addCab(depth: v)
                }
            }
        }
    }

    // MARK: - 交互

    /// 手指或 Apple Pencil 直接拖一笔 → 偏得少就吸成横平竖直 → 弹键盘，默认填图上估的长度
    private func drawByDrag(from p0: CGPoint, to p1: CGPoint,
                            _ t: (s: Double, ox: Double, oy: Double)) {
        let a = toWorld(p0, t)
        let b = toWorld(p1, t)
        let dx = b.x - a.x
        let dy = b.y - a.y
        guard hypot(dx, dy) > 60 else { return }

        let ang = abs(atan2(dy, dx)) * 180 / .pi
        var ddx = dx, ddy = dy
        if ang < 20 || ang > 160 {
            ddy = 0
        } else if ang > 70 && ang < 110 {
            ddx = 0
        }
        let len = hypot(ddx, ddy)
        guard len > 60 else { return }

        // 上一面的尾端就在附近就自动接上，别留缝
        var sx = a.x, sy = a.y
        if let f = from, hypot(f.x - a.x, f.y - a.y) < 120 { sx = f.x; sy = f.y }

        penEst = "\(Int(len.rounded()))"
        self.from = CGPointMM(x: sx, y: sy)
        if start == nil { start = CGPointMM(x: sx, y: sy) }
        dir = (ddx / len, ddy / len)
        sheet = SketchSheet(kind: .length)
    }

    private func handleTap(_ w: CGPointMM) {
        if start == nil {
            start = w
            from = w
            return
        }
        guard let f = from else { return }
        let dx = w.x - f.x
        let dy = w.y - f.y
        if hypot(dx, dy) < 50 { return }

        // 吸附正交：人在工地上很少画斜墙，斜的也能，只是默认吸正
        let snapped: (dx: Double, dy: Double) = abs(dx) >= abs(dy)
            ? (dx > 0 ? 1.0 : -1.0, 0.0)
            : (0.0, dy > 0 ? 1.0 : -1.0)
        dir = snapped
        penEst = ""
        sheet = SketchSheet(kind: .length)
    }

    private func commit(_ len: Double) {
        guard let f = from, let d = dir else { return }
        let end = CGPointMM(x: f.x + d.dx * len, y: f.y + d.dy * len)
        var r = store.room
        r.walls.append(Wall(x1: f.x, y1: f.y, x2: end.x, y2: end.y, len: len))
        store.room = r
        from = end

        // 画回起点附近就自动收口
        if let s = start, r.walls.count >= 3, hypot(end.x - s.x, end.y - s.y) < 80 {
            if let last = r.walls.last, hypot(last.x2 - s.x, last.y2 - s.y) > 1 {
                var rr = store.room
                rr.walls[rr.walls.count - 1].x2 = s.x
                rr.walls[rr.walls.count - 1].y2 = s.y
                store.room = rr
            }
            self.start = nil
            self.from = s
        }
        dir = nil
    }

    private func undo() {
        var r = store.room
        guard !r.walls.isEmpty else { return }
        let last = r.walls.removeLast()
        store.room = r
        from = CGPointMM(x: last.x1, y: last.y1)
        if let s = start, hypot(last.x2 - s.x, last.y2 - s.y) < 1 { start = nil }
    }

    private func addCab(depth: Double) {
        var r = store.room
        guard let w = r.walls.last else { return }
        let len = max(300, (w.len > 0 ? w.len : hypot(w.x2 - w.x1, w.y2 - w.y1)) - 100)
        let cab: Cab
        if w.isHorizontal {
            let x = min(w.x1, w.x2) + 50
            let y = w.y1 < w.y2 ? w.y1 : w.y1 - depth
            cab = Cab(x: x, y: y, w: len, d: depth, name: "地柜")
        } else {
            let y = min(w.y1, w.y2) + 50
            let x = w.x1 < w.x2 ? w.x1 : w.x1 - depth
            cab = Cab(x: x, y: y, w: depth, d: len, name: "高柜")
        }
        r.cabinets.append(cab)
        store.room = r
    }

    // MARK: - 绘制

    private func transform(in size: CGSize) -> (s: Double, ox: Double, oy: Double) {
        let ws = store.room.walls
        var minx = 0.0, miny = 0.0, maxx = 4000.0, maxy = 2800.0
        if !ws.isEmpty {
            minx = ws.flatMap { [$0.x1, $0.x2] }.min() ?? 0
            maxx = ws.flatMap { [$0.x1, $0.x2] }.max() ?? 4000
            miny = ws.flatMap { [$0.y1, $0.y2] }.min() ?? 0
            maxy = ws.flatMap { [$0.y1, $0.y2] }.max() ?? 2800
        }
        let bw = max(maxx - minx, 1500)
        let bh = max(maxy - miny, 1500)
        let s = min(size.width * 0.80 / bw, size.height * 0.76 / bh)
        let ox = size.width / 2 - (minx + bw / 2) * s
        let oy = size.height / 2 + (miny + bh / 2) * s
        return (s, ox, oy)
    }

    private func toScreen(_ p: CGPointMM, _ t: (s: Double, ox: Double, oy: Double)) -> CGPoint {
        CGPoint(x: p.x * t.s + t.ox, y: -p.y * t.s + t.oy)
    }

    private func toWorld(_ p: CGPoint, _ t: (s: Double, ox: Double, oy: Double)) -> CGPointMM {
        CGPointMM(x: (p.x - t.ox) / t.s, y: -(p.y - t.oy) / t.s)
    }

    private func drawGrid(_ ctx: GraphicsContext, _ size: CGSize, _ t: (s: Double, ox: Double, oy: Double)) {
        var p = Path()
        var y = 0.0
        while y < size.height {
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: size.width, y: y))
            y += 24
        }
        var x = 0.0
        while x < size.width {
            p.move(to: CGPoint(x: x, y: 0))
            p.addLine(to: CGPoint(x: x, y: size.height))
            x += 24
        }
        ctx.stroke(p, with: .color(.black.opacity(0.045)), lineWidth: 0.5)
    }

    private func drawWalls(_ ctx: GraphicsContext, _ t: (s: Double, ox: Double, oy: Double)) {
        for w in store.room.walls {
            var p = Path()
            p.move(to: toScreen(CGPointMM(x: w.x1, y: w.y1), t))
            p.addLine(to: toScreen(CGPointMM(x: w.x2, y: w.y2), t))
            ctx.stroke(p, with: .color(.black.opacity(0.82)), lineWidth: 5)

            let m = toScreen(w.mid, t)
            let len = w.len > 0 ? w.len : hypot(w.x2 - w.x1, w.y2 - w.y1)
            let txt = Text("\(Int(len))")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.black.opacity(0.55))
            ctx.draw(txt, at: CGPoint(x: m.x, y: m.y + (w.isHorizontal ? -16 : -14)))
        }
    }

    private func drawCabs(_ ctx: GraphicsContext, _ t: (s: Double, ox: Double, oy: Double)) {
        for c in store.room.cabinets {
            let a = toScreen(CGPointMM(x: c.x, y: c.y), t)
            let b = toScreen(CGPointMM(x: c.x + c.w, y: c.y + c.d), t)
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                           width: abs(b.x - a.x), height: abs(b.y - a.y))
            ctx.stroke(Path(r), with: .color(Color(red: 0.79, green: 0.56, blue: 0.36)), lineWidth: 1.6)
        }
    }
}

struct LightChip: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.black.opacity(configuration.isPressed ? 0.10 : 0.05)))
            .foregroundColor(.black.opacity(0.7))
    }
}


// ===== RootView.swift =====
struct RootView: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 1
    @State private var rootSheet: RootSheet? = nil

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack {
                switch tab {
                case 0: PhotoMarkView()
                case 1: SketchView()
                default: ExportView()
                }
            }
            bottomBar
        }
        .background(Color(red: 0.05, green: 0.06, blue: 0.07).ignoresSafeArea())
        .sheet(item: $rootSheet) { s in
            switch s {
            case .settings: SettingsSheet()
            case .projects: ProjectListView()
            case .edit: ProjectEditView()
            }
        }
        .onAppear {
            if store.showNewProject {
                store.showNewProject = false
                rootSheet = .edit
            }
        }
        .onChange(of: scenePhase) { ph in
            if ph != .active { store.save() }
        }
    }

    private enum RootSheet: String, Identifiable {
        case settings, projects, edit
        var id: String { rawValue }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                rootSheet = .projects
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.currentName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(store.doc.address.isEmpty ? "点这里换客户 / 新建" : store.doc.address)
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.42))
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.5))
                }
            }
            .buttonStyle(.plain)

            Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 20)

            Menu {
                ForEach(Array(store.doc.rooms.enumerated()), id: \.offset) { i, r in
                    Button(r.name) { store.roomIndex = i }
                }
                Divider()
                Button("再加一间") { store.addRoom() }
                Button("删掉这一间", role: .destructive) { store.deleteRoom() }
            } label: {
                HStack(spacing: 6) {
                    Text(store.room.name).font(.system(size: 15))
                    Image(systemName: "chevron.down").font(.system(size: 11))
                }
                .foregroundColor(.white.opacity(0.85))
            }

            Spacer()

            Text(store.status)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.45))
                .lineLimit(1)

            Button {
                Task { await store.sync() }
            } label: {
                HStack(spacing: 5) {
                    if store.syncing {
                        ProgressView().scaleEffect(0.7).tint(.white)
                    } else {
                        Image(systemName: "arrow.up.to.line")
                    }
                    Text("同步")
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 13).padding(.vertical, 8)
                .background(Capsule().fill(Color(red: 0.79, green: 0.56, blue: 0.36)))
                .foregroundColor(Color(red: 0.10, green: 0.07, blue: 0.04))
            }
            .buttonStyle(.plain)
            .disabled(store.syncing)

            Button {
                rootSheet = .settings
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15))
                    .foregroundColor(.white.opacity(0.8))
                    .padding(8)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var bottomBar: some View {
        HStack(spacing: 4) {
            tabButton("照片", "camera", 0)
            tabButton("草图", "pencil.and.outline", 1)
            tabButton("出图", "square.and.arrow.up", 2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.03))
    }

    private func tabButton(_ name: String, _ icon: String, _ idx: Int) -> some View {
        Button {
            tab = idx
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 17))
                Text(name).font(.system(size: 11))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .foregroundColor(tab == idx ? Color(red: 0.79, green: 0.56, blue: 0.36) : .white.opacity(0.45))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 出图

struct ExportView: View {
    @EnvironmentObject var store: Store
    @State private var fileURL: URL? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(store.currentName)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(.white)
                    if !store.doc.address.isEmpty {
                        Text(store.doc.address)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.55))
                    }
                    HStack(spacing: 12) {
                        if !store.doc.client.isEmpty {
                            Text("客户 " + store.doc.client)
                        }
                        if !store.doc.phone.isEmpty {
                            Text(store.doc.phone)
                        }
                        Text("\(store.doc.rooms.count) 个空间")
                    }
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.5))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                ForEach(store.doc.rooms) { r in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(r.name).font(.system(size: 14, weight: .medium)).foregroundColor(.white.opacity(0.9))
                            Spacer()
                            Text("\(r.walls.count) 面墙 · \(r.cabinets.count) 组柜")
                                .font(.system(size: 12)).foregroundColor(.white.opacity(0.45))
                        }
                        Text("\(Int(r.extent.w)) × \(Int(r.extent.d)) mm   \(String(format: "%.2f", r.area)) ㎡  层高 \(Int(r.h))")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundColor(.white.opacity(0.55))
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05)))
                }

                HStack(spacing: 12) {
                    Button {
                        fileURL = store.dxfFileURL()
                    } label: {
                        Label("生成 DXF", systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(ChipStyle())

                    if let u = fileURL {
                        ShareLink(item: u) {
                            Label("发给栖造/存文件", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(ChipStyle(strong: true))
                    }

                    Button {
                        Task { await store.sync() }
                    } label: {
                        Label("直接同步", systemImage: "arrow.up.to.line")
                    }
                    .buttonStyle(ChipStyle())
                }

                if let u = fileURL {
                    Text("已生成：" + u.lastPathComponent)
                        .font(.system(size: 12))
                        .foregroundColor(Color(red: 0.79, green: 0.56, blue: 0.36))
                }

                Spacer(minLength: 20)
            }
            .padding(16)
        }
    }
}

// MARK: - 设置

struct SettingsSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("这家的名字") {
                    TextField("例：国际城 A5-1504", text: $store.doc.title)
                        .onSubmit { store.save() }
                }
                Section("电脑上的栖造") {
                    TextField("192.168.1.5:8899", text: $store.host)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                    Button("试一下连不连得上") {
                        Task { await store.ping() }
                    }
                    Text(store.status).font(.footnote).foregroundColor(.secondary)
                }
                Section {
                    Text("同一个 WiFi 下，在栖造里点「扫码传文件」，窗口上方会显示这个地址和端口。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("好") { store.save(); dismiss() }
                }
            }
        }
    }
}


// ===== 客户 / 项目 =====

struct ProjectListView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if store.projects.isEmpty {
                        Text("还没有客户，点下面新建一位")
                            .font(.footnote).foregroundColor(.secondary)
                    }
                    ForEach(store.projects) { p in
                        Button {
                            store.openProject(p.id)
                            dismiss()
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(p.name)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundColor(.primary)
                                        if !p.doc.client.isEmpty && p.doc.client != p.name {
                                            Text(p.doc.client)
                                                .font(.system(size: 12))
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    Text(p.sub)
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                    Text("\(p.doc.rooms.count) 个空间 · 改于 \(fmt(p.updated))")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary.opacity(0.8))
                                }
                                Spacer()
                                if p.id == store.currentID {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(Color(red: 0.79, green: 0.56, blue: 0.36))
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .onDelete { idx in
                        let ids = idx.map { store.projects[$0].id }
                        ids.forEach { store.deleteProject($0) }
                    }
                } header: {
                    Text("所有客户都存在这一份本地存档里")
                }

                Section {
                    Button {
                        store.newProject()
                        editing = true
                    } label: {
                        Label("新建一位客户", systemImage: "plus.circle.fill")
                    }
                    Button {
                        editing = true
                    } label: {
                        Label("改当前这位的资料", systemImage: "square.and.pencil")
                    }
                    .disabled(store.currentID == nil)
                }
            }
            .navigationTitle("客户 / 项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关") { dismiss() }
                }
            }
            .sheet(isPresented: $editing) { ProjectEditView() }
        }
    }

    private func fmt(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: d)
    }
}

struct ProjectEditView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("是谁家") {
                    TextField("客户称呼，例：陈姐", text: $store.doc.client)
                    TextField("项目名，例：国际城 A5-1504", text: $store.doc.title)
                }
                Section("在哪") {
                    TextField("小区 / 楼栋 / 门牌", text: $store.doc.address, axis: .vertical)
                    TextField("电话", text: $store.doc.phone)
                        .keyboardType(.phonePad)
                }
                Section("记一笔") {
                    TextField("几口人、风格、工期、现场坑位", text: $store.doc.note, axis: .vertical)
                        .lineLimit(3...6)
                }
                Section {
                    Text("量完点右上「存好」就落盘；以后在这台 iPad 的项目列表里能随时切回来改。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("客户资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("存好") {
                        store.touchProject()
                        dismiss()
                    }
                }
            }
            .onDisappear { store.touchProject() }
        }
    }
}


// ===== QizaoApp.swift =====
@main
struct QizaoApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}

