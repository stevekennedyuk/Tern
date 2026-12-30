import Foundation
import NIOCore
import NIOSSH

/// A file or folder on the server, from an SFTP directory listing.
public struct SFTPEntry: Hashable, Identifiable, Sendable {
    public enum Kind: Hashable, Sendable { case directory, file, symlink, other }

    public let name: String
    /// Full path on the server.
    public let path: String
    public let kind: Kind
    public let size: UInt64?
    public let modified: Date?
    public let permissions: UInt32?

    public var id: String { path }
    public var isHidden: Bool { name.hasPrefix(".") }

    public init(name: String, path: String, attributes: SFTPAttributes) {
        self.name = name
        self.path = path
        self.kind = attributes.kind
        self.size = attributes.size
        self.modified = attributes.modified
        self.permissions = attributes.permissions
    }

    /// Folders first, then by name, ignoring case.
    public static func sorted(_ entries: [SFTPEntry]) -> [SFTPEntry] {
        entries.sorted {
            let (a, b) = ($0.kind == .directory, $1.kind == .directory)
            if a != b { return a }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

/// SFTP file attributes (draft-ietf-secsh-filexfer-02, version 3).
public struct SFTPAttributes: Equatable, Sendable {
    public var size: UInt64?
    public var permissions: UInt32?
    public var modified: Date?

    public init(size: UInt64? = nil, permissions: UInt32? = nil, modified: Date? = nil) {
        self.size = size
        self.permissions = permissions
        self.modified = modified
    }

    public var kind: SFTPEntry.Kind {
        guard let permissions else { return .other }
        switch permissions & 0o170000 {
        case 0o040000: return .directory
        case 0o100000: return .file
        case 0o120000: return .symlink
        default: return .other
        }
    }
}

public enum SFTPError: LocalizedError, Equatable, Sendable {
    case subsystemRefused
    case status(code: UInt32, message: String)
    case badResponse(String)
    case closed

    public var errorDescription: String? {
        switch self {
        case .subsystemRefused: return "The server doesn't offer SFTP (no sftp subsystem)."
        case .closed: return "The SFTP connection closed."
        case .badResponse(let what): return "The server sent an unexpected SFTP reply (\(what))."
        case .status(let code, let message):
            switch code {
            case 2: return "No such file or folder."
            case 3: return "Permission denied."
            case 8: return "The server doesn't support that operation."
            default:
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? "The server reported a failure (SFTP status \(code))." : trimmed
            }
        }
    }
}

/// Packet types and flags from the SFTP version 3 draft.
enum SFTPPacket {
    static let initialise: UInt8 = 1, version: UInt8 = 2
    static let open: UInt8 = 3, close: UInt8 = 4, read: UInt8 = 5, write: UInt8 = 6
    static let lstat: UInt8 = 7, fstat: UInt8 = 8
    static let opendir: UInt8 = 11, readdir: UInt8 = 12, remove: UInt8 = 13, mkdir: UInt8 = 14
    static let rmdir: UInt8 = 15, realpath: UInt8 = 16, stat: UInt8 = 17, rename: UInt8 = 18
    static let status: UInt8 = 101, handle: UInt8 = 102, data: UInt8 = 103, name: UInt8 = 104, attrs: UInt8 = 105

    static let openRead: UInt32 = 0x01, openWrite: UInt32 = 0x02, openCreate: UInt32 = 0x08, openTruncate: UInt32 = 0x10
    static let attrSize: UInt32 = 0x1, attrUIDGID: UInt32 = 0x2, attrPermissions: UInt32 = 0x4
    static let attrTimes: UInt32 = 0x8, attrExtended: UInt32 = 0x8000_0000
    static let statusOK: UInt32 = 0, statusEOF: UInt32 = 1
}

enum SFTPResponse {
    case status(code: UInt32, message: String)
    case handle([UInt8])
    case data(ByteBuffer)
    case name([(name: String, attributes: SFTPAttributes)])
    case attrs(SFTPAttributes)
}

extension ByteBuffer {
    mutating func writeSFTPString(_ bytes: [UInt8]) {
        writeInteger(UInt32(bytes.count))
        writeBytes(bytes)
    }
    mutating func writeSFTPString(_ string: String) { writeSFTPString(Array(string.utf8)) }

    mutating func readSFTPBytes() -> [UInt8]? {
        guard let n = readInteger(as: UInt32.self), let bytes = readBytes(length: Int(n)) else { return nil }
        return bytes
    }

    mutating func readSFTPString() -> String? { readSFTPBytes().map { String(decoding: $0, as: UTF8.self) } }

    mutating func readSFTPAttributes() -> SFTPAttributes? {
        guard let flags = readInteger(as: UInt32.self) else { return nil }
        var attrs = SFTPAttributes()
        if flags & SFTPPacket.attrSize != 0 { guard let v = readInteger(as: UInt64.self) else { return nil }; attrs.size = v }
        if flags & SFTPPacket.attrUIDGID != 0 { guard readInteger(as: UInt64.self) != nil else { return nil } }
        if flags & SFTPPacket.attrPermissions != 0 { guard let v = readInteger(as: UInt32.self) else { return nil }; attrs.permissions = v }
        if flags & SFTPPacket.attrTimes != 0 {
            guard readInteger(as: UInt32.self) != nil, let mtime = readInteger(as: UInt32.self) else { return nil }
            attrs.modified = Date(timeIntervalSince1970: TimeInterval(mtime))
        }
        if flags & SFTPPacket.attrExtended != 0 {
            guard let count = readInteger(as: UInt32.self) else { return nil }
            for _ in 0..<count { guard readSFTPBytes() != nil, readSFTPBytes() != nil else { return nil } }
        }
        return attrs
    }
}

/// Parses one SFTP reply (the payload after the length). Returns its request id (nil for
/// VERSION) and the decoded response.
func parseSFTPReply(_ packet: inout ByteBuffer) throws -> (id: UInt32?, response: SFTPResponse?) {
    guard let type = packet.readInteger(as: UInt8.self) else { throw SFTPError.badResponse("empty packet") }
    if type == SFTPPacket.version { return (nil, nil) }
    guard let id = packet.readInteger(as: UInt32.self) else { throw SFTPError.badResponse("no request id") }
    switch type {
    case SFTPPacket.status:
        guard let code = packet.readInteger(as: UInt32.self) else { throw SFTPError.badResponse("status") }
        return (id, .status(code: code, message: packet.readSFTPString() ?? ""))
    case SFTPPacket.handle:
        guard let handle = packet.readSFTPBytes() else { throw SFTPError.badResponse("handle") }
        return (id, .handle(handle))
    case SFTPPacket.data:
        guard let n = packet.readInteger(as: UInt32.self), let slice = packet.readSlice(length: Int(n)) else {
            throw SFTPError.badResponse("data")
        }
        return (id, .data(slice))
    case SFTPPacket.name:
        guard let count = packet.readInteger(as: UInt32.self) else { throw SFTPError.badResponse("name") }
        var names: [(String, SFTPAttributes)] = []
        for _ in 0..<count {
            guard let name = packet.readSFTPString(), packet.readSFTPBytes() != nil, // long name, unused
                  let attrs = packet.readSFTPAttributes() else { throw SFTPError.badResponse("name entry") }
            names.append((name, attrs))
        }
        return (id, .name(names))
    case SFTPPacket.attrs:
        guard let attrs = packet.readSFTPAttributes() else { throw SFTPError.badResponse("attrs") }
        return (id, .attrs(attrs))
    default:
        throw SFTPError.badResponse("type \(type)")
    }
}

/// An SFTP session on its own channel of an existing SSH connection.
///
/// Requests are pipelined: transfers keep several reads or writes in flight, so speed isn't
/// limited by the round-trip time.
public final class SFTPClient: @unchecked Sendable {
    private let channel: Channel
    private let lock = NSLock()
    private var nextID: UInt32 = 1
    private var pending: [UInt32: EventLoopPromise<SFTPResponse>] = [:]
    private var isClosed = false

    /// Bytes per read or write request; 32 KiB is the size every server accepts.
    static let chunkSize = 32_768
    /// Requests kept in flight during a transfer.
    static let window = 16

    fileprivate init(channel: Channel) { self.channel = channel }

    /// Opens a session channel on the connection, starts the "sftp" subsystem and does the
    /// version handshake.
    static func open(over sshChannel: Channel) async throws -> SFTPClient {
        try await openFuture(over: sshChannel).get()
    }

    /// Resolves when this SFTP session's channel closes.
    public var closeFuture: EventLoopFuture<Void> { channel.closeFuture }

    static func openFuture(over sshChannel: Channel) -> EventLoopFuture<SFTPClient> {
        let ready = sshChannel.eventLoop.makePromise(of: Void.self)
        let opened = sshChannel.eventLoop.makePromise(of: Channel.self)
        let box = ClientBox()
        sshChannel.eventLoop.execute {
            do {
                let ssh = try sshChannel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                ssh.createChannel(opened, channelType: .session) { child, _ in
                    child.eventLoop.makeCompletedFuture {
                        let client = SFTPClient(channel: child)
                        box.client = client
                        try child.pipeline.syncOperations.addHandler(SFTPChannelHandler(client: client, ready: ready))
                    }
                }
            } catch {
                opened.fail(error)
                ready.fail(error)
            }
        }
        return opened.futureResult
            .flatMap { _ in ready.futureResult }
            .flatMapThrowing {
                guard let client = box.client else { throw SFTPError.closed }
                return client
            }
    }

    private final class ClientBox: @unchecked Sendable { var client: SFTPClient? }

    public func close() { channel.close(promise: nil) }

    // MARK: Operations

    /// The absolute form of `path`; "." gives the login folder.
    public func realPath(_ path: String) async throws -> String {
        guard case .name(let names) = try await request(SFTPPacket.realpath, { $0.writeSFTPString(path) }),
              let first = names.first else { throw SFTPError.badResponse("realpath") }
        return first.name
    }

    public func list(_ directory: String) async throws -> [SFTPEntry] {
        let handle = try await openHandle(SFTPPacket.opendir) { $0.writeSFTPString(directory) }
        var entries: [SFTPEntry] = []
        do {
            while true {
                let reply = try await request(SFTPPacket.readdir, { $0.writeSFTPString(handle) }, allowEOF: true)
                guard case .name(let names) = reply else { break } // EOF
                for (name, attrs) in names where name != "." && name != ".." {
                    entries.append(SFTPEntry(name: name, path: Self.join(directory, name), attributes: attrs))
                }
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try await closeHandle(handle)
        return SFTPEntry.sorted(entries)
    }

    /// Follows symlinks.
    public func stat(_ path: String) async throws -> SFTPAttributes {
        guard case .attrs(let attrs) = try await request(SFTPPacket.stat, { $0.writeSFTPString(path) }) else {
            throw SFTPError.badResponse("stat")
        }
        return attrs
    }

    public func makeDirectory(_ path: String) async throws {
        try await expectOK(SFTPPacket.mkdir) { $0.writeSFTPString(path); $0.writeInteger(UInt32(0)) }
    }

    public func removeFile(_ path: String) async throws {
        try await expectOK(SFTPPacket.remove) { $0.writeSFTPString(path) }
    }

    public func removeDirectory(_ path: String) async throws {
        try await expectOK(SFTPPacket.rmdir) { $0.writeSFTPString(path) }
    }

    public func rename(_ from: String, to: String) async throws {
        try await expectOK(SFTPPacket.rename) { $0.writeSFTPString(from); $0.writeSFTPString(to) }
    }

    /// Downloads `remote` into the file at `local` (replacing it). `progress` gets the bytes
    /// done and the total, if known.
    public func download(_ remote: String, to local: URL,
                         progress: @escaping @Sendable (_ done: Int64, _ total: Int64?) -> Void = { _, _ in }) async throws {
        let handle = try await openHandle(SFTPPacket.open) {
            $0.writeSFTPString(remote); $0.writeInteger(SFTPPacket.openRead); $0.writeInteger(UInt32(0))
        }
        do {
            try await read(handle, into: local, progress: progress)
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try await closeHandle(handle)
    }

    private func read(_ handle: [UInt8], into local: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws {
        var total: Int64?
        if case .attrs(let attrs) = try? await request(SFTPPacket.fstat, { $0.writeSFTPString(handle) }), let size = attrs.size {
            total = Int64(size)
        }
        guard FileManager.default.createFile(atPath: local.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: local.path])
        }
        let file = try FileHandle(forWritingTo: local)
        defer { try? file.close() }
        progress(0, total)

        let chunk = Self.chunkSize
        var nextOffset: UInt64 = 0
        var reachedEnd = false
        var done: Int64 = 0
        try await withThrowingTaskGroup(of: (offset: UInt64, length: Int, data: ByteBuffer?).self) { group in
            func issue(_ offset: UInt64, _ length: Int) {
                group.addTask {
                    let reply = try await self.request(SFTPPacket.read, {
                        $0.writeSFTPString(handle); $0.writeInteger(offset); $0.writeInteger(UInt32(length))
                    }, allowEOF: true)
                    if case .data(let data) = reply { return (offset, length, data) }
                    return (offset, length, nil)
                }
            }
            for _ in 0..<Self.window {
                issue(nextOffset, chunk)
                nextOffset += UInt64(chunk)
            }
            while let result = try await group.next() {
                try Task.checkCancellation()
                guard let data = result.data, data.readableBytes > 0 else { reachedEnd = true; continue }
                try file.seek(toOffset: result.offset)
                file.write(Data(data.readableBytesView))
                done += Int64(data.readableBytes)
                progress(done, total)
                if data.readableBytes < result.length {
                    // A short read: ask again for the rest of this chunk.
                    issue(result.offset + UInt64(data.readableBytes), result.length - data.readableBytes)
                } else if !reachedEnd {
                    issue(nextOffset, chunk)
                    nextOffset += UInt64(chunk)
                }
            }
        }
        try file.truncate(atOffset: UInt64(done))
    }

    /// Uploads the file at `local` to `remote`, replacing any file there.
    public func upload(from local: URL, to remote: String,
                       progress: @escaping @Sendable (_ done: Int64, _ total: Int64?) -> Void = { _, _ in }) async throws {
        let file = try FileHandle(forReadingFrom: local)
        defer { try? file.close() }
        let total = (try? local.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let handle = try await openHandle(SFTPPacket.open) {
            $0.writeSFTPString(remote)
            $0.writeInteger(SFTPPacket.openWrite | SFTPPacket.openCreate | SFTPPacket.openTruncate)
            $0.writeInteger(SFTPPacket.attrPermissions)
            $0.writeInteger(UInt32(0o644))
        }
        progress(0, total)
        var offset: UInt64 = 0
        var done: Int64 = 0
        do {
            try await withThrowingTaskGroup(of: Int.self) { group in
                var inFlight = 0
                while true {
                    try Task.checkCancellation()
                    let data = try file.read(upToCount: Self.chunkSize) ?? Data()
                    if data.isEmpty { break }
                    let at = offset
                    offset += UInt64(data.count)
                    group.addTask {
                        try await self.expectOK(SFTPPacket.write) {
                            $0.writeSFTPString(handle); $0.writeInteger(at); $0.writeSFTPString(Array(data))
                        }
                        return data.count
                    }
                    inFlight += 1
                    if inFlight >= Self.window, let n = try await group.next() {
                        inFlight -= 1
                        done += Int64(n)
                        progress(done, total)
                    }
                }
                while let n = try await group.next() {
                    done += Int64(n)
                    progress(done, total)
                }
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try await closeHandle(handle)
    }

    public static func join(_ directory: String, _ name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }

    /// The folder containing `path` ("/" for the root).
    public static func parent(of path: String) -> String {
        guard let slash = path.dropLast(path.hasSuffix("/") && path.count > 1 ? 1 : 0).lastIndex(of: "/") else { return "/" }
        let parent = String(path[..<slash])
        return parent.isEmpty ? "/" : parent
    }

    // MARK: Requests

    private func openHandle(_ type: UInt8, _ body: @escaping (inout ByteBuffer) -> Void) async throws -> [UInt8] {
        guard case .handle(let handle) = try await request(type, body) else { throw SFTPError.badResponse("handle") }
        return handle
    }

    private func closeHandle(_ handle: [UInt8]) async throws {
        try await expectOK(SFTPPacket.close) { $0.writeSFTPString(handle) }
    }

    private func expectOK(_ type: UInt8, _ body: @escaping (inout ByteBuffer) -> Void) async throws {
        guard case .status = try await request(type, body) else { throw SFTPError.badResponse("expected status") }
    }

    /// Sends one request and waits for its reply. A failure status throws, except EOF when
    /// `allowEOF` (it's then returned as `.status`).
    private func request(_ type: UInt8, _ body: @escaping (inout ByteBuffer) -> Void, allowEOF: Bool = false) async throws -> SFTPResponse {
        let promise = channel.eventLoop.makePromise(of: SFTPResponse.self)
        let id: UInt32? = lock.withLock {
            guard !isClosed else { return nil }
            let id = nextID
            nextID &+= 1
            pending[id] = promise
            return id
        }
        guard let id else { throw SFTPError.closed }
        var buffer = channel.allocator.buffer(capacity: 64)
        buffer.writeInteger(UInt32(0)) // length, filled in below
        buffer.writeInteger(type)
        buffer.writeInteger(id)
        body(&buffer)
        buffer.setInteger(UInt32(buffer.readableBytes - 4), at: buffer.readerIndex)
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer))).whenFailure { error in
            self.complete(id, with: .failure(error))
        }
        let reply = try await promise.futureResult.get()
        if case .status(let code, let message) = reply, code != SFTPPacket.statusOK {
            if code == SFTPPacket.statusEOF && allowEOF { return reply }
            throw SFTPError.status(code: code, message: message)
        }
        return reply
    }

    func sendInit() {
        var buffer = channel.allocator.buffer(capacity: 9)
        buffer.writeInteger(UInt32(5))
        buffer.writeInteger(SFTPPacket.initialise)
        buffer.writeInteger(UInt32(3))
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
    }

    fileprivate func complete(_ id: UInt32, with result: Result<SFTPResponse, Error>) {
        guard let promise = lock.withLock({ pending.removeValue(forKey: id) }) else { return }
        promise.completeWith(result)
    }

    fileprivate func closedDown() {
        let waiting: [EventLoopPromise<SFTPResponse>] = lock.withLock {
            isClosed = true
            defer { pending.removeAll() }
            return Array(pending.values)
        }
        waiting.forEach { $0.fail(SFTPError.closed) }
    }
}

/// Starts the subsystem, frames the byte stream into SFTP packets and hands replies to the client.
private final class SFTPChannelHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let client: SFTPClient
    private var ready: EventLoopPromise<Void>?
    private var buffer: ByteBuffer?

    init(client: SFTPClient, ready: EventLoopPromise<Void>) {
        self.client = client
        self.ready = ready
    }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.SubsystemRequest(subsystem: "sftp", wantReply: true), promise: nil)
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            client.sendInit()
        case is ChannelFailureEvent:
            ready?.fail(SFTPError.subsystemRefused)
            ready = nil
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .channel = message.type, case .byteBuffer(var incoming) = message.data else { return }
        if buffer == nil { buffer = incoming } else { buffer!.writeBuffer(&incoming) }
        while var stream = buffer, let length = stream.getInteger(at: stream.readerIndex, as: UInt32.self),
              stream.readableBytes >= 4 + Int(length) {
            stream.moveReaderIndex(forwardBy: 4)
            var packet = stream.readSlice(length: Int(length))!
            buffer = stream
            do {
                let (id, response) = try parseSFTPReply(&packet)
                if let id, let response {
                    client.complete(id, with: .success(response))
                } else if id == nil {
                    ready?.succeed(())
                    ready = nil
                }
            } catch {
                ready?.fail(error)
                ready = nil
                context.close(promise: nil)
                return
            }
        }
        if buffer?.readableBytes == 0 { buffer = nil }
    }

    func channelInactive(context: ChannelHandlerContext) {
        ready?.fail(SFTPError.closed)
        ready = nil
        client.closedDown()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        ready?.fail(error)
        ready = nil
        context.close(promise: nil)
    }
}
