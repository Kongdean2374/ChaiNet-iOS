import SwiftUI

enum ChartPalette {
    static func color(for name: String) -> Color {
        switch name {
        case "green": return .green
        case "orange": return .orange
        case "purple": return .purple
        default: return .blue
        }
    }
}

struct ContentView: View {
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        NavigationStack {
            HomeView()
        }
        .preferredColorScheme(
            appearance == "light" ? .light : appearance == "dark" ? .dark : nil
        )
    }
}

struct HomeView: View {
    @StateObject private var engine = MeasurementEngine()
    @State private var history: [TestReport] = []
    @State private var showSettings = false
    @State private var showRunner = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Image(systemName: "speedometer")
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text("一鍵完整量測")
                            .font(.headline)
                        Text("v2")
                            .font(.caption.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text("閒置延遲 10 秒 → 單流下載 10 秒 → 單流上傳 10 秒\n→ 下載飽和 60 秒 → 上傳飽和 60 秒\n全程自動，無需任何設定")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 24)

                Button {
                    engine.start()
                    showRunner = true
                } label: {
                    Text("開始測試")
                        .font(.title2.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                }
                .buttonStyle(.borderedProminent)
                .disabled(engine.isRunning)

                Text("預估流量：以 1 Gbps 滿速換算，全套約 10–25 GB（視實際速率而定，速率越高流量越大），總時長約 2 分 30 秒")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if let last = history.first {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("上次測試")
                            .font(.subheadline.bold())
                        NavigationLink {
                            ReportView(report: last)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(last.startTime, format: .dateTime.year().month().day().hour().minute())
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                HStack(spacing: 16) {
                                    Label(String(format: "下載 %.0f Mbps", last.download.median), systemImage: "arrow.down.circle")
                                    Label(String(format: "上傳 %.0f Mbps", last.upload.median), systemImage: "arrow.up.circle")
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                if !last.completed {
                                    Text("未完成（中途取消）")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding()
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }

                NavigationLink {
                    HistoryView()
                } label: {
                    HStack {
                        Image(systemName: "clock.arrow.circlepath")
                        Text("歷史紀錄")
                        Spacer()
                        Text("\(history.count) 次")
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
            .padding()
        }
        .navigationTitle("ChaiNet")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("顯示設定")
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .fullScreenCover(isPresented: $showRunner) {
            if let report = engine.report {
                ReportView(report: report, onDone: {
                    engine.reset()
                    showRunner = false
                })
            } else {
                RunningView(engine: engine)
            }
        }
        .onAppear {
            history = HistoryStore.loadAll()
        }
        .onChange(of: showRunner) { _, presented in
            if !presented { history = HistoryStore.loadAll() }
        }
    }
}

/// 設定頁：依規格僅允許「顯示樣式」，不含任何量測參數。
struct SettingsView: View {
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("chartColor") private var chartColor = "blue"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("外觀") {
                    Picker("主題", selection: $appearance) {
                        Text("跟隨系統").tag("system")
                        Text("淺色").tag("light")
                        Text("深色").tag("dark")
                    }
                }
                Section("圖表") {
                    Picker("圖表顏色", selection: $chartColor) {
                        Text("藍").tag("blue")
                        Text("綠").tag("green")
                        Text("橘").tag("orange")
                        Text("紫").tag("purple")
                    }
                }
                Section {
                    Text("依規格，本 App 不提供任何量測參數調整；連線數、時長與伺服器皆由程式自動決定。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("顯示設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
