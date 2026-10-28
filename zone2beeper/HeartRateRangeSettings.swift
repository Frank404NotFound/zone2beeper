import SwiftUI

struct HeartRateRangeSettings: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("targetLowBPM") private var targetLowBPM = 120
    @AppStorage("targetHighBPM") private var targetHighBPM = 140

    @State private var lowInput = ""
    @State private var highInput = ""

    private var validRange: (low: Int, high: Int)? {
        guard let low = Int(lowInput), let high = Int(highInput),
              (30...250).contains(low), (30...250).contains(high), low < high else {
            return nil
        }
        return (low, high)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("Lower limit")
                        TextField("BPM", text: $lowInput)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Lower limit in BPM")
                    }
                    HStack {
                        Text("Upper limit")
                        TextField("BPM", text: $highInput)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Upper limit in BPM")
                    }
                } header: {
                    Text("Target heart rate")
                } footer: {
                    Text("Enter your personal target range in beats per minute. Use whole numbers from 30 to 250; the lower limit must be less than the upper limit.")
                }
            }
            .navigationTitle("Target Range")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let range = validRange else { return }
                        targetLowBPM = range.low
                        targetHighBPM = range.high
                        dismiss()
                    }
                    .disabled(validRange == nil)
                }
            }
            .onAppear {
                lowInput = String(targetLowBPM)
                highInput = String(targetHighBPM)
            }
        }
    }
}
