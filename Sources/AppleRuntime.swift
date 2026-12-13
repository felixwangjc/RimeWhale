import Foundation
import FoundationModels

// Loaded by the Objective-C host only on systems with Foundation Models.
@objc(RWAppleRuntime)
final class AppleRuntime: NSObject {
    private var job: Task<Void, Never>?

    @objc static func availabilityIssue() -> String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return "设备不支持"
        case .unavailable(.appleIntelligenceNotEnabled): return "Apple Intelligence 未开启"
        case .unavailable(.modelNotReady): return "系统模型未就绪"
        case .unavailable: return "系统模型暂不可用"
        }
    }

    @objc func cancel() { job?.cancel(); job = nil }

    @objc(respondTo:instructions:choices:completion:)
    func respond(to prompt: String, instructions: String, choices: [String],
                 completion: @escaping (String?) -> Void) {
        cancel()
        job = Task {
            let answer: String?
            do {
                let session = LanguageModelSession(instructions: instructions)
                let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: choices.isEmpty ? 192 : 48)
                if choices.isEmpty {
                    answer = try await session.respond(to: prompt, options: options).content
                } else {
                    let schema = GenerationSchema(type: String.self, description: "A candidate from the supplied list", properties: [
                        .init(name: "word", type: String.self, guides: [.anyOf(choices)])
                    ])
                    let result = try await session.respond(to: prompt, schema: schema, options: options)
                    answer = try result.content.value(String.self, forProperty: "word")
                }
            } catch { answer = nil }
            guard !Task.isCancelled else { return }
            await MainActor.run { completion(answer) }
        }
    }
}
