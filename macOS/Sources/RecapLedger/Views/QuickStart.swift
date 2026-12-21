import SwiftUI

struct QuickStart: View {
  @EnvironmentObject var library: Library
  @Environment(\.dismiss) var dismiss
  @State private var step = 0

  private let steps: [(section: NavSection, short: String, detail: String)] = [
    (
      .source, "Ingestion",
      "Connect your Mac’s local Siri Recaps store and set your privacy preferences."
    ),
    (
      .schedule, "Auto-Collect",
      "Decide whether Recap Ledger collects on a schedule or only when you run it manually."
    ),
    (
      .destinations, "Exports & Sync",
      "Optionally enable local file formats or Notion to export automatically after collection."
    ),
  ]

  var body: some View {
    let current = steps[step]
    VStack(spacing: 0) {
      // Visual 3-step pipeline header
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          HStack(spacing: 10) {
            Image(systemName: current.section.icon)
              .font(.title2)
              .foregroundStyle(Color.accentColor)
              .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
              Text("Step \(step + 1) of \(steps.count) · \(current.short)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
              Text(current.section.title)
                .font(.title2.bold())
            }
          }
          Spacer()
          Button("Close") { dismiss() }
        }

        Text(current.detail)
          .font(.callout)
          .foregroundStyle(.secondary)

        HStack(spacing: 8) {
          ForEach(steps.indices, id: \.self) { i in
            Button {
              step = i
            } label: {
              HStack(spacing: 6) {
                Image(
                  systemName: i < step
                    ? "checkmark.circle.fill"
                    : (i == step ? "\(i + 1).circle.fill" : "\(i + 1).circle")
                )
                .foregroundStyle(i <= step ? Color.accentColor : Color.secondary)
                Text(steps[i].short)
                  .font(.caption.weight(i == step ? .semibold : .regular))
                  .foregroundStyle(i == step ? Color.primary : Color.secondary)
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 5)
              .background(
                i == step
                  ? Color.accentColor.opacity(0.12)
                  : Color(nsColor: .controlBackgroundColor)
              )
              .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            if i < steps.count - 1 {
              Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
          }
          Spacer()
        }
      }
      .padding(20)

      Divider()

      SetupView(section: current.section)

      Divider()

      HStack(spacing: 10) {
        if step > 0 {
          Button("Back") { step -= 1 }
        }
        Spacer()
        if step < steps.count - 1 {
          Button("Next: \(steps[step + 1].short)") {
            step += 1
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
        } else {
          if !library.demo {
            Button("Save Only") {
              if library.dirty { library.run("save") }
              library.selected = .library
              dismiss()
            }
            Button("Save & Collect Now") {
              library.selected = .library
              library.saveAndCollect()
              dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
          } else {
            Button("Done") {
              library.selected = .library
              dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
          }
        }
      }
      .padding(16)
    }
    .frame(width: 680, height: 610)
  }
}
