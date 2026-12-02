#if os(macOS)
import AppKit
import MappingCore

/// A local companion can translate a prompt into ApertureCue's bounded RGBA expression.
/// The request deliberately contains no project state, media, credentials, or file paths.
enum MaterialProvider {
    private struct Request: Encodable {
        let version = 1
        let prompt: String
    }

    private struct Response: Decodable {
        let name: String
        let expression: String
        let inputs: [MaterialInput]?
        let credit: String?
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func request(endpoint: String, prompt: String) throws -> URLRequest {
        let payload = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...4096).contains(payload.utf8.count), let address = URLComponents(string: endpoint),
              address.scheme == "http", address.host == "127.0.0.1", let port = address.port, (1...65535).contains(port),
              address.user == nil, address.password == nil, address.fragment == nil, address.query == nil,
              let url = address.url else {
            throw SystemFailure(message: "Enter a prompt up to 4096 UTF-8 bytes and an HTTP endpoint at 127.0.0.1 with an explicit port.")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Request(prompt: payload))
        return request
    }

    static func generate(endpoint: String, prompt: String) async throws -> MaterialDefinition {
        let request = try request(endpoint: endpoint, prompt: prompt)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType == "application/json", response.expectedContentLength <= 65_536 else {
            throw SystemFailure(message: "The local provider must return a bounded application/json response with HTTP 200.")
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 65_536 else { throw SystemFailure(message: "The provider response exceeds 64 KiB.") }
            data.append(byte)
        }
        return try validate(data)
    }

    static func validate(_ data: Data) throws -> MaterialDefinition {
        guard data.count <= 65_536 else { throw SystemFailure(message: "The provider response exceeds 64 KiB.") }
        let response = try JSONDecoder().decode(Response.self, from: data)
        let definition = MaterialDefinition(name: response.name, expression: response.expression,
                                            inputs: response.inputs ?? [], credit: response.credit ?? "Local material provider")
        _ = try MaterialProgram(definition: definition)
        return definition
    }
}

extension EditorController {
    @objc func generateMaterial() {
        guard materialGenerationTask == nil else { return }
        let endpoint = ActionField("http://127.0.0.1:8765/material", action: { _ in })
        let prompt = ActionField("", action: { _ in })
        endpoint.setAccessibilityLabel("Local provider URL")
        prompt.setAccessibilityLabel("Material prompt")
        let alert = NSAlert()
        alert.messageText = "Generate material"
        alert.informativeText = "Send the prompt to your locally running provider and review its expression before adding it to this project."
        let fields = stack([label("Local provider URL"), endpoint, label("Prompt"), prompt])
        [endpoint, prompt].forEach { $0.widthAnchor.constraint(equalToConstant: 390).isActive = true }
        fields.frame = NSRect(x: 0, y: 0, width: 400, height: fields.fittingSize.height)
        alert.accessoryView = fields
        alert.addButton(withTitle: "Generate")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let address = endpoint.stringValue, text = prompt.stringValue, snapshot = project, document = projectURL
        let progress = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 85), styleMask: [.titled, .utilityWindow],
                               backing: .buffered, defer: false)
        progress.title = "Material provider"
        let cancel = ActionButton("Cancel") { [weak self] in self?.materialGenerationTask?.cancel() }
        if let content = progress.contentView { fill(stack([label("Waiting for the local provider…"), cancel]), in: content, inset: 12) }
        progress.center(); progress.makeKeyAndOrderFront(nil)
        materialGenerationTask = Task { [weak self] in
            defer { progress.close(); self?.materialGenerationTask = nil }
            do {
                let definition = try await MaterialProvider.generate(endpoint: address, prompt: text)
                try Task.checkCancellation()
                guard let self, self.projectURL == document, self.project == snapshot else {
                    throw SystemFailure(message: "The project changed during generation. Reopen Generate Material to try again.")
                }
                progress.orderOut(nil)
                let review = NSAlert()
                review.messageText = definition.name
                review.informativeText = definition.credit
                let (box, expression) = materialTextArea(definition.expression, height: 140)
                box.frame = NSRect(x: 0, y: 0, width: 420, height: 140)
                expression.isEditable = false
                review.accessoryView = box
                review.addButton(withTitle: "Add to Material Library")
                review.addButton(withTitle: "Discard")
                if review.runModal() == .alertFirstButtonReturn {
                    try Task.checkCancellation()
                    guard self.projectURL == document, self.project == snapshot else {
                        throw SystemFailure(message: "The project changed during material review.")
                    }
                    try self.saveMaterial(definition, assignSelected: false)
                }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch { progress.orderOut(nil); self?.showError(error) }
        }
    }
}
#endif
