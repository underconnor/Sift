/// Amount of detail requested when generating a summary from the transcript.
public enum SummaryStyle: String, Codable, Hashable, Sendable {
    case standard, concise, detailed

    package var maximumPoints: Int {
        switch self {
        case .concise: return 2
        case .standard: return 5
        case .detailed: return 8
        }
    }

    package var selectionInstructions: String {
        switch self {
        case .concise:
            return "Use at most 2 points. Lead with the takeaway; keep only the most consequential explanation, decision or next step."
        case .standard:
            return "Use up to 5 distinct points. Lead with the takeaway, then explain the main ideas and their most useful supporting details."
        case .detailed:
            return "Use up to 8 distinct points. Develop each important topic with the stated reasoning, contrasting cases, concrete examples, figures or follow-up details. Keep named cases or steps explicit instead of replacing them with a generic description. Include only details the material actually contains."
        }
    }

    package static let subjectInstructions = """
        For a lecture, preserve the ideas someone would need to study: what a term means, how or why it works, and a worked example or distinction when given. For a meeting, distinguish proposals from decisions and preserve stated reasons, unresolved questions and explicit next steps. Include owners and dates only if assigned. For other recordings, follow their actual subject.
        """
}
