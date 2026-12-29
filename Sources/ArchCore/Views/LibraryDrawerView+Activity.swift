import AppKit
import SwiftUI

extension LibraryDrawerView {
    // MARK: - Activity Panel (Behavior Log Viewer)

    private static let activityISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let activityDayStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func reloadActivity(selectLatestDay: Bool = false) {
        activityDayStamps = BehaviorLogReader.availableDayStamps(in: store.behaviorLogDirectory)
        let selectionIsValid = selectedActivityDay.map { activityDayStamps.contains($0) } ?? false
        if selectLatestDay || !selectionIsValid {
            selectedActivityDay = activityDayStamps.first
        }
        if let day = selectedActivityDay {
            activityEvents = BehaviorLogReader.events(in: store.behaviorLogDirectory, dayStamp: day)
        } else {
            activityEvents = []
        }
    }

    private func activityDayLabel(_ dayStamp: String) -> String {
        let today = Self.activityDayStampFormatter.string(from: Date())
        let yesterday = Self.activityDayStampFormatter.string(from: Date().addingTimeInterval(-86_400))
        if dayStamp == today { return "\(dayStamp)（今日）" }
        if dayStamp == yesterday { return "\(dayStamp)（昨日）" }
        return dayStamp
    }

    internal var activityLibraryPanel: some View {
        let rows = diagnosticsOnly ? activityEvents.filter {
            ["resourceResponse", "resourceBlocked", "responseTiming", "pageClientError", "tabLoadFailed",
             "tabLoadTiming", "webProcessTerminated"].contains($0.kind) || $0.kind.hasPrefix("spi")
        } : activityEvents
        return VStack(spacing: 0) {
            // Top bar: day picker + refresh
            HStack(spacing: 8) {
                Menu {
                    ForEach(activityDayStamps, id: \.self) { day in
                        Button {
                            selectedActivityDay = day
                        } label: {
                            Label(activityDayLabel(day), systemImage: selectedActivityDay == day ? "checkmark" : "")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar")
                            .font(.system(size: 12))
                        Text(selectedActivityDay.map(activityDayLabel) ?? "日付")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(activityDayStamps.isEmpty)

                Spacer()

                Button {
                    diagnosticsOnly.toggle()
                } label: {
                    Text("通信のみ")
                        .font(.system(size: 11.5, weight: diagnosticsOnly ? .semibold : .medium))
                        .foregroundStyle(diagnosticsOnly ? Color.white : Color.white.opacity(0.78))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(
                            diagnosticsOnly ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                }
                .buttonStyle(.plain)

                if store.responseTimingID != nil {
                    Button {
                        store.stopResponseTiming()
                        reloadActivity()
                    } label: {
                        Label("計測を停止", systemImage: "stop.circle")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(Color.red.opacity(0.78), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("実行中の通信計測を停止します。一時無効にしたフィルターも自動で元に戻ります。")
                } else if store.canStartResponseTiming {
                    Menu {
                        Button("フィルター有効で計測（通常設定）") {
                            store.startResponseTiming(bypassFilterForTab: false)
                            closeDrawer()
                        }
                        Button("フィルター一時無効で比較計測（再読み込み）") {
                            store.startResponseTiming(bypassFilterForTab: true)
                            store.reloadActiveTab()
                            closeDrawer()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "stopwatch")
                                .font(.system(size: 11.5))
                            Text("通信を計測")
                                .font(.system(size: 11.5, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .opacity(0.75)
                        }
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("このタブの通信を最長2分計測します。フィルター一時無効での比較計測にも対応します。本文は記録しません。")
                }

                if !rows.isEmpty {
                    Text("\(rows.count) 件")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.5))
                }

                Button {
                    reloadActivity()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .help("再読み込み")
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 12)

            if activityDayStamps.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                    Text("アクティビティはまだありません")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                    Text("設定の Power タブで行動ログが有効な間、タブやアプリの行動がここに記録されます。")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.4))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if rows.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                    Text(diagnosticsOnly ? "この日の通信記録はありません" : "この日の記録はありません")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, event in
                            activityEventRow(event)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 14)
                }
            }
        }
        .onAppear {
            reloadActivity(selectLatestDay: true)
        }
        .onChange(of: selectedActivityDay) { _, _ in
            reloadActivity()
        }
    }

    private func activityEventRow(_ event: BehaviorLogEvent) -> some View {
        let timeText: String = {
            guard let date = Self.activityISOFormatter.date(from: event.ts) else { return event.ts }
            return date.formatted(.dateTime.hour().minute().second())
        }()
        let summary = [event.title, event.url, event.detail]
            .compactMap { $0 }
            .first { !$0.isEmpty } ?? ""
        let subline = [event.url, event.detail]
            .compactMap { $0 }
            .first { !$0.isEmpty && $0 != summary }

        return HStack(alignment: .top, spacing: 10) {
            Text(timeText)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 62, alignment: .leading)
                .padding(.top, 1)

            Text(event.kind)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(red: 0.56, green: 0.72, blue: 1.0))
                .frame(width: 168, alignment: .leading)
                .lineLimit(1)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                if !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if let subline {
                    Text(subline)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

}
