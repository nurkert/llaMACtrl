//
//  ConnectionSnippet.swift
//  Ready-made ways to reach the API, for pasting into a shell or a script.
//

nonisolated enum ConnectionSnippet: String, CaseIterable, Identifiable {
    case environment = "Umgebungsvariablen", curl = "curl", python = "Python"
    var id: Self { self }

    func text(base: String, key: String, model: String) -> String {
        switch self {
        case .environment:
            """
            export OPENAI_BASE_URL=\(base)
            export OPENAI_API_KEY=\(key)
            export OPENAI_MODEL=\(model)
            """
        case .curl:
            """
            curl \(base)/chat/completions \\
              -H "Authorization: Bearer \(key)" \\
              -H "Content-Type: application/json" \\
              -d '{"model": "\(model)", "messages": [{"role": "user", "content": "Hallo"}]}'
            """
        case .python:
            """
            from openai import OpenAI

            client = OpenAI(base_url="\(base)", api_key="\(key)")
            answer = client.chat.completions.create(
                model="\(model)",
                messages=[{"role": "user", "content": "Hallo"}],
            )
            print(answer.choices[0].message.content)
            """
        }
    }
}
