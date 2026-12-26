import SwiftUI

/// Gallery widget preview: a custom drawing with sample data. Does not access the calendar, camera, network, or
/// disk.
struct NookPreviewCard: View {
    static let size = CGSize(width: 230, height: 128)
    let item: NookItem

    var body: some View {
        art
            .padding(12)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(.black, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
            .foregroundStyle(.white)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var art: some View {
        switch item {
        case .media: media
        case .calendar: calendar
        case .notes: notes
        case .todos: todos
        case .pomodoro: pomodoro
        case .timers: timers
        case .clipboard: rows(Self.clipboardRows)
        case .mirror: mirror
        case .pulse: pulse
        case .shortcuts: shortcuts
        case .tray: tray
        case .volume: volume
        case .usage: usage
        case .weather: weather
        }
    }

    /// (SF Symbol, title, detail) of the clipboard preview.
    static var clipboardRows: [(String, String, String)] {
        [("link", String(localized: "example.com/page"), String(localized: "Safari · 2 min")),
         ("text.alignleft", String(localized: "Meeting agenda"), String(localized: "Notes · 12 min"))]
    }

    private var media: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [.purple.opacity(0.7), .indigo.opacity(0.5)], startPoint: .top, endPoint: .bottom))
                .overlay(Image(systemName: "music.note").font(.system(size: 26)))
                .frame(width: 80, height: 80)
            VStack(spacing: 4) {
                Text("Rain on the roof").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text("Quiet Radio").font(.system(size: 11)).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    Image(systemName: "backward.fill"); Image(systemName: "pause.fill"); Image(systemName: "forward.fill")
                }
                .font(.system(size: 14)).padding(.top, 8)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var calendar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Text("Jun").font(.system(size: 18, weight: .bold)).frame(width: 44)
                ForEach(11...15, id: \.self) { day in
                    Text("\(day)").font(.system(size: 13, weight: day == 13 ? .bold : .regular))
                        .foregroundStyle(day == 13 ? Color.accentColor : .white)
                        .frame(maxWidth: .infinity)
                }
            }
            event(String(localized: "Project review"), "11:30", .blue)
            event(String(localized: "Lunch with the team"), "12:30", .orange)
        }
    }

    private func event(_ title: String, _ time: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(color).frame(width: 3, height: 18)
            Text(title).lineLimit(1)
            Spacer()
            Text(time).foregroundStyle(.secondary)
        }
        .font(.system(size: 11, weight: .medium))
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ideas").font(.system(size: 13, weight: .bold))
            ForEach([180.0, 150, 110], id: \.self) { Capsule().fill(.white.opacity(0.16)).frame(width: $0, height: 7) }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Circle().fill(.yellow).frame(width: 10, height: 10)
                Image(systemName: "bold"); Image(systemName: "italic"); Image(systemName: "underline")
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var todos: some View {
        VStack(alignment: .leading, spacing: 9) {
            task(String(localized: "Send the report"), done: false)
            task(String(localized: "Water the plants"), done: true)
            task(String(localized: "Reply to Ana"), done: false)
            Label("Add task", systemImage: "plus").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func task(_ title: String, done: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
            Text(title).strikethrough(done).lineLimit(1)
        }
        .font(.system(size: 12))
        .opacity(done ? 0.45 : 1)
    }

    private var pomodoro: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                pill(String(localized: "Focus"), .orange.opacity(0.3))
                pill(String(localized: "Break"), .white.opacity(0.1))
                Text("25:00").font(.system(size: 22, weight: .bold, design: .rounded)).foregroundStyle(.orange)
            }
            HStack(spacing: 5) {
                ForEach(0..<25, id: \.self) { i in
                    Capsule().fill(i == 12 ? .white : .orange.opacity(0.5)).frame(width: 2, height: i == 12 ? 22 : 16)
                }
            }
            pill(String(localized: "Start"), .orange.opacity(0.3))
        }
    }

    private func pill(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 10).frame(height: 22)
            .background(color, in: Capsule())
    }

    private var timers: some View {
        HStack(spacing: 24) {
            ring(0.65, .orange, "3:00", String(localized: "Tea"))
            ring(0.3, .green, "12:40", String(localized: "Meeting"))
        }
    }

    private func ring(_ value: Double, _ color: Color, _ text: String, _ name: String) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(.white.opacity(0.12), lineWidth: 5)
                Circle().trim(from: 0, to: value).stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(text).font(.system(size: 12, weight: .bold, design: .rounded))
            }
            .frame(width: 66, height: 66)
            Text(name).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func rows(_ list: [(String, String, String)]) -> some View {
        VStack(spacing: 8) {
            ForEach(list, id: \.1) { symbol, title, detail in
                HStack(spacing: 10) {
                    Image(systemName: symbol).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).frame(height: 44)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private var mirror: some View {
        Circle().fill(.white.opacity(0.08))
            .overlay(VStack(spacing: 4) {
                Image(systemName: "web.camera").font(.system(size: 24))
                Text("Mirror").font(.system(size: 11, weight: .semibold))
            })
            .frame(width: 96, height: 96)
    }

    private var pulse: some View {
        HStack(spacing: 10) {
            gauge("cpu", "18%", .green, [6, 14, 9, 22, 12, 18, 8, 26, 15, 11])
            gauge("memorychip", "64%", .yellow, [24, 25, 24, 27, 26, 27, 28, 27, 29, 28])
        }
    }

    private func gauge(_ symbol: String, _ value: String, _ color: Color, _ bars: [CGFloat]) -> some View {
        VStack(spacing: 8) {
            HStack { Image(systemName: symbol); Spacer(); Text(value).foregroundStyle(color) }
                .font(.system(size: 13, weight: .bold))
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(bars.indices, id: \.self) { Capsule().fill(color.opacity(0.7)).frame(width: 4, height: bars[$0] * 1.6) }
            }
        }
        .padding(10)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var shortcuts: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
            ForEach([String(localized: "Focus mode"), String(localized: "capture.verb", defaultValue: "Capture"), String(localized: "Open project"), String(localized: "5 min timer")], id: \.self) { name in
                Label(name, systemImage: "bolt.fill")
                    .font(.system(size: 10, weight: .semibold)).lineLimit(1)
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
        }
    }

    private var tray: some View {
        HStack(spacing: 18) {
            file("film", String(localized: "video.mov")); file("photo", String(localized: "photo.png")); file("doc.richtext", String(localized: "note.pdf"))
        }
    }

    private func file(_ symbol: String, _ name: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 26))
            Text(name).font(.system(size: 10)).lineLimit(1)
        }
    }

    private var volume: some View {
        VStack(spacing: 8) {
            level("speaker.wave.2.fill", String(localized: "Speakers"), 0.62)
            level("music.note", String(localized: "Music"), 0.8)
            level("globe", String(localized: "Browser"), 0.4)
        }
    }

    private func level(_ symbol: String, _ name: String, _ value: Double) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 18)
            Text(name)
            Spacer()
            Text("\(Int(value * 100))%").foregroundStyle(.secondary)
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 10).frame(height: 28)
        .background(alignment: .leading) { Color.white.opacity(0.14).frame(width: (Self.size.width - 24) * value) }
        .background(.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var usage: some View {
        HStack(spacing: 16) {
            ring(0.82, .green, "82%", "5 h")
            VStack(alignment: .leading, spacing: 4) {
                Label("AI usage", systemImage: "sparkles").font(.system(size: 12, weight: .bold))
                Text("82% left").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private var weather: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Your city").font(.system(size: 11, weight: .semibold))
                    Text("21°").font(.system(size: 30, weight: .light))
                }
                Spacer()
                Image(systemName: "cloud.sun.fill").symbolRenderingMode(.multicolor).font(.system(size: 24))
            }
            HStack {
                ForEach(17...21, id: \.self) { hour in
                    VStack(spacing: 3) {
                        Text(WeatherSnapshot.hourLabel(Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: .now) ?? .now,
                                                       timeZone: .current)).foregroundStyle(.secondary)
                        Text("\(hour + 4)°")
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}
