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
            Toggle("Automatic Sol advice for idle voters", isOn: Binding(
                get: { questions.automaticAdvice }, set: { questions.setAutomaticAdvice($0) }
            ))
            .help("Sends the matching JSONL question and options through your ChatGPT login to Sol 6.2 High / Ultrafast, once per idle, unanswered voter.")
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
                            ForEach((ballot.advice ?? [:]).keys.sorted(), id: \.self) { name in
                                if let entry = ballot.advice?[name] {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Independent Sol 6.2 advice for @\(name)").font(.subheadline.bold())
                                        if entry.state == .running { Text("Consulting Sol…") }
                                        if entry.state == .answered { Text(entry.choice ?? "Abstained").bold() }
                                        if let detail = entry.detail { Text(detail).textSelection(.enabled) }
                                        if entry.state == .failed, let target = ballot.targets.first(where: { $0.name == name }),
                                           questions.automaticAdvice, questions.availability(of: target) == .idle,
                                           ballot.poll.accepted[name]?.vote == nil, ballot.poll.accepted[name]?.uncountedReply == nil {
                                            Button("Retry adviser") { Task { await questions.retryAdvice(requestID: entry.requestID) } }
                                        }
                                    }
                                    .padding(.vertical, 3)
                                }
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
