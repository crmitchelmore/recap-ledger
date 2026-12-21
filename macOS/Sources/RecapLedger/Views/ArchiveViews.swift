import SwiftUI

struct CaptureList: View {
  @EnvironmentObject var store: Library

  var body: some View {
    let rows = store.filtered
    let groups = Dictionary(grouping: rows, by: \.day)
    let sortedDays =
      store.sortOrder == .oldest ? groups.keys.sorted(by: <) : groups.keys.sorted(by: >)
    let months = Set(store.snapshot.rows.map(\.month)).sorted(by: >)

    VStack(spacing: 0) {
      // Search, month, and sort bar
      HStack(spacing: 10) {
        HStack(spacing: 7) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Search titles, notes, dates, and topics", text: $store.query)
            .textFieldStyle(.plain)
          if !store.query.isEmpty {
            Button("Clear", systemImage: "xmark.circle.fill") { store.query = "" }
              .labelStyle(.iconOnly)
              .buttonStyle(.plain)
              .foregroundStyle(.secondary)
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minWidth: 160, maxWidth: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(
          RoundedRectangle(cornerRadius: 7)
            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .layoutPriority(0)

        Menu {
          Button {
            store.selectedMonth = ""
          } label: {
            if store.selectedMonth.isEmpty {
              Label("All months", systemImage: "checkmark")
            } else {
              Text("All months")
            }
          }
          if !months.isEmpty {
            Divider()
            ForEach(months, id: \.self) { m in
              Button {
                store.selectedMonth = m
              } label: {
                if store.selectedMonth == m {
                  Label(RecapFormat.monthLabel(m), systemImage: "checkmark")
                } else {
                  Text(RecapFormat.monthLabel(m))
                }
              }
            }
          }
        } label: {
          Label(
            store.selectedMonth.isEmpty
              ? "All months" : RecapFormat.monthLabel(store.selectedMonth),
            systemImage: "calendar"
          )
        }
        .menuStyle(.button)
        .fixedSize()
        .layoutPriority(1)
        .help("Filter recaps by month")

        Menu {
          ForEach(LibrarySort.allCases) { order in
            Button {
              store.sortOrder = order
            } label: {
              if store.sortOrder == order {
                Label(order.rawValue, systemImage: "checkmark")
              } else {
                Text(order.rawValue)
              }
            }
          }
        } label: {
          Label(store.sortOrder.rawValue, systemImage: "arrow.up.arrow.down")
        }
        .menuStyle(.button)
        .fixedSize()
        .layoutPriority(1)
        .help("Sort recaps")
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)

      // Topic filter strip
      if !store.allTopics.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 7) {
            TopicPill(
              title: "All",
              count: store.snapshot.rows.count,
              active: store.selectedTopic == nil
            ) {
              store.selectedTopic = nil
            }
            ForEach(store.allTopics.prefix(12), id: \.name) { topic in
              TopicPill(
                title: topic.name,
                count: topic.count,
                active: store.selectedTopic?.caseInsensitiveCompare(topic.name) == .orderedSame
              ) {
                store.selectedTopic =
                  store.selectedTopic?.caseInsensitiveCompare(topic.name) == .orderedSame
                  ? nil : topic.name
              }
            }
          }
          .padding(.horizontal, 16)
          .padding(.bottom, 10)
        }
      }

      Divider()

      if store.snapshot.rows.isEmpty {
        EmptyLibraryOnboarding()
      } else if rows.isEmpty {
        ContentUnavailableView {
          Label("No matching recaps", systemImage: "magnifyingglass")
        } description: {
          Text("Try a different search term, month, or topic filter.")
        } actions: {
          Button("Clear All Filters") { store.clearFilters() }
            .buttonStyle(.borderedProminent)
        }
      } else {
        HSplitView {
          // Left master list
          List {
            if store.sortOrder == .longest {
              ForEach(rows) { item in
                recapRow(item, showDay: true)
              }
            } else {
              ForEach(sortedDays, id: \.self) { day in
                Section {
                  ForEach(groups[day] ?? []) { item in
                    recapRow(item, showDay: false)
                  }
                } header: {
                  Text(RecapFormat.dayLabel(day))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                }
              }
            }
          }
          .listStyle(.inset)
          .frame(minWidth: 310, idealWidth: 380, maxWidth: 480)

          // Right reading & action pane
          if let current = store.activeCapture {
            CaptureReader(item: current) { nextItem in
              store.selectedCaptureID = nextItem.id
            } onTopicTap: { topic in
              store.filterByTopic(topic)
            }
            .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
          } else {
            ContentUnavailableView(
              "Select a recap",
              systemImage: "doc.text",
              description: Text("Choose a recap on the left to read its full notes, follow-ups, and related topics.")
            )
            .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      }
    }
  }

  private func recapRow(_ item: Capture, showDay: Bool) -> some View {
    let isSelected = store.activeCapture?.id == item.id
    return Button {
      store.selectedCaptureID = item.id
    } label: {
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 3) {
          Text(showDay ? RecapFormat.shortDayLabel(item.day) : item.time)
            .font(.callout.weight(.medium))
            .monospacedDigit()
          Text("\(item.minutes) min")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(width: showDay ? 80 : 48, alignment: .leading)

        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 6) {
            Text(item.title)
              .font(.headline)
              .lineLimit(1)
            Spacer(minLength: 4)
            if !item.followUps.isEmpty {
              Label("\(item.followUps.count)", systemImage: "checklist")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.06))
                .clipShape(Capsule())
            }
          }
          Text(item.summary)
            .font(.callout)
            .lineLimit(2)
            .foregroundStyle(.secondary)
          if !item.tags.isEmpty {
            HStack(spacing: 5) {
              ForEach(item.tags.prefix(3), id: \.self) { tag in
                Text(tag)
                  .font(.caption2.weight(.medium))
                  .foregroundStyle(Color.accentColor)
                  .padding(.horizontal, 6)
                  .padding(.vertical, 2)
                  .background(Color.accentColor.opacity(0.10))
                  .clipShape(Capsule())
              }
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 8)
      .padding(.vertical, 7)
      .background(
        RoundedRectangle(cornerRadius: 8)
          .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
  }
}

private struct TopicPill: View {
  let title: String
  let count: Int?
  let active: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Text(title)
        if let count {
          Text("\(count)")
            .foregroundStyle(active ? Color.white.opacity(0.85) : Color.secondary)
        }
      }
      .font(.caption.weight(active ? .semibold : .medium))
      .padding(.horizontal, 10)
      .padding(.vertical, 4)
      .background(active ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
      .foregroundStyle(active ? Color.white : Color.primary)
      .clipShape(Capsule())
      .overlay(
        Capsule()
          .stroke(active ? Color.clear : Color.primary.opacity(0.10), lineWidth: 1)
      )
    }
    .buttonStyle(.plain)
  }
}

private struct EmptyLibraryOnboarding: View {
  @EnvironmentObject var store: Library

  var body: some View {
    ScrollView {
      VStack(spacing: 24) {
        VStack(spacing: 8) {
          Image(systemName: "waveform.circle")
            .font(.system(size: 46))
            .foregroundStyle(Color.accentColor)
          Text("Welcome to Recap Ledger")
            .font(.title.bold())
          Text("Archive your local Siri Recaps privately, organise them by topic and follow-up, and export automatically.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 460)
        }

        HStack(spacing: 14) {
          onboardingStep(
            number: "1", icon: "waveform", title: "Ingestion",
            detail: "Connect this Mac’s Siri store, verify access, and set an automatic schedule."
          ) { store.selected = .source }
          onboardingStep(
            number: "2", icon: "books.vertical", title: "Organise",
            detail: "Search recaps, filter by topic, browse weekly digests, and spot follow-ups."
          ) { store.selected = .maintenance }
          onboardingStep(
            number: "3", icon: "arrow.up.forward.square", title: "Export",
            detail: "Auto-export to Obsidian, HTML, CSV, Calendar, JSON, or Notion on every run."
          ) { store.selected = .destinations }
        }
        .frame(maxWidth: 680)

        HStack(spacing: 12) {
          Button("Start Guided Setup") { store.showQuickStart = true }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
          Button("Explore Sample Data") {
            store.demo = true
            store.run()
          }
          .controlSize(.large)
        }
      }
      .padding(36)
      .frame(maxWidth: .infinity)
    }
  }

  private func onboardingStep(
    number: String, icon: String, title: String, detail: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Image(systemName: icon)
            .font(.title3)
            .foregroundStyle(Color.accentColor)
          Spacer()
          Text("Step \(number)")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
        }
        Text(title).font(.headline)
        Text(detail)
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.leading)
      }
      .padding(14)
      .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
      .background(Color(nsColor: .controlBackgroundColor))
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(Color.primary.opacity(0.08), lineWidth: 1)
      )
    }
    .buttonStyle(.plain)
  }
}

struct CaptureReader: View {
  @EnvironmentObject var store: Library
  let item: Capture
  let onSelectRelated: (Capture) -> Void
  let onTopicTap: (String) -> Void
  @State private var copiedKind: String? = nil

  var related: [Capture] {
    let tags = Set(item.tags.map { $0.lowercased() })
    guard !tags.isEmpty else { return [] }
    return store.snapshot.rows.filter {
      $0.id != item.id && !tags.isDisjoint(with: $0.tags.map { $0.lowercased() })
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        // Header & quick copy actions
        VStack(alignment: .leading, spacing: 10) {
          Text("\(RecapFormat.dayLabel(item.day))  ·  \(item.time)  ·  \(item.minutes) min")
            .font(.callout)
            .foregroundStyle(.secondary)

          Text(item.title)
            .font(.title.bold())
            .textSelection(.enabled)

          if !item.tags.isEmpty {
            HStack(spacing: 6) {
              ForEach(item.tags, id: \.self) { tag in
                Button {
                  onTopicTap(tag)
                } label: {
                  Label(tag, systemImage: "tag")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.11))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Filter Library by “\(tag)”")
              }
            }
          }

          HStack(spacing: 8) {
            Button {
              copy(item.plainSummary, kind: "summary")
            } label: {
              Label(
                copiedKind == "summary" ? "Copied" : "Copy Summary",
                systemImage: copiedKind == "summary" ? "checkmark" : "doc.on.doc")
            }
            .controlSize(.small)
            .fixedSize()

            Button {
              copy(item.markdownDocument, kind: "markdown")
            } label: {
              Label(
                copiedKind == "markdown" ? "Copied" : "Copy Markdown",
                systemImage: copiedKind == "markdown" ? "checkmark" : "square.and.arrow.up")
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .fixedSize()
          }
        }

        // Summary card
        VStack(alignment: .leading, spacing: 8) {
          Text("Summary")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
          Text(item.summary)
            .font(.body)
            .lineSpacing(4)
            .textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))

        // Structured keypoint sections (full Siri Recaps export) + any extra flat points
        if !item.sections.isEmpty {
          VStack(alignment: .leading, spacing: 14) {
            ForEach(item.sections) { sec in
              VStack(alignment: .leading, spacing: 8) {
                Text(sec.title)
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(.secondary)
                ForEach(sec.points.indices, id: \.self) { i in
                  HStack(alignment: .top, spacing: 8) {
                    Circle()
                      .fill(Color.accentColor)
                      .frame(width: 5, height: 5)
                      .padding(.top, 6)
                    Text(sec.points[i])
                      .font(.body)
                      .textSelection(.enabled)
                  }
                }
              }
            }
          }
        }

        let extraPoints = item.ungroupedPoints
        if !extraPoints.isEmpty {
          VStack(alignment: .leading, spacing: 10) {
            Text(item.sections.isEmpty ? "Key Points" : "Additional Points")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.secondary)
            ForEach(extraPoints.indices, id: \.self) { i in
              HStack(alignment: .top, spacing: 8) {
                Circle()
                  .fill(Color.accentColor)
                  .frame(width: 5, height: 5)
                  .padding(.top, 6)
                Text(extraPoints[i])
                  .font(.body)
                  .textSelection(.enabled)
              }
            }
          }
        }

        // Follow-ups detected in this recap
        if !item.followUps.isEmpty {
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Text("Possible Follow-ups")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
              Spacer()
              Button {
                copy(
                  RecapFormat.checklistMarkdown(entries: [(item, item.followUps)]),
                  kind: "checklist")
              } label: {
                Label(
                  copiedKind == "checklist" ? "Copied" : "Copy Checklist",
                  systemImage: copiedKind == "checklist" ? "checkmark" : "checklist")
                  .font(.caption)
              }
              .buttonStyle(.link)
            }
            ForEach(item.followUps) { entry in
              HStack(alignment: .top, spacing: 10) {
                FollowUpBadge(kind: entry.kind)
                Text(entry.text)
                  .font(.callout)
                  .textSelection(.enabled)
              }
            }
          }
          .padding(14)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color(nsColor: .controlBackgroundColor))
          .clipShape(RoundedRectangle(cornerRadius: 10))
        }

        // Related recaps
        if !related.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text("Related by Topic")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.secondary)
            ForEach(related.prefix(6)) { rel in
              Button {
                onSelectRelated(rel)
              } label: {
                HStack {
                  Text(RecapFormat.shortDayLabel(rel.day))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .leading)
                  Text(rel.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                  Spacer()
                  Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
      .padding(22)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func copy(_ text: String, kind: String) {
    RecapFormat.copy(text)
    copiedKind = kind
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
      if copiedKind == kind { copiedKind = nil }
    }
  }
}

struct CaptureDetail: View {
  @EnvironmentObject var store: Library
  @Environment(\.dismiss) var dismiss
  let item: Capture

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("Open in Library") {
          store.openInLibrary(item)
          dismiss()
        }
        Spacer()
        Button("Done") { dismiss() }
          .keyboardShortcut(.defaultAction)
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 12)
      Divider()
      CaptureReader(item: item) { nextItem in
        store.show(nextItem)
      } onTopicTap: { topic in
        store.filterByTopic(topic)
        dismiss()
      }
    }
    .frame(width: 660, height: 520)
  }
}

struct FollowUpBadge: View {
  let kind: FollowUpKind

  var color: Color {
    switch kind {
    case .decision: return .purple
    case .commitment: return .blue
    case .reminder: return .orange
    case .task: return .green
    }
  }

  var body: some View {
    Label(kind.rawValue, systemImage: kind.icon)
      .font(.caption.weight(.semibold))
      .foregroundStyle(color)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(color.opacity(0.12))
      .clipShape(Capsule())
  }
}

struct DigestView: View {
  @EnvironmentObject var store: Library
  @State private var weekly = true
  @State private var at = ""
  @State private var copied = false

  var body: some View {
    let groups = Dictionary(grouping: store.snapshot.rows) { r in
      weekly ? RecapFormat.weekStart(r.day) : r.month
    }
    let keys = groups.keys.sorted(by: >)
    let key = keys.contains(at) ? at : keys.first ?? ""
    let items = groups[key] ?? []
    let tags = Dictionary(grouping: items.flatMap(\.tags), by: { $0 }).sorted {
      $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
    }.map { ($0.key, $0.value.count) }
    let periodLabel =
      key.isEmpty ? "No data" : (weekly ? RecapFormat.weekRangeLabel(key) : RecapFormat.monthLabel(key))
    let totalMinutes = items.reduce(0) { $0 + $1.minutes }
    let activeDays = Set(items.map(\.day)).count
    let followUpCount = items.reduce(0) { $0 + $1.followUps.count }

    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Picker("Period", selection: $weekly) {
          Text("Weekly").tag(true)
          Text("Monthly").tag(false)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 175)

        if !keys.isEmpty {
          Menu {
            ForEach(keys, id: \.self) { k in
              Button {
                at = k
              } label: {
                let label = weekly ? RecapFormat.weekRangeLabel(k) : RecapFormat.monthLabel(k)
                if k == key {
                  Label(label, systemImage: "checkmark")
                } else {
                  Text(label)
                }
              }
            }
          } label: {
            Label(periodLabel, systemImage: "calendar")
          }
          .menuStyle(.button)
          .fixedSize()
        }

        Spacer()

        Button {
          RecapFormat.copy(
            RecapFormat.digestMarkdown(title: periodLabel, items: items, topTags: tags))
          copied = true
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
        } label: {
          Label(copied ? "Copied Digest" : "Copy Digest", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .disabled(items.isEmpty)
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 12)

      Divider()

      if items.isEmpty {
        ContentUnavailableView(
          "No recaps for this period",
          systemImage: "calendar",
          description: Text("Collect recaps first, then come back here for weekly and monthly digests.")
        )
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            // Metric cards
            HStack(spacing: 12) {
              metricCard("Recaps", value: "\(items.count)", icon: "waveform")
              metricCard("Recorded", value: "\(totalMinutes) min", icon: "clock")
              metricCard("Active Days", value: "\(activeDays)", icon: "calendar")
              metricCard("Follow-ups", value: "\(followUpCount)", icon: "checklist")
            }

            // Interactive top topics
            if !tags.isEmpty {
              VStack(alignment: .leading, spacing: 8) {
                Text("Top Topics — click any topic to filter Library")
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                  HStack(spacing: 8) {
                    ForEach(tags.prefix(10), id: \.0) { tag, count in
                      TopicPill(title: tag, count: count, active: false) {
                        store.filterByTopic(tag)
                      }
                    }
                  }
                }
              }
            }

            // Daily highlights
            VStack(alignment: .leading, spacing: 10) {
              Text("Highlights · \(periodLabel)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
              VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                  Button {
                    store.openInLibrary(item)
                  } label: {
                    HStack(alignment: .top, spacing: 14) {
                      VStack(alignment: .leading, spacing: 2) {
                        Text(RecapFormat.shortDayLabel(item.day))
                          .font(.callout.weight(.medium))
                          .monospacedDigit()
                        Text("\(item.minutes) min")
                          .font(.caption)
                          .foregroundStyle(.secondary)
                      }
                      .frame(width: 82, alignment: .leading)

                      VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.headline)
                        Text(item.summary)
                          .font(.callout)
                          .lineLimit(2)
                          .foregroundStyle(.secondary)
                      }
                      Spacer()
                      Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  if idx < items.count - 1 { Divider().padding(.leading, 14) }
                }
              }
              .background(Color(nsColor: .controlBackgroundColor))
              .clipShape(RoundedRectangle(cornerRadius: 10))
              .overlay(
                RoundedRectangle(cornerRadius: 10)
                  .stroke(Color.primary.opacity(0.08), lineWidth: 1)
              )
            }
          }
          .padding(18)
        }
      }
    }
  }

  private func metricCard(_ title: String, value: String, icon: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(title, systemImage: icon)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(value)
        .font(.title2.bold())
        .monospacedDigit()
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 10))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
    )
  }
}

struct ReviewView: View {
  @EnvironmentObject var store: Library
  @State private var selectedKind: FollowUpKind? = nil
  @State private var copiedAll = false
  @State private var copiedID: String? = nil

  var body: some View {
    let entries: [(Capture, [FollowUpItem])] = store.snapshot.rows.compactMap { row in
      let matched = row.followUps.filter { selectedKind == nil || $0.kind == selectedKind }
      return matched.isEmpty ? nil : (row, matched)
    }
    let allItems = store.snapshot.rows.flatMap(\.followUps)
    let countByKind: [FollowUpKind: Int] = Dictionary(grouping: allItems, by: \.kind).mapValues(\.count)

    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text("Detected locally from recap phrasing — review the original recap before acting.")
              .font(.callout)
              .foregroundStyle(.secondary)
          }
          Spacer()
          Button {
            RecapFormat.copy(RecapFormat.checklistMarkdown(entries: entries))
            copiedAll = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copiedAll = false }
          } label: {
            Label(
              copiedAll ? "Copied Checklist" : "Copy as Checklist",
              systemImage: copiedAll ? "checkmark" : "doc.on.doc")
          }
          .disabled(entries.isEmpty)
        }

        HStack(spacing: 8) {
          TopicPill(title: "All", count: allItems.count, active: selectedKind == nil) {
            selectedKind = nil
          }
          ForEach(FollowUpKind.allCases) { kind in
            TopicPill(
              title: kind.rawValue + "s",
              count: countByKind[kind] ?? 0,
              active: selectedKind == kind
            ) {
              selectedKind = selectedKind == kind ? nil : kind
            }
          }
          Spacer()
        }
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 12)

      Divider()

      if entries.isEmpty {
        ContentUnavailableView(
          "No follow-ups in this category",
          systemImage: "checkmark.circle",
          description: Text("Recap Ledger highlights decisions, commitments, reminders, and tasks without sending data to any cloud model.")
        )
      } else {
        ScrollView {
          VStack(spacing: 12) {
            ForEach(entries, id: \.0.id) { capture, items in
              VStack(alignment: .leading, spacing: 10) {
                HStack {
                  Button {
                    store.openInLibrary(capture)
                  } label: {
                    HStack(spacing: 8) {
                      Text(RecapFormat.shortDayLabel(capture.day))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                      Text(capture.title)
                        .font(.headline)
                    }
                  }
                  .buttonStyle(.link)
                  Spacer()
                  Button("Open Recap") {
                    store.openInLibrary(capture)
                  }
                  .font(.caption)
                  .buttonStyle(.borderless)
                  .foregroundStyle(.secondary)
                }

                Divider()

                ForEach(items) { item in
                  HStack(alignment: .top, spacing: 10) {
                    FollowUpBadge(kind: item.kind)
                      .frame(width: 118, alignment: .leading)
                    Text(item.text)
                      .font(.body)
                      .textSelection(.enabled)
                      .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                      RecapFormat.copy("- [ ] \(item.text) (\(capture.title), \(capture.day))")
                      copiedID = item.id
                      DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        if copiedID == item.id { copiedID = nil }
                      }
                    } label: {
                      Image(systemName: copiedID == item.id ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Copy follow-up as Markdown task")
                  }
                }
              }
              .padding(14)
              .background(Color(nsColor: .controlBackgroundColor))
              .clipShape(RoundedRectangle(cornerRadius: 10))
              .overlay(
                RoundedRectangle(cornerRadius: 10)
                  .stroke(Color.primary.opacity(0.08), lineWidth: 1)
              )
            }
          }
          .padding(18)
        }
      }
    }
  }
}
