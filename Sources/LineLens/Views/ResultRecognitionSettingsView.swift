import SwiftUI

struct ResultRecognitionSettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("텍스트 읽기").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 7, verticalSpacing: 8) {
                GridRow {
                    Text("읽기 방식").gridColumnAlignment(.trailing)
                    ResultOptionPicker(label: "읽기 방식",
                        selection: Binding(get: { model.resultOptions.recognitionSource }, set: model.setResultRecognitionSource),
                        title: \.title)
                        .disabled(model.usesWindowScreenRegion)
                        .help("설정 기본값: \(model.settings.recognitionSource.title)\n앱 텍스트를 읽을 수 없거나 화면·창 영역을 캡처할 때는 OCR을 사용합니다.")
                }
                GridRow {
                    Text("화면 위 번역").fixedSize()
                    ResultOptionPicker(label: "화면 위 번역",
                        selection: Binding(get: { model.resultOptions.overlayStyle }, set: model.setResultOverlayStyle),
                        title: \.title)
                        .help("설정 기본값: \(model.settings.overlayStyle.title)")
                }
                GridRow {
                    Text("번역 색상")
                    ResultOptionPicker(label: "번역 색상",
                        selection: Binding(get: { model.resultOptions.overlayTextColor }, set: model.setResultOverlayTextColor),
                        title: \.title)
                        .help("설정 기본값: \(model.settings.overlayTextColor.title)\n자동은 원문 글자색에 맞춰 배경을 조정합니다. 고대비는 검은색과 흰색만 사용합니다.")
                }
            }
            Text("여기서 바꾼 값은 현재 인식에만 적용됩니다. 인식을 해제하면 설정 기본값으로 돌아갑니다.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("완료") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}
