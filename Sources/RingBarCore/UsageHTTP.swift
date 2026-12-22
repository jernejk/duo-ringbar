import Foundation

struct UsageHTTPRequest: Sendable {
    var method: String
    var target: String
    var key: Data
    var body: Data
}

enum UsageHTTPParse: Error { case status(Int) }

struct UsageHTTPParser {
    static let maxHeaders = 16 * 1024
    private var buffer = Data()
    private var headerEnd: Int?
    private var length = 0
    private var request: UsageHTTPRequest?

    mutating func append(_ bytes: Data) throws -> UsageHTTPRequest? {
        guard buffer.count + bytes.count <= UsageBundle.maxBytes + Self.maxHeaders else { throw UsageHTTPParse.status(413) }
        buffer.append(bytes)
        if headerEnd == nil {
            guard let boundary = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > Self.maxHeaders { throw UsageHTTPParse.status(413) }
                return nil
            }
            guard boundary.upperBound <= Self.maxHeaders else { throw UsageHTTPParse.status(413) }
            headerEnd = boundary.upperBound
            let header = buffer.prefix(boundary.lowerBound)
            guard header.allSatisfy({ $0 == 13 || $0 == 10 || (32...126).contains($0) }),
                  let text = String(data: header, encoding: .ascii) else { throw UsageHTTPParse.status(400) }
            let lines = text.components(separatedBy: "\r\n")
            let first = lines[0].split(separator: " ", omittingEmptySubsequences: false)
            guard first.count == 3, first[2] == "HTTP/1.1", ["GET", "POST"].contains(first[0]),
                  first[1].hasPrefix("/"), !first[1].contains("#") else { throw UsageHTTPParse.status(400) }
            var fields: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw UsageHTTPParse.status(400) }
                let name = String(line[..<colon]).lowercased()
                guard name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                      fields[name] == nil else { throw UsageHTTPParse.status(400) }
                fields[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            guard fields["host"]?.isEmpty == false, fields["transfer-encoding"] == nil,
                  fields["expect"] == nil else { throw UsageHTTPParse.status(400) }
            if let raw = fields["content-length"] {
                guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }), let size = Int(raw) else {
                    throw UsageHTTPParse.status(400)
                }
                guard size <= UsageBundle.maxBytes else { throw UsageHTTPParse.status(413) }
                length = size
            } else if first[0] == "POST" { throw UsageHTTPParse.status(400) }
            if first[0] == "GET" && length != 0 { throw UsageHTTPParse.status(400) }
            let auth = fields["authorization"] ?? ""
            let key = auth.hasPrefix("Bearer ") ? Data(auth.dropFirst(7).utf8) : Data()
            request = UsageHTTPRequest(method: String(first[0]), target: String(first[1]), key: key, body: Data())
        }
        guard let headerEnd else { return nil }
        guard buffer.count <= headerEnd + length else { throw UsageHTTPParse.status(400) }
        guard buffer.count == headerEnd + length else { return nil }
        request?.body = Data(buffer.suffix(length))
        return request
    }
}

struct UsageHTTPResponse: Sendable {
    var status: Int
    var body = Data()

    var data: Data {
        let reason = switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 408: "Request Timeout"
        case 413: "Payload Too Large"
        case 503: "Service Unavailable"
        default: "Internal Server Error"
        }
        return Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n".utf8) + body
    }
}
