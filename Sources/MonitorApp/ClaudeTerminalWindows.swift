import AppKit
import Darwin
import Foundation
import SwiftTerm

enum ClaudeTerminalError: Error, LocalizedError {
    case executableUnavailable, configurationUnavailable, workspaceUnavailable, launchFailed

    var errorDescription: String? {
        switch self {
        case .executableUnavailable: "공식 Claude CLI 실행 파일을 찾을 수 없습니다. Claude CLI를 설치한 뒤 다시 열어 주세요."
        case .configurationUnavailable: "이 계정의 Orca CLI 설정 폴더를 확인할 수 없습니다."
        case .workspaceUnavailable: "CLI 작업 폴더를 준비할 수 없습니다."
        case .launchFailed: "Claude CLI를 시작하지 못했습니다."
        }
    }
}

enum ClaudeTerminalConfiguration {
    static func environment(configDirectory: URL, inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let allowed = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE"]
        var result = inherited.filter { allowed.contains($0.key) }
        let home = inherited["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        result["HOME"] = home
        result["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        result["TERM"] = "xterm-256color"
        result["COLORTERM"] = "truecolor"
        result["TERM_PROGRAM"] = "account-monitor"
        result["CLAUDE_CONFIG_DIR"] = configDirectory.path
        return result
    }

    static func executable(candidates: [URL]? = nil) throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = candidates ?? [
            home.appendingPathComponent(".local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude")
        ]
        for candidate in paths {
            let resolved = candidate.resolvingSymlinksInPath()
            guard FileManager.default.isExecutableFile(atPath: resolved.path),
                  let handle = try? FileHandle(forReadingFrom: resolved) else { continue }
            let magic = try? handle.read(upToCount: 4)
            try? handle.close()
            // Execute the installed native binary directly, without invoking a shell wrapper.
            if let magic, [[0xcf, 0xfa, 0xed, 0xfe], [0xfe, 0xed, 0xfa, 0xcf],
                           [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca]].contains(Array(magic)) {
                return resolved
            }
        }
        throw ClaudeTerminalError.executableUnavailable
    }

    static func workspace(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> URL {
        let directory = home.appendingPathComponent("Library/Application Support/account-monitor/CLI Workspace", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw ClaudeTerminalError.workspaceUnavailable }
            return directory
        } catch {
            throw ClaudeTerminalError.workspaceUnavailable
        }
    }
}

@MainActor
final class ClaudeTerminalWindows {
    private var controllers: [String: ClaudeTerminalWindowController] = [:]

    func open(id: String, title: String, configDirectory: URL) throws {
        if let existing = controllers[id] {
            if existing.isRunning {
                existing.show()
                return
            }
            existing.close()
        }
        guard !id.isEmpty, configDirectory.isFileURL,
              (try? configDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw ClaudeTerminalError.configurationUnavailable
        }
        let controller = ClaudeTerminalWindowController(
            title: title, executable: try ClaudeTerminalConfiguration.executable(),
            configDirectory: configDirectory, workspace: try ClaudeTerminalConfiguration.workspace()
        ) { [weak self] in self?.controllers.removeValue(forKey: id) }
        controllers[id] = controller
        do {
            try controller.start()
        } catch {
            controllers.removeValue(forKey: id)
            controller.close()
            throw error
        }
    }

    func closeAll() {
        let current = Array(controllers.values)
        controllers.removeAll()
        current.forEach { $0.close() }
    }
}

@MainActor
private final class ClaudeTerminalWindowController: NSWindowController, NSWindowDelegate,
    @preconcurrency TerminalViewDelegate, @preconcurrency LocalProcessDelegate {
    private let terminalView: TerminalView
    private let executable: URL
    private let configDirectory: URL
    private let workspace: URL
    private let onClose: () -> Void
    private let status = NSTextField(labelWithString: "")
    private var process: LocalProcess?
    private var isClosed = false

    init(title: String, executable: URL, configDirectory: URL, workspace: URL, onClose: @escaping () -> Void) {
        self.executable = executable
        self.configDirectory = configDirectory
        self.workspace = workspace
        self.onClose = onClose
        terminalView = TerminalView(frame: NSRect(x: 0, y: 0, width: 960, height: 560),
                                    font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        terminalView.terminalDelegate = self
        process = LocalProcess(delegate: self, dispatchQueue: .main)
        window.title = "Claude CLI · \(title)"
        window.minSize = NSSize(width: 760, height: 500)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let accountLabel = NSTextField(labelWithString: title)
        accountLabel.font = .boldSystemFont(ofSize: 16)
        let folder = NSTextField(labelWithString: "작업 폴더 · \(workspace.path)")
        folder.font = .systemFont(ofSize: 11)
        folder.textColor = .secondaryLabelColor
        folder.isSelectable = true
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [accountLabel, folder, terminalView, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            terminalView.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            terminalView.heightAnchor.constraint(greaterThanOrEqualToConstant: 350)
        ])
        window.contentView = content
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    var isRunning: Bool { process?.running == true }

    func start() throws {
        let environment = ClaudeTerminalConfiguration.environment(configDirectory: configDirectory)
            .map { "\($0.key)=\($0.value)" }
        process?.startProcess(executable: executable.path, args: [], environment: environment,
                              currentDirectory: workspace.path)
        guard process?.running == true else { throw ClaudeTerminalError.launchFailed }
        show()
    }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(terminalView)
        NSApp.activate(ignoringOtherApps: true)
    }

    override func close() {
        finish()
        super.close()
    }

    func windowWillClose(_ notification: Notification) { finish() }

    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        if process?.running == true { process?.terminate() }
        process = nil
        terminalView.terminalDelegate = nil
        onClose()
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        status.stringValue = "CLI가 종료됐습니다. 창을 닫고 다시 열 수 있습니다."
    }
    func dataReceived(slice: ArraySlice<UInt8>) { terminalView.feed(byteArray: slice) }
    func getWindowSize() -> winsize {
        let terminal = terminalView.getTerminal()
        return winsize(ws_row: UInt16(clamping: terminal.rows), ws_col: UInt16(clamping: terminal.cols),
                       ws_xpixel: 0, ws_ypixel: 0)
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { process?.send(data: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard let process, process.running else { return }
        var size = getWindowSize()
        _ = ioctl(process.childfd, TIOCSWINSZ, &size)
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), url.scheme == "https",
              url.user == nil, url.password == nil else { return }
        NSWorkspace.shared.open(url)
    }
}
