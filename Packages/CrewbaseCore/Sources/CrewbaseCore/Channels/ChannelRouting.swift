import Foundation

/// A channel member as routing and prompts see it.
public struct ChannelMemberInfo: Sendable, Hashable {
    public var id: String
    public var name: String
    public var title: String
    public var summary: String

    public init(id: String, name: String, title: String = "", summary: String = "") {
        self.id = id
        self.name = name
        self.title = title
        self.summary = summary
    }

    public init(_ agent: Agent) {
        self.init(id: agent.id, name: agent.name, title: agent.title, summary: agent.summary)
    }

    /// "Name — title" (or the summary when there is no title).
    var described: String {
        let about = title.isEmpty ? summary : title
        return about.isEmpty ? name : "\(name) — \(about)"
    }
}

/// Who answers a person's message in a channel.
public struct ChannelRoute: Sendable, Equatable {
    /// Members who run right away, in member order.
    public var agentIds: [String]
    public var reason: ChannelRouteReason

    public init(agentIds: [String], reason: ChannelRouteReason) {
        self.agentIds = agentIds
        self.reason = reason
    }
}

/// What the lead did with an unmentioned message.
public enum ChannelLeadDirective: Sendable, Equatable {
    /// The lead answered: post this text as its reply.
    case answer(String)
    /// The lead handed the message to these members (member order; may include the lead).
    case assign([String])
}

/// PRD 7.3.3 routing. "@Name" and "@Everyone" mentions and replies to an agent's message go straight to
/// those members; anything else goes to the channel lead, which answers or assigns with `ASSIGN:`.
public enum ChannelRouting {
    public static let everyoneToken = "Everyone"

    /// Mentioned members in member order, and whether "@Everyone" (or "@all") was used. Names match
    /// case-insensitively, longest first, so "@Code Reviewer" wins over "@Code"; a name must end at a
    /// word boundary. Spaces may be left out ("@CodeReviewer").
    public static func mentions(in text: String, members: [ChannelMemberInfo]) -> (ids: [String], everyone: Bool) {
        var found: Set<String> = []
        var everyone = false
        let lowered = text.lowercased()
        let byLength = members.sorted { $0.name.count > $1.name.count }
        var index = lowered.startIndex
        while let at = lowered[index...].firstIndex(of: "@") {
            let after = lowered.index(after: at)
            // An "@" inside a word (an email address) is not a mention.
            if at > lowered.startIndex, isWordCharacter(lowered[lowered.index(before: at)]) {
                index = after
                continue
            }
            let rest = lowered[after...]
            var matched: String.Index?
            for member in byLength {
                let name = member.name.lowercased()
                for candidate in Set([name, name.replacingOccurrences(of: " ", with: "")]) where !candidate.isEmpty {
                    if rest.hasPrefix(candidate) {
                        let end = rest.index(rest.startIndex, offsetBy: candidate.count)
                        if end == rest.endIndex || !isWordCharacter(rest[end]) {
                            found.insert(member.id)
                            matched = end
                            break
                        }
                    }
                }
                if matched != nil { break }
            }
            if matched == nil {
                for token in ["everyone", "all"] where rest.hasPrefix(token) {
                    let end = rest.index(rest.startIndex, offsetBy: token.count)
                    if end == rest.endIndex || !isWordCharacter(rest[end]) {
                        everyone = true
                        matched = end
                        break
                    }
                }
            }
            index = matched ?? after
        }
        return (members.map(\.id).filter(found.contains), everyone)
    }

    private static func isWordCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_" || c == "-"
    }

    /// Reply-to first, then @Everyone, then @mentions, else the lead.
    public static func decide(text: String, replyToAgentId: String?, members: [ChannelMemberInfo],
                              leadId: String?) -> ChannelRoute {
        let ids = members.map(\.id)
        if let replyToAgentId, ids.contains(replyToAgentId) {
            return ChannelRoute(agentIds: [replyToAgentId], reason: .reply)
        }
        let mentioned = mentions(in: text, members: members)
        if mentioned.everyone { return ChannelRoute(agentIds: ids, reason: .everyone) }
        if !mentioned.ids.isEmpty { return ChannelRoute(agentIds: mentioned.ids, reason: .mention) }
        let lead = Channel.effectiveLead(leadId, members: ids)
        return ChannelRoute(agentIds: lead.map { [$0] } ?? [], reason: .lead)
    }

    // MARK: Lead directive

    /// Reads the lead's reply. A first line `ASSIGN: Name, Name` (or `ASSIGN: everyone`) assigns those
    /// members; unknown names are ignored, and with none left the reply is shown as the lead's answer
    /// (without the directive line, unless nothing else was written). `ASSIGN:` anywhere but the first
    /// line is an ordinary answer.
    public static func parseLeadReply(_ reply: String, members: [ChannelMemberInfo]) -> ChannelLeadDirective {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = lines.first else { return .answer(trimmed) }
        var line = first.trimmingCharacters(in: .whitespaces)
        // Models sometimes wrap the directive in Markdown emphasis or code.
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "*_`"))
        guard let colon = line.firstIndex(of: ":"),
              line[..<colon].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("assign") == .orderedSame else {
            return .answer(trimmed)
        }
        let rest = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let list = line[line.index(after: colon)...]
            .replacingOccurrences(of: " and ", with: ",", options: .caseInsensitive)
            .replacingOccurrences(of: "&", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "@.*_`\"'"))) }
            .filter { !$0.isEmpty }
        if list.contains(where: { ["everyone", "all", "everybody"].contains($0.lowercased()) }) {
            return .assign(members.map(\.id))
        }
        let picked = Set(list.compactMap { name in
            members.first { member in
                member.name.caseInsensitiveCompare(name) == .orderedSame
                    || member.name.replacingOccurrences(of: " ", with: "").caseInsensitiveCompare(
                        name.replacingOccurrences(of: " ", with: "")) == .orderedSame
            }?.id
        })
        let ids = members.map(\.id).filter(picked.contains)
        if ids.isEmpty { return .answer(rest.isEmpty ? trimmed : rest) }
        return .assign(ids)
    }
}
