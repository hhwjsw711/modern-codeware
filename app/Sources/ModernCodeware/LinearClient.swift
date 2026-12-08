import Foundation

/// One issue assigned to you, as Linear's GraphQL API reports it.
struct LinearIssue: Identifiable, Hashable {
    let id: String            // identifier, e.g. "PROD-4106" — unique and human-facing
    let title: String
    let url: String
    let statusName: String    // "In Progress", "In Review", "Done", …
    let statusType: String    // started | unstarted | backlog | completed | canceled | triage
    let priority: Int         // 0 none · 1 urgent · 2 high · 3 medium · 4 low
    let team: String
    let updatedAt: Double     // epoch seconds

    var relative: String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: Date(timeIntervalSince1970: updatedAt), relativeTo: Date())
    }

    /// SF Symbol and colour intent for the priority chip. None is deliberately blank
    /// rather than a zero — an unset priority is not a state worth drawing.
    var priorityLabel: String? {
        switch priority {
        case 1: "Urgent"; case 2: "High"; case 3: "Medium"; case 4: "Low"; default: nil
        }
    }
}

/// Issues sharing one status, e.g. every "In Progress" issue. The status *name* is the
/// grouping key rather than the type, so "In Progress" and "In Review" — both `started`
/// — are separate sections, which is what the board actually looks like.
struct LinearGroup: Identifiable, Hashable {
    let statusName: String
    let statusType: String
    let issues: [LinearIssue]
    var id: String { statusName }
}

@Observable
@MainActor
final class LinearClient {
    enum State: Equatable {
        case idle
        case loading
        case live
        case noCredentials(String)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var groups: [LinearGroup] = []

    private var token = ""

    /// Same store as every other secret in this app: a file in ~/.config, never the repo.
    private static func credential(_ name: String) -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/modern-codeware/\(name)")
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Section order, Noah's explicit layout: Done, then In Review, then In Progress, then
    /// Todo, then the rest. Keyed on the status *name* for the four he named — In Review and
    /// In Progress are both the `started` type, so type alone cannot separate or order them —
    /// and on type for anything else, so unlisted statuses still slot in sensibly below.
    private static func rank(name: String, type: String) -> Int {
        switch name.lowercased() {
        case "done": 0
        case "in review": 1
        case "in progress": 2
        case "todo", "to do": 3
        default:
            switch type {                 // unnamed statuses, ordered under the named ones
            case "completed": 4
            case "started": 5
            case "unstarted": 6
            case "backlog", "triage": 7
            default: 8
            }
        }
    }

    /// Completed issues are unbounded and mostly history; showing every one would bury the
    /// three sections that need attention. Active work is never capped.
    private static let doneCap = 12

    func load() async {
        guard let key = Self.credential("linear-token") else {
            state = .noCredentials("linear-token missing — create a personal API key at "
                                   + "linear.app/settings/api and save it there")
            return
        }
        token = key
        if case .live = state {} else { state = .loading }

        let fields = "nodes { identifier title url updatedAt priority state { name type } team { key } }"
        let email = Self.credential("linear-email")
        let query: String
        let variables: [String: Any]
        if let email {
            query = """
            query($email: String!) { issues(first: 150, orderBy: updatedAt, includeArchived: false, \
            filter: { assignee: { email: { eq: $email } } }) { \(fields) } }
            """
            variables = ["email": email]
        } else {
            query = """
            query { viewer { assignedIssues(first: 150, orderBy: updatedAt, includeArchived: false) \
            { \(fields) } } }
            """
            variables = [:]
        }
        do {
            let nodes = try await run(query, variables: variables)
            var byStatus: [String: (type: String, issues: [LinearIssue])] = [:]
            for node in nodes {
                guard let state = node["state"] as? [String: Any],
                      let name = state["name"] as? String,
                      let type = state["type"] as? String else { continue }
                if type == "canceled" { continue }   // never asked for, pure noise here
                let iso = node["updatedAt"] as? String ?? ""
                let issue = LinearIssue(
                    id: node["identifier"] as? String ?? "?",
                    title: (node["title"] as? String ?? "").replacingOccurrences(of: "\n", with: " "),
                    url: node["url"] as? String ?? "",
                    statusName: name,
                    statusType: type,
                    priority: node["priority"] as? Int ?? 0,
                    team: (node["team"] as? [String: Any])?["key"] as? String ?? "",
                    updatedAt: Self.epoch(iso))
                byStatus[name, default: (type, [])].issues.append(issue)
            }
            groups = byStatus
                .map { name, v in
                    var issues = v.issues.sorted { $0.updatedAt > $1.updatedAt }
                    if v.type == "completed" { issues = Array(issues.prefix(Self.doneCap)) }
                    return LinearGroup(statusName: name, statusType: v.type, issues: issues)
                }
                // Type rank first, then most-recently-touched status, so "In Progress"
                // leads "In Review" without hard-coding either name.
                .sorted {
                    let ra = Self.rank(name: $0.statusName, type: $0.statusType)
                    let rb = Self.rank(name: $1.statusName, type: $1.statusType)
                    if ra != rb { return ra < rb }
                    return ($0.issues.first?.updatedAt ?? 0) > ($1.issues.first?.updatedAt ?? 0)
                }
            state = .live
            Diag.log("linear: \(nodes.count) issues across \(groups.count) statuses — "
                     + groups.map { "\($0.statusName)×\($0.issues.count)" }.joined(separator: " "))
        } catch {
            // Keep whatever is on screen if a refresh fails; only surface the error when
            // there is nothing to show, the same rule the GitHub section uses.
            if groups.isEmpty { state = .failed(error.localizedDescription) }
            Diag.log("linear: load failed — \(error.localizedDescription)")
        }
    }

    private static func epoch(_ iso: String) -> Double {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: iso) { return d.timeIntervalSince1970 }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)?.timeIntervalSince1970 ?? 0
    }

    /// POST the query, return the issue nodes. Linear takes the key as a raw
    /// `Authorization` header — no `Bearer` prefix for a personal API key.
    private func run(_ query: String, variables: [String: Any] = [:]) async throws -> [[String: Any]] {
        var req = URLRequest(url: URL(string: "https://api.linear.app/graphql")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(token, forHTTPHeaderField: "Authorization")
        var body: [String: Any] = ["query": query]
        if !variables.isEmpty { body["variables"] = variables }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode == 401 {
            throw err("linear-token rejected (401) — is the key still valid?")
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        // GraphQL reports failures in an `errors` array with HTTP 200, so this has to be
        // checked explicitly rather than trusting the status code.
        if let errors = json["errors"] as? [[String: Any]], let first = errors.first {
            throw err(first["message"] as? String ?? "GraphQL error")
        }
        let payload = json["data"] as? [String: Any]
        let issues = (payload?["issues"] as? [String: Any])
            ?? ((payload?["viewer"] as? [String: Any])?["assignedIssues"] as? [String: Any])
        return issues?["nodes"] as? [[String: Any]] ?? []
    }

    private func err(_ message: String) -> NSError {
        NSError(domain: "linear", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
