import Foundation
@testable import VoiceAssistantLibrary

/// A Brain that gives fixed replies, one for each request, and keeps what it
/// was asked. No network: `URLProtocol` answers the requests. Requests for
/// one token (pre-warms) are not counted.
final class FakeBrain: URLProtocol {
    static var replies: [String] = []
    static var requests: [[[String: String]]] = []
    private static let lock = NSLock()

    static func stack(_ replies: [String]) -> ModelStack {
        self.replies = replies
        requests = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeBrain.self]
        let client = OpenAICompatibleClient(baseURL: URL(string: "http://fake.brain")!, runnerName: "Fake", session: URLSession(configuration: configuration))
        return ModelStack(client: client, brain: "fake", listening: .mac, voice: .mac(voice: nil), speed: 1)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
            stream.close()
        }
        let asked = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        var reply = "{}"
        if asked["max_tokens"] as? Int != 1 {
            Self.lock.lock()
            Self.requests.append(asked["messages"] as? [[String: String]] ?? [])
            reply = Self.replies.isEmpty ? "" : Self.replies.removeFirst()
            Self.lock.unlock()
        }
        let isStream = asked["stream"] as? Bool == true
        let choice: [String: Any] = [isStream ? "delta" : "message": ["content": reply]]
        let json = String(decoding: (try? JSONSerialization.data(withJSONObject: ["choices": [choice]])) ?? Data(), as: UTF8.self)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((isStream ? "data: \(json)\n\ndata: [DONE]\n\n" : json).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// A voice that only keeps what it is told to say.
final class SilentSpeaker: AnswerSpeaker {
    private(set) var said: [String] = []
    func enqueue(_ text: String) { said.append(text) }
    func waitUntilDone() async {}
    func stopNow() {}
}
