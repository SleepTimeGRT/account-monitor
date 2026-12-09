import Foundation

/// A bounded text terminal, used to read the current CLI screen rather than its redraw history.
/// Unsupported screen-changing controls fail closed; formatting and terminal queries carry no text.
enum CLIUsageTerminalScreen {
    static func render(_ input: String, rows: Int = 60, columns: Int = 160) throws -> String {
        guard (1...200).contains(rows), (1...400).contains(columns), input.utf8.count <= 2_097_152 else { throw unsupported }
        var renderer = Renderer(rows: rows, columns: columns)
        return try renderer.render(input)
    }
    private static var unsupported: ClaudeCLIUsageError { .unsupportedScreen }

    private struct Buffer {
        var cells: [[String]]
        var row = 0
        var column = 0
        var saved = (row: 0, column: 0)
        var top = 0
        var bottom: Int
        var wrapPending = false
        var autoWrap = true
        var rows: Int { cells.count }
        var columns: Int { cells[0].count }
        init(rows: Int, columns: Int) {
            cells = Array(repeating: Array(repeating: " ", count: columns), count: rows)
            bottom = rows - 1
        }
        mutating func move(row: Int? = nil, column: Int? = nil) {
            if let row { self.row = min(max(row, 0), rows - 1) }
            if let column { self.column = min(max(column, 0), columns - 1) }
            wrapPending = false
        }
        mutating func scroll(up: Bool, count: Int = 1) {
            for _ in 0..<min(count, bottom - top + 1) {
                if up { cells.remove(at: top); cells.insert(Array(repeating: " ", count: columns), at: bottom) }
                else { cells.remove(at: bottom); cells.insert(Array(repeating: " ", count: columns), at: top) }
            }
        }
        mutating func lineFeed() {
            if row == bottom { scroll(up: true) } else { row = min(row + 1, rows - 1) }
            wrapPending = false
        }
        mutating func write(_ scalar: Unicode.Scalar) {
            let category = scalar.properties.generalCategory
            if category == .nonspacingMark || category == .enclosingMark || scalar.value == 0xFE0F {
                let previous = wrapPending ? column : max(column - 1, 0)
                cells[row][previous] += String(scalar)
                return
            }
            let value = scalar.value
            let width = (0x1100...0x115F).contains(value) || (0x2E80...0xA4CF).contains(value) || (0xAC00...0xD7A3).contains(value) || (0xF900...0xFAFF).contains(value) || (0xFE10...0xFE6F).contains(value) || (0xFF01...0xFF60).contains(value) || (0x1F300...0x1FAFF).contains(value) ? 2 : 1
            if wrapPending || (width == 2 && column == columns - 1 && autoWrap) {
                column = 0; lineFeed()
            }
            cells[row][column] = String(scalar)
            if width == 2 && column + 1 < columns { cells[row][column + 1] = "" }
            if column + width >= columns { column = columns - 1; wrapPending = autoWrap }
            else { column += width }
        }
        mutating func eraseLine(_ mode: Int) throws {
            let range: ClosedRange<Int>
            switch mode { case 0: range = column...(columns - 1); case 1: range = 0...column; case 2: range = 0...(columns - 1); default: throw CLIUsageTerminalScreen.unsupported }
            for index in range { cells[row][index] = " " }
            wrapPending = false
        }
        mutating func eraseDisplay(_ mode: Int) throws {
            switch mode {
            case 0:
                try eraseLine(0)
                if row + 1 < rows { for index in (row + 1)..<rows { cells[index] = Array(repeating: " ", count: columns) } }
            case 1:
                try eraseLine(1)
                if row > 0 { for index in 0..<row { cells[index] = Array(repeating: " ", count: columns) } }
            case 2: cells = Array(repeating: Array(repeating: " ", count: columns), count: rows)
            case 3: break // Erase scrollback; this renderer keeps only the visible screen.
            default: throw CLIUsageTerminalScreen.unsupported
            }
            wrapPending = false
        }
        var text: String {
            var lines = cells.map { $0.joined().replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) }
            while lines.last == "" { lines.removeLast() }
            return lines.joined(separator: "\n")
        }
    }

    private struct Renderer {
        var screen: Buffer
        var main: Buffer?
        init(rows: Int, columns: Int) { screen = Buffer(rows: rows, columns: columns) }
        mutating func render(_ text: String) throws -> String {
            let scalars = Array(text.unicodeScalars)
            // Human-readable and style-only fixtures use ordinary newline-delimited text.
            let presentationOnly = text.replacingOccurrences(of: "\\u001B\\[[0-?]*[ -/]*m", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\u001B\\][^\\u0007]*(?:\\u0007|\\u001B\\\\)", with: "", options: .regularExpression)
                .contains("\u{1B}") == false
            var index = 0
            while index < scalars.count {
                let value = scalars[index].value
                if value == 0x1B {
                    index += 1
                    guard index < scalars.count else { throw CLIUsageTerminalScreen.unsupported }
                    switch scalars[index] {
                    case "[":
                        index += 1
                        let start = index
                        while index < scalars.count && !(0x40...0x7E).contains(scalars[index].value) { index += 1 }
                        guard index < scalars.count else { throw CLIUsageTerminalScreen.unsupported }
                        try csi(String(String.UnicodeScalarView(scalars[start..<index])), final: scalars[index])
                    case "]":
                        index += 1
                        var terminated = false
                        while index < scalars.count {
                            if scalars[index].value == 7 { terminated = true; break }
                            if scalars[index].value == 0x1B, index + 1 < scalars.count, scalars[index + 1] == "\\" { index += 1; terminated = true; break }
                            index += 1
                        }
                        guard terminated else { throw CLIUsageTerminalScreen.unsupported }
                    case "7": screen.saved = (screen.row, screen.column)
                    case "8": screen.move(row: screen.saved.row, column: screen.saved.column)
                    case "D": screen.lineFeed()
                    case "E": screen.move(column: 0); screen.lineFeed()
                    case "M":
                        if screen.row == screen.top { screen.scroll(up: false) } else { screen.move(row: screen.row - 1) }
                    case "c": screen = Buffer(rows: screen.rows, columns: screen.columns); main = nil
                    case "(":
                        index += 1
                        guard index < scalars.count, scalars[index] == "B" else { throw CLIUsageTerminalScreen.unsupported }
                    case "=", ">", "\\": break
                    default: throw CLIUsageTerminalScreen.unsupported
                    }
                } else {
                    switch value {
                    case 0, 7, 0x0F: break
                    case 8: screen.move(column: screen.column - 1)
                    case 9: screen.move(column: ((screen.column / 8) + 1) * 8)
                    case 10, 11, 12:
                        if presentationOnly { screen.move(column: 0) }
                        screen.lineFeed()
                    case 13: screen.move(column: 0)
                    case 0...31, 127...159: throw CLIUsageTerminalScreen.unsupported
                    default: screen.write(scalars[index])
                    }
                }
                index += 1
            }
            return screen.text
        }
        mutating func csi(_ parameters: String, final: Unicode.Scalar) throws {
            let prefix = parameters.first.map { "?<>=!".contains($0) ? String($0) : "" } ?? ""
            if final == "m" || final == "q" || final == "c" || final == "n" || (final == "u" && !prefix.isEmpty) { return }
            let body = prefix.isEmpty ? parameters : String(parameters.dropFirst())
            let pieces = body.split(separator: ";", omittingEmptySubsequences: false)
            let numbers = try pieces.map { piece -> Int in
                if piece.isEmpty { return 0 }
                guard let value = Int(piece), (0...1_000_000).contains(value) else { throw CLIUsageTerminalScreen.unsupported }
                return value
            }
            let first = numbers.first ?? 0
            let count = max(first, 1)
            if final == "h" || final == "l" {
                guard prefix == "?" else { throw CLIUsageTerminalScreen.unsupported }
                for mode in numbers {
                    switch mode {
                    case 47, 1047, 1049:
                        if final == "h", main == nil { main = screen; screen = Buffer(rows: screen.rows, columns: screen.columns) }
                        else if final == "l", let saved = main { screen = saved; main = nil }
                    case 7: screen.autoWrap = final == "h"
                    case 1, 5, 12, 25, 1000, 1002, 1003, 1004, 1006, 2004, 2026, 2031: break
                    default: throw CLIUsageTerminalScreen.unsupported
                    }
                }
                return
            }
            guard prefix.isEmpty else { throw CLIUsageTerminalScreen.unsupported }
            switch final {
            case "A": screen.move(row: screen.row - count)
            case "B", "e": screen.move(row: screen.row + count)
            case "C", "a": screen.move(column: screen.column + count)
            case "D": screen.move(column: screen.column - count)
            case "E": screen.move(row: screen.row + count, column: 0)
            case "F": screen.move(row: screen.row - count, column: 0)
            case "G", "`": screen.move(column: count - 1)
            case "d": screen.move(row: count - 1)
            case "H", "f": screen.move(row: count - 1, column: max(numbers.count > 1 ? numbers[1] : 1, 1) - 1)
            case "J": try screen.eraseDisplay(first)
            case "K": try screen.eraseLine(first)
            case "s": screen.saved = (screen.row, screen.column)
            case "u": screen.move(row: screen.saved.row, column: screen.saved.column)
            case "r":
                let top = count - 1
                let bottom = numbers.count > 1 && numbers[1] > 0 ? numbers[1] - 1 : screen.rows - 1
                guard top < bottom, bottom < screen.rows else { throw CLIUsageTerminalScreen.unsupported }
                screen.top = top; screen.bottom = bottom; screen.move(row: 0, column: 0)
            case "S": screen.scroll(up: true, count: count)
            case "T": screen.scroll(up: false, count: count)
            case "@":
                let count = min(count, screen.columns - screen.column)
                screen.cells[screen.row].insert(contentsOf: Array(repeating: " ", count: count), at: screen.column)
                screen.cells[screen.row].removeLast(count)
            case "P":
                let count = min(count, screen.columns - screen.column)
                screen.cells[screen.row].removeSubrange(screen.column..<(screen.column + count))
                screen.cells[screen.row].append(contentsOf: Array(repeating: " ", count: count))
            case "X":
                for column in screen.column..<min(screen.column + count, screen.columns) { screen.cells[screen.row][column] = " " }
            default: throw CLIUsageTerminalScreen.unsupported
            }
        }
    }
}
