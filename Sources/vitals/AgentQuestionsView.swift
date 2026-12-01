import SwiftUI
import VitalsCore

struct AgentQuestionsView: View {
    @ObservedObject var questions: AgentQuestionsModel
    @Binding var address: String?
    let chat: (AgentQuestion) -> Void

    private var visible: [AgentQuestion] {
        guard let address else { return questions.pending }
        return questions.pending.filter { $0.id.address == address }
    }

    var body: some View {
        VStack(alignment: .leading) {
            if let error = questions.storageError { Text(error).foregroundStyle(.red) }
            if let address {
                HStack {
                    Text("Questions from @" + address)
                    Spacer()
                    Button("Show all questions") { self.address = nil }
                }
            }
            if visible.isEmpty {
                Text(address == nil ? "No pending option questions from working agents." : "No pending option questions from this agent.").foregroundStyle(.secondary)
                Spacer()
            } else {
                List(visible) { question in
                    let ballot = questions.ballots[question.id]
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("@" + question.id.address).font(.headline)
                            let presence = questions.availability(of: question)
                            if presence != .working {
                                Text(presence == .idle ? "Asker idle" : "Asker not registered")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let header = question.header { Text(header).font(.subheadline) }
                        Text(question.prompt).textSelection(.enabled)
                        ForEach(question.options.indices, id: \.self) { index in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading) {
                                    Text("\(index + 1). \(question.options[index].label)")
                                    if let detail = question.options[index].description {
                                        Text(detail).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if let poll = ballot?.poll {
                                    Text("\(poll.count(for: index)) of \(poll.accepted.count)")
                                        .monospacedDigit()
                                        .accessibilityLabel("\(poll.count(for: index)) of \(poll.accepted.count) agents for \(question.options[index].label)")
                                }
                            }
                        }
                        if let ballot {
                            let accepted = ballot.poll.accepted.keys.sorted().map { "@" + $0 }
                            Text(accepted.isEmpty ? "No inbox has accepted this poll." : "Accepted by " + accepted.joined(separator: ", "))
                                .font(.caption)
                            ForEach(ballot.targets.filter { target in
                                guard let delivery = ballot.poll.accepted[target.name] else { return false }
                                return delivery.vote == nil && delivery.uncountedReply == nil
                            }) { target in
                                Text("Awaiting @\(target.name) · \(questions.availability(of: target).rawValue)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(ballot.poll.accepted.keys.sorted(), id: \.self) { name in
                                if let reply = ballot.poll.accepted[name]?.uncountedReply {
                                    Text("Uncounted reply from @\(name): \(reply)").textSelection(.enabled)
                                }
                            }
                            ForEach(ballot.failures.keys.sorted(), id: \.self) { name in
                                Text("@\(name): \(ballot.failures[name] ?? "")").foregroundStyle(.secondary)
                            }
                        }
                        HStack {
                            Button(ballot == nil ? "Poll other agents" : "Retry remaining agents") { questions.poll(question) }
                                .disabled(questions.sending != nil || questions.remaining(for: question).isEmpty)
                            Button("Chat about this") { chat(question) }
                        }
                    }.padding(.vertical, 6)
                }
            }
        }
    }
}
