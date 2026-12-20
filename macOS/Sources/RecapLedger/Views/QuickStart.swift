import SwiftUI

struct QuickStart: View {
  @EnvironmentObject var library: Library
  @Environment(\.dismiss) var dismiss
  @State private var step = 0
  let sections = ["Source", "Schedule", "Destinations"]
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Image(systemName: ["waveform", "clock", "arrow.up.forward.square"][step]).foregroundStyle(
          .tint
        ).font(.title)
        VStack(alignment: .leading) {
          Text("Step \(step+1) of 3").font(.caption).foregroundStyle(.secondary)
          Text(sections[step]).font(.title2.bold())
        }
        Spacer()
        Button("Close") { dismiss() }
      }.padding(20)
      Divider()
      SetupView(section: sections[step])
      Divider()
      HStack {
        if step > 0 { Button("Back") { step -= 1 } }
        Spacer()
        Button(step == 2 ? "Review Settings" : "Next") {
          if step < 2 {
            step += 1
          } else {
            library.selected = "Destinations"
            dismiss()
          }
        }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
      }.padding(16)
    }.frame(width: 640, height: 550)
  }
}
