import Foundation
import Testing
@testable import KonvertCore

/// Fake converters are shell scripts standing in for `konvert-cli`.
@Suite struct IsolationTests {
    let engine = ConversionEngine.shared

    func fakeTool(_ body: String) throws -> String {
        let script = try Fixture.directory().appendingPathComponent("fake-konvert-cli")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script.path
    }

    func document() throws -> URL {
        let url = try Fixture.directory().appendingPathComponent("doc.txt")
        try Data("hello".utf8).write(to: url)
        return url
    }

    /// Left running, the fake converter would take 10 minutes: returning within the time limit means it was killed.
    /// No wall-clock budget, which a busy machine can miss (`exec`: the kill leaves no orphaned sleep behind).
    @Test(.timeLimit(.minutes(1))) func hangingConverterIsKilledAfterTheTimeout() async throws {
        let tool = try fakeTool("exec sleep 600")
        await #expect(throws: ConversionError.self) {
            _ = try await engine.convertIsolated(try document(), to: .pdf, tool: tool, timeout: 1)
        }
        do {
            _ = try await engine.convertIsolated(try document(), to: .pdf, tool: tool, timeout: 1)
            Issue.record("expected a timeout")
        } catch {
            #expect(error.localizedDescription == "Couldn't convert doc.txt (took too long)")
        }
    }

    @Test(.timeLimit(.minutes(1))) func toolRunKillsAHangingProcessAndThrowsTimedOut() async throws {
        // /bin/sleep: `Tools` doesn't search /bin, and a missing tool would throw a ConversionError too.
        // 10 minutes unless killed, so the time limit is the bound.
        do {
            try await Tools.run("/bin/sleep", ["600"], timeout: 1)
            Issue.record("expected a timeout")
        } catch {
            #expect(error.localizedDescription == "/bin/sleep timed out after 1 s")
        }
    }

    @Test func crashingConverterReportsACrash() async throws {
        let tool = try fakeTool("kill -SEGV $$")
        do {
            _ = try await engine.convertIsolated(try document(), to: .pdf, tool: tool, timeout: 10)
            Issue.record("expected a failure")
        } catch {
            #expect(error.localizedDescription == "Couldn't convert doc.txt (converter crashed)")
        }
    }

    @Test func childResultIsParsedAndErrorsPassThrough() async throws {
        let ok = try fakeTool(#"echo '{"ok":true,"output":"/tmp/x.pdf","ms":5}'"#)
        let url = try await engine.convertIsolated(try document(), to: .pdf, tool: ok, timeout: 10)
        #expect(url.path == "/tmp/x.pdf")

        let failing = try fakeTool(#"echo '{"ok":false,"error":"Couldn'"'"'t read doc.txt","ms":5}'"#)
        do {
            _ = try await engine.convertIsolated(try document(), to: .pdf, tool: failing, timeout: 10)
            Issue.record("expected a failure")
        } catch {
            #expect(error.localizedDescription == "Couldn't read doc.txt")
        }
    }

    @Test func imagesAndMediaStayInProcess() throws {
        #expect(ConversionEngine.needsIsolation(URL(fileURLWithPath: "/x/a.docx")))
        #expect(ConversionEngine.needsIsolation(URL(fileURLWithPath: "/x/a.pdf")))
        #expect(ConversionEngine.needsIsolation(URL(fileURLWithPath: "/x/a.md")))
        #expect(!ConversionEngine.needsIsolation(URL(fileURLWithPath: "/x/a.png")))
        #expect(!ConversionEngine.needsIsolation(URL(fileURLWithPath: "/x/a.mp4")))
        #expect(!ConversionEngine.needsIsolation(URL(fileURLWithPath: "/x/a.mp3")))
    }
}
