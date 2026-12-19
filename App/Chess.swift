import SwiftUI
import AVFoundation
import AudioToolbox
import UIKit

// MARK: - Шахматная модель

private enum ChessColor: Int, Hashable, Sendable {
    case white = 1
    case black = -1
    var opposite: ChessColor { self == .white ? .black : .white }
}

private enum ChessKind: String, Hashable, Sendable {
    case king, queen, rook, bishop, knight, pawn
    var value: Int {
        switch self {
        case .king: 20_000
        case .queen: 900
        case .rook: 500
        case .bishop: 330
        case .knight: 320
        case .pawn: 100
        }
    }
}

private struct ChessPiece: Equatable, Sendable {
    var id: UUID = UUID()
    var kind: ChessKind
    var color: ChessColor

    var symbol: String {
        switch (color, kind) {
        case (.white,.king): "♔"
        case (.white,.queen): "♕"
        case (.white,.rook): "♖"
        case (.white,.bishop): "♗"
        case (.white,.knight): "♘"
        case (.white,.pawn): "♙"
        case (.black,.king): "♚"
        case (.black,.queen): "♛"
        case (.black,.rook): "♜"
        case (.black,.bishop): "♝"
        case (.black,.knight): "♞"
        case (.black,.pawn): "♟︎"
        }
    }
}

private struct ChessMove: Equatable, Hashable, Sendable {
    var from: Int
    var to: Int
    var promotion: ChessKind? = nil
    var enPassant = false
    var castle = false
}

private struct ChessPosition: Equatable, Sendable {
    var board: [ChessPiece?]
    var turn: ChessColor = .white
    var wk = true, wq = true, bk = true, bq = true
    var enPassant: Int? = nil
    var halfmove = 0
    var fullmove = 1

    static let initial: ChessPosition = {
        var board = Array<ChessPiece?>(repeating: nil, count: 64)
        let back: [ChessKind] = [.rook,.knight,.bishop,.queen,.king,.bishop,.knight,.rook]
        for file in 0..<8 {
            board[file] = ChessPiece(kind: back[file], color: .black)
            board[8 + file] = ChessPiece(kind: .pawn, color: .black)
            board[48 + file] = ChessPiece(kind: .pawn, color: .white)
            board[56 + file] = ChessPiece(kind: back[file], color: .white)
        }
        return ChessPosition(board: board)
    }()

    func piece(at index: Int) -> ChessPiece? {
        (0..<64).contains(index) ? board[index] : nil
    }

    func kingSquare(_ color: ChessColor) -> Int? {
        board.firstIndex(where: { $0?.kind == .king && $0?.color == color })
    }

    func isAttacked(_ target: Int, by color: ChessColor) -> Bool {
        let targetRow = target / 8, targetFile = target % 8
        for from in 0..<64 {
            guard let piece = board[from], piece.color == color else { continue }
            let row = from / 8, file = from % 8
            let dr = targetRow - row, df = targetFile - file
            switch piece.kind {
            case .pawn:
                let step = color == .white ? -1 : 1
                if dr == step && abs(df) == 1 { return true }
            case .knight:
                if (abs(dr) == 2 && abs(df) == 1) || (abs(dr) == 1 && abs(df) == 2) { return true }
            case .king:
                if max(abs(dr), abs(df)) == 1 { return true }
            case .bishop, .rook, .queen:
                let diagonal = abs(dr) == abs(df) && dr != 0
                let straight = (dr == 0) != (df == 0)
                // Ферзь атакует только по прямой или диагонали. Раньше для ферзя
                // условие было без проверки геометрии: при невыравненной цели
                // цикл продолжался за пределами доски и приводил к падению приложения.
                let allowed = (piece.kind == .queen && (diagonal || straight))
                    || (piece.kind == .bishop && diagonal)
                    || (piece.kind == .rook && straight)
                guard allowed else { continue }
                let stepRow = dr == 0 ? 0 : (dr > 0 ? 1 : -1)
                let stepFile = df == 0 ? 0 : (df > 0 ? 1 : -1)
                var r = row + stepRow, f = file + stepFile
                var clear = true
                while r != targetRow || f != targetFile {
                    // Защитная проверка не даёт ошибке направления когда-либо
                    // превратиться в обращение к индексу вне массива доски.
                    guard (0..<8).contains(r), (0..<8).contains(f) else {
                        clear = false
                        break
                    }
                    if board[r * 8 + f] != nil { clear = false; break }
                    r += stepRow
                    f += stepFile
                }
                if clear { return true }
            }
        }
        return false
    }

    func inCheck(_ color: ChessColor) -> Bool {
        guard let king = kingSquare(color) else { return true }
        return isAttacked(king, by: color.opposite)
    }

    func pseudoMoves() -> [ChessMove] {
        var result: [ChessMove] = []
        func add(_ from: Int, _ to: Int, promotion: ChessKind? = nil, ep: Bool = false, castle: Bool = false) {
            guard (0..<64).contains(to), board[to]?.color != turn, board[to]?.kind != .king else { return }
            result.append(ChessMove(from: from, to: to, promotion: promotion, enPassant: ep, castle: castle))
        }

        for from in 0..<64 {
            guard let piece = board[from], piece.color == turn else { continue }
            let row = from / 8, file = from % 8
            switch piece.kind {
            case .pawn:
                let step = turn == .white ? -1 : 1
                let start = turn == .white ? 6 : 1
                let last = turn == .white ? 0 : 7
                let nextRow = row + step
                if (0..<8).contains(nextRow), board[nextRow * 8 + file] == nil {
                    if nextRow == last {
                        for promotion in [ChessKind.queen,.rook,.bishop,.knight] { add(from, nextRow * 8 + file, promotion: promotion) }
                    } else {
                        add(from, nextRow * 8 + file)
                        let doubleRow = nextRow + step
                        if row == start, board[doubleRow * 8 + file] == nil { add(from, doubleRow * 8 + file) }
                    }
                }
                for deltaFile in [-1, 1] {
                    let nextFile = file + deltaFile, nextRank = row + step
                    guard (0..<8).contains(nextFile), (0..<8).contains(nextRank) else { continue }
                    let to = nextRank * 8 + nextFile
                    if board[to]?.color == turn.opposite {
                        if nextRank == last {
                            for promotion in [ChessKind.queen,.rook,.bishop,.knight] { add(from, to, promotion: promotion) }
                        } else { add(from, to) }
                    } else if enPassant == to, board[to] == nil {
                        let capturedPawnSquare = to + (turn == .white ? 8 : -8)
                        if board[capturedPawnSquare]?.kind == .pawn && board[capturedPawnSquare]?.color == turn.opposite {
                            add(from, to, ep: true)
                        }
                    }
                }
            case .knight:
                for (dr, df) in [(2,1),(2,-1),(-2,1),(-2,-1),(1,2),(1,-2),(-1,2),(-1,-2)] {
                    let r = row + dr, f = file + df
                    if (0..<8).contains(r), (0..<8).contains(f) { add(from, r * 8 + f) }
                }
            case .king:
                for dr in -1...1 {
                    for df in -1...1 where dr != 0 || df != 0 {
                        let r = row + dr, f = file + df
                        if (0..<8).contains(r), (0..<8).contains(f) { add(from, r * 8 + f) }
                    }
                }
                let home = turn == .white ? 60 : 4
                let rights = turn == .white ? (wk, wq) : (bk, bq)
                let rookAtKingSide = board[home + 3]?.kind == .rook && board[home + 3]?.color == turn
                let rookAtQueenSide = board[home - 4]?.kind == .rook && board[home - 4]?.color == turn
                if from == home && !inCheck(turn) {
                    if rights.0 && rookAtKingSide && board[home + 1] == nil && board[home + 2] == nil
                        && !isAttacked(home + 1, by: turn.opposite) && !isAttacked(home + 2, by: turn.opposite) {
                        add(from, home + 2, castle: true)
                    }
                    if rights.1 && rookAtQueenSide && board[home - 1] == nil && board[home - 2] == nil && board[home - 3] == nil
                        && !isAttacked(home - 1, by: turn.opposite) && !isAttacked(home - 2, by: turn.opposite) {
                        add(from, home - 2, castle: true)
                    }
                }
            case .bishop, .rook, .queen:
                var directions: [(Int, Int)] = []
                if piece.kind != .rook { directions += [(1,1),(1,-1),(-1,1),(-1,-1)] }
                if piece.kind != .bishop { directions += [(1,0),(-1,0),(0,1),(0,-1)] }
                for (dr, df) in directions {
                    var r = row + dr, f = file + df
                    while (0..<8).contains(r), (0..<8).contains(f) {
                        let to = r * 8 + f
                        if board[to]?.color == turn { break }
                        add(from, to)
                        if board[to] != nil { break }
                        r += dr; f += df
                    }
                }
            }
        }
        return result
    }

    func legalMoves() -> [ChessMove] {
        pseudoMoves().filter { !applying($0).inCheck(turn) }
    }

    func applying(_ move: ChessMove) -> ChessPosition {
        var next = self
        let moving = board[move.from]
        let captured = board[move.to]
        next.board[move.from] = nil

        if move.enPassant {
            next.board[move.to + (turn == .white ? 8 : -8)] = nil
        }
        if move.castle {
            let rookFrom = move.to > move.from ? move.from + 3 : move.from - 4
            let rookTo = move.to > move.from ? move.from + 1 : move.from - 1
            next.board[rookTo] = next.board[rookFrom]
            next.board[rookFrom] = nil
        }
        if let moving {
            next.board[move.to] = ChessPiece(id: moving.id, kind: move.promotion ?? moving.kind, color: moving.color)
        }

        if moving?.kind == .king {
            if turn == .white { next.wk = false; next.wq = false }
            else { next.bk = false; next.bq = false }
        }
        if move.from == 63 || move.to == 63 { next.wk = false }
        if move.from == 56 || move.to == 56 { next.wq = false }
        if move.from == 7 || move.to == 7 { next.bk = false }
        if move.from == 0 || move.to == 0 { next.bq = false }

        next.enPassant = moving?.kind == .pawn && abs(move.to - move.from) == 16 ? (move.to + move.from) / 2 : nil
        next.halfmove = moving?.kind == .pawn || captured != nil || move.enPassant ? 0 : halfmove + 1
        if turn == .black { next.fullmove += 1 }
        next.turn = turn.opposite
        return next
    }

    func isInsufficientMaterial() -> Bool {
        let pieces = board.compactMap { $0 }.filter { $0.kind != .king }
        if pieces.isEmpty { return true }
        if pieces.count == 1 && (pieces[0].kind == .bishop || pieces[0].kind == .knight) { return true }
        if pieces.allSatisfy({ $0.kind == .bishop }) {
            let squareColors = board.enumerated().compactMap { index, piece -> Int? in
                guard let piece, piece.kind == .bishop else { return nil }
                return (index / 8 + index % 8) % 2
            }
            return Set(squareColors).count <= 1
        }
        return false
    }

    /// Ключ позиции для правила троекратного повторения: идентичность фигур,
    /// сторона хода, права рокировки и доступность взятия на проходе.
    /// UUID фигур и счётчики ходов намеренно не участвуют.
    var repetitionKey: String {
        let pieces = board.map { piece -> String in
            guard let piece else { return "." }
            let letter: String
            switch piece.kind {
            case .king: letter = "k"
            case .queen: letter = "q"
            case .rook: letter = "r"
            case .bishop: letter = "b"
            case .knight: letter = "n"
            case .pawn: letter = "p"
            }
            return piece.color == .white ? letter.uppercased() : letter
        }.joined()
        let rights = [wk ? "K" : "", wq ? "Q" : "", bk ? "k" : "", bq ? "q" : ""].joined()
        // По правилам повторения поле en-passant учитывается только тогда,
        // когда взятие на проходе действительно доступно легальным ходом.
        let legalEnPassant = enPassant != nil && legalMoves().contains(where: \.enPassant) ? enPassant : nil
        return pieces + (turn == .white ? " w " : " b ") + (rights.isEmpty ? "-" : rights) + " " + (legalEnPassant.map(String.init) ?? "-")
    }

    func status(using legal: [ChessMove], repetitionCount: Int = 1) -> String {
        if legal.isEmpty {
            return inCheck(turn) ? (turn == .white ? "Мат. Победили чёрные" : "Мат. Победили белые") : "Пат — ничья"
        }
        if repetitionCount >= 3 { return "Ничья: троекратное повторение позиции" }
        if halfmove >= 100 { return "Ничья по правилу 50 ходов" }
        if isInsufficientMaterial() { return "Ничья: недостаточно материала" }
        return inCheck(turn) ? "Шах! Ход \(turn == .white ? "белых" : "чёрных")" : "Ход \(turn == .white ? "белых" : "чёрных")"
    }
}

// MARK: - Компактный шахматный движок

private enum ChessEngine {
    static func bestMove(in position: ChessPosition, level: Int) -> ChessMove? {
        let moves = position.legalMoves()
        guard !moves.isEmpty else { return nil }
        if level == 1 { return moves.randomElement() }

        // Ограниченный бюджет узлов защищает старые iPhone от долгого синхронного поиска.
        let safeLevel = min(10, max(1, level))
        let depths = [0,1,1,1,2,2,2,3,3,3,4]
        let budgets = [0,45,75,120,190,300,480,760,1_150,1_700,2_500]
        let depth = depths[safeLevel]
        let budget = budgets[safeLevel]
        var scored: [(ChessMove, Int)] = []
        let rootMoves = ordered(moves, in: position)
        // Бюджет распределяется между всеми ходами корневой позиции: даже при
        // ограничении времени бот сравнивает варианты, а не останавливается на первом.
        let perMoveBudget = max(1, budget / max(1, rootMoves.count))

        for move in rootMoves {
            guard !Task.isCancelled else { break }
            let next = position.applying(move)
            var branchNodes = 0
            let score = -search(next, depth: depth - 1, alpha: -30_000, beta: 30_000,
                                nodes: &branchNodes, budget: perMoveBudget)
            scored.append((move, score))
        }
        if Task.isCancelled { return nil }
        scored.sort { $0.1 > $1.1 }
        guard let best = scored.first else { return moves.randomElement() }
        if safeLevel <= 3, scored.count > 1 {
            let chance = safeLevel == 2 ? 42 : 25
            if Int.random(in: 0..<100) < chance {
                return scored[min(scored.count - 1, Int.random(in: 1...min(3, scored.count - 1)))].0
            }
        }
        if safeLevel <= 6, scored.count > 2, Int.random(in: 0..<100) < 8 {
            return scored[Int.random(in: 1...min(2, scored.count - 1))].0
        }
        return best.0
    }

    private static func search(_ position: ChessPosition, depth: Int, alpha: Int, beta: Int, nodes: inout Int, budget: Int) -> Int {
        nodes += 1
        if Task.isCancelled || nodes >= budget || depth <= 0 { return evaluate(position) }
        let moves = ordered(position.legalMoves(), in: position)
        if moves.isEmpty { return position.inCheck(position.turn) ? -25_000 - depth : 0 }
        var best = alpha
        for move in moves {
            if Task.isCancelled { break }
            let score = -search(position.applying(move), depth: depth - 1, alpha: -beta, beta: -best, nodes: &nodes, budget: budget)
            if score > best { best = score }
            if best >= beta || nodes >= budget { break }
        }
        return best
    }

    private static func ordered(_ moves: [ChessMove], in position: ChessPosition) -> [ChessMove] {
        moves.sorted { lhs, rhs in
            let left = (position.board[lhs.to]?.kind.value ?? 0) * 10 - (position.board[lhs.from]?.kind.value ?? 0) + (lhs.promotion?.value ?? 0)
            let right = (position.board[rhs.to]?.kind.value ?? 0) * 10 - (position.board[rhs.from]?.kind.value ?? 0) + (rhs.promotion?.value ?? 0)
            return left > right
        }
    }

    private static func evaluate(_ position: ChessPosition) -> Int {
        var score = 0
        for index in 0..<64 {
            guard let piece = position.board[index] else { continue }
            let row = index / 8, file = index % 8
            var value = piece.kind.value
            let center = 7 - (abs(3 - row) + abs(3 - file))
            if piece.kind == .pawn { value += (piece.color == .white ? 6 - row : row - 1) * 7 + center * 2 }
            if piece.kind == .knight || piece.kind == .bishop { value += center * 5 }
            if piece.kind == .king && position.fullmove > 15 { value += center * 2 }
            score += piece.color == .white ? value : -value
        }
        return position.turn == .white ? score : -score
    }
}

// MARK: - Звук

@MainActor private final class ChessAudio: ObservableObject {
    @Published var musicEnabled = true
    @Published var soundsEnabled = true
    private var player: AVAudioPlayer?

    func start() {
        guard musicEnabled else { return }
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        if player == nil, let url = Bundle.main.url(forResource: "chess_ambient", withExtension: "m4a") {
            player = try? AVAudioPlayer(contentsOf: url)
            player?.numberOfLoops = -1
            player?.volume = 0.20
            player?.prepareToPlay()
        }
        player?.play()
    }

    func stop() {
        player?.pause()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
    func updateMusic() { musicEnabled ? start() : stop() }
    func move() { if soundsEnabled { AudioServicesPlaySystemSound(1104) } }
    func capture() { if soundsEnabled { AudioServicesPlaySystemSound(1054) } }
}

// MARK: - Внешний вид

private enum ChessBoardTheme: String, CaseIterable, Identifiable {
    case classic = "Классическая"
    case forest = "Лесная"
    case ocean = "Океан"
    case lavender = "Лавандовая"
    case midnight = "Ночная"
    var id: String { rawValue }

    var light: Color {
        switch self {
        case .classic: Color(red: 0.93, green: 0.85, blue: 0.72)
        case .forest: Color(red: 0.83, green: 0.88, blue: 0.76)
        case .ocean: Color(red: 0.78, green: 0.88, blue: 0.92)
        case .lavender: Color(red: 0.91, green: 0.86, blue: 0.95)
        case .midnight: Color(red: 0.66, green: 0.69, blue: 0.77)
        }
    }
    var dark: Color {
        switch self {
        case .classic: Color(red: 0.58, green: 0.39, blue: 0.25)
        case .forest: Color(red: 0.28, green: 0.45, blue: 0.32)
        case .ocean: Color(red: 0.20, green: 0.43, blue: 0.57)
        case .lavender: Color(red: 0.48, green: 0.36, blue: 0.60)
        case .midnight: Color(red: 0.20, green: 0.23, blue: 0.34)
        }
    }
}

private enum ChessPieceStyle: String, CaseIterable, Identifiable {
    case ivory = "Слоновая кость"
    case marble = "Мрамор"
    case bronze = "Бронза"
    case modern = "Современный"
    var id: String { rawValue }

    func gradient(for color: ChessColor) -> LinearGradient {
        let colors: [Color]
        switch (self, color) {
        case (.ivory, .white): colors = [Color.white, Color(red: 0.80, green: 0.78, blue: 0.72), Color.white]
        case (.ivory, .black): colors = [Color(red: 0.38, green: 0.40, blue: 0.45), Color(red: 0.08, green: 0.09, blue: 0.12), Color(red: 0.30, green: 0.31, blue: 0.35)]
        case (.marble, .white): colors = [Color(red: 0.98, green: 0.96, blue: 0.91), Color(red: 0.72, green: 0.75, blue: 0.80), Color.white]
        case (.marble, .black): colors = [Color(red: 0.58, green: 0.63, blue: 0.71), Color(red: 0.13, green: 0.16, blue: 0.22), Color(red: 0.39, green: 0.42, blue: 0.49)]
        case (.bronze, .white): colors = [Color(red: 1.0, green: 0.88, blue: 0.63), Color(red: 0.68, green: 0.45, blue: 0.20), Color(red: 0.98, green: 0.79, blue: 0.45)]
        case (.bronze, .black): colors = [Color(red: 0.75, green: 0.57, blue: 0.36), Color(red: 0.20, green: 0.12, blue: 0.08), Color(red: 0.50, green: 0.31, blue: 0.16)]
        case (.modern, .white): colors = [Color.white, Color(red: 0.76, green: 0.85, blue: 0.95), Color(red: 0.91, green: 0.95, blue: 1.0)]
        case (.modern, .black): colors = [Color(red: 0.43, green: 0.60, blue: 0.80), Color(red: 0.04, green: 0.12, blue: 0.22), Color(red: 0.24, green: 0.36, blue: 0.51)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct ChessPieceSilhouette: Shape {
    let kind: ChessKind

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        }
        func base() {
            path.move(to: pt(0.14, 0.91))
            path.addQuadCurve(to: pt(0.86, 0.91), control: pt(0.50, 1.00))
            path.addLine(to: pt(0.82, 0.84))
            path.addQuadCurve(to: pt(0.72, 0.80), control: pt(0.79, 0.80))
            path.addLine(to: pt(0.28, 0.80))
            path.addQuadCurve(to: pt(0.18, 0.84), control: pt(0.21, 0.80))
            path.closeSubpath()
            path.addRoundedRect(in: CGRect(x: rect.minX + rect.width * 0.22,
                                           y: rect.minY + rect.height * 0.75,
                                           width: rect.width * 0.56,
                                           height: rect.height * 0.08),
                                cornerSize: CGSize(width: rect.width * 0.06, height: rect.height * 0.04))
        }
        base()

        switch kind {
        case .pawn:
            path.move(to: pt(0.34, 0.77))
            path.addCurve(to: pt(0.42, 0.48), control1: pt(0.29, 0.69), control2: pt(0.38, 0.55))
            path.addQuadCurve(to: pt(0.58, 0.48), control: pt(0.50, 0.43))
            path.addCurve(to: pt(0.66, 0.77), control1: pt(0.62, 0.55), control2: pt(0.71, 0.69))
            path.closeSubpath()
            path.addEllipse(in: CGRect(x: rect.minX + rect.width * 0.36,
                                       y: rect.minY + rect.height * 0.12,
                                       width: rect.width * 0.28,
                                       height: rect.height * 0.28))

        case .rook:
            path.move(to: pt(0.27, 0.78)); path.addLine(to: pt(0.31, 0.31))
            path.addLine(to: pt(0.69, 0.31)); path.addLine(to: pt(0.73, 0.78)); path.closeSubpath()
            path.addRoundedRect(in: CGRect(x: rect.minX + rect.width * 0.24,
                                           y: rect.minY + rect.height * 0.18,
                                           width: rect.width * 0.52,
                                           height: rect.height * 0.17),
                                cornerSize: CGSize(width: rect.width * 0.035, height: rect.height * 0.035))
            for x in [CGFloat(0.27), CGFloat(0.43), CGFloat(0.59), CGFloat(0.75)] {
                path.addRoundedRect(in: CGRect(x: rect.minX + rect.width * (x - 0.035),
                                               y: rect.minY + rect.height * 0.10,
                                               width: rect.width * 0.07,
                                               height: rect.height * 0.12),
                                    cornerSize: CGSize(width: rect.width * 0.015, height: rect.height * 0.015))
            }

        case .bishop:
            path.move(to: pt(0.30, 0.78))
            path.addCurve(to: pt(0.43, 0.35), control1: pt(0.32, 0.60), control2: pt(0.38, 0.43))
            path.addQuadCurve(to: pt(0.50, 0.16), control: pt(0.50, 0.27))
            path.addQuadCurve(to: pt(0.57, 0.35), control: pt(0.50, 0.27))
            path.addCurve(to: pt(0.70, 0.78), control1: pt(0.62, 0.43), control2: pt(0.68, 0.60))
            path.closeSubpath()
            path.addEllipse(in: CGRect(x: rect.minX + rect.width * 0.42,
                                       y: rect.minY + rect.height * 0.08,
                                       width: rect.width * 0.16,
                                       height: rect.height * 0.15))
            path.move(to: pt(0.49, 0.25)); path.addLine(to: pt(0.57, 0.35))
            path.addLine(to: pt(0.50, 0.43)); path.addLine(to: pt(0.44, 0.35)); path.closeSubpath()

        case .queen:
            path.move(to: pt(0.29, 0.78))
            path.addCurve(to: pt(0.36, 0.48), control1: pt(0.28, 0.68), control2: pt(0.33, 0.56))
            path.addLine(to: pt(0.30, 0.29)); path.addLine(to: pt(0.42, 0.39))
            path.addLine(to: pt(0.50, 0.20)); path.addLine(to: pt(0.58, 0.39))
            path.addLine(to: pt(0.70, 0.29)); path.addLine(to: pt(0.64, 0.48))
            path.addCurve(to: pt(0.71, 0.78), control1: pt(0.67, 0.56), control2: pt(0.72, 0.68))
            path.closeSubpath()
            for x in [CGFloat(0.30), CGFloat(0.50), CGFloat(0.70)] {
                path.addEllipse(in: CGRect(x: rect.minX + rect.width * (x - 0.055),
                                           y: rect.minY + rect.height * (x == 0.50 ? 0.08 : 0.17),
                                           width: rect.width * 0.11,
                                           height: rect.height * 0.11))
            }

        case .king:
            path.move(to: pt(0.28, 0.78))
            path.addCurve(to: pt(0.38, 0.48), control1: pt(0.28, 0.67), control2: pt(0.34, 0.56))
            path.addLine(to: pt(0.40, 0.34)); path.addLine(to: pt(0.60, 0.34))
            path.addLine(to: pt(0.62, 0.48))
            path.addCurve(to: pt(0.72, 0.78), control1: pt(0.66, 0.56), control2: pt(0.72, 0.67))
            path.closeSubpath()
            path.addRoundedRect(in: CGRect(x: rect.minX + rect.width * 0.44,
                                           y: rect.minY + rect.height * 0.11,
                                           width: rect.width * 0.12,
                                           height: rect.height * 0.29),
                                cornerSize: CGSize(width: rect.width * 0.025, height: rect.height * 0.025))
            path.addRoundedRect(in: CGRect(x: rect.minX + rect.width * 0.34,
                                           y: rect.minY + rect.height * 0.18,
                                           width: rect.width * 0.32,
                                           height: rect.height * 0.10),
                                cornerSize: CGSize(width: rect.width * 0.025, height: rect.height * 0.025))

        case .knight:
            path.move(to: pt(0.25, 0.79))
            path.addCurve(to: pt(0.30, 0.48), control1: pt(0.22, 0.68), control2: pt(0.20, 0.56))
            path.addCurve(to: pt(0.43, 0.22), control1: pt(0.29, 0.34), control2: pt(0.34, 0.23))
            path.addLine(to: pt(0.40, 0.07)); path.addLine(to: pt(0.58, 0.17))
            path.addQuadCurve(to: pt(0.78, 0.42), control: pt(0.77, 0.22))
            path.addLine(to: pt(0.68, 0.50)); path.addLine(to: pt(0.70, 0.79)); path.closeSubpath()
            path.addEllipse(in: CGRect(x: rect.minX + rect.width * 0.54,
                                       y: rect.minY + rect.height * 0.27,
                                       width: rect.width * 0.055,
                                       height: rect.height * 0.055))
        }
        return path
    }
}

private struct ChessPieceView: View {
    let piece: ChessPiece
    let style: ChessPieceStyle
    var isSmall = false

    private var silhouette: ChessPieceSilhouette { ChessPieceSilhouette(kind: piece.kind) }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                silhouette
                    .fill(style.gradient(for: piece.color))
                    .overlay {
                        silhouette.stroke(
                            LinearGradient(
                                colors: piece.color == .white
                                    ? [Color.white.opacity(0.98), Color(red: 0.44, green: 0.35, blue: 0.23).opacity(0.92), Color.white.opacity(0.72)]
                                    : [Color.white.opacity(0.80), Color.black.opacity(0.92), Color(red: 0.40, green: 0.50, blue: 0.68).opacity(0.85)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            lineWidth: isSmall ? 0.9 : 1.35
                        )
                    }
                    .overlay {
                        LinearGradient(colors: [.white.opacity(piece.color == .white ? 0.68 : 0.46), .white.opacity(0.03), .black.opacity(0.48)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            .mask(silhouette)
                    }
                    .overlay {
                        RadialGradient(colors: [.white.opacity(piece.color == .white ? 0.32 : 0.22), .clear], center: UnitPoint(x: 0.30, y: 0.16), startRadius: 0, endRadius: size.width * 0.60)
                            .mask(silhouette)
                    }
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(piece.color == .white ? 0.78 : 0.52))
                            .frame(width: max(1.4, size.width * 0.065), height: size.height * 0.40)
                            .blur(radius: isSmall ? 0.25 : 0.55)
                            .offset(x: size.width * 0.245, y: -size.height * 0.10)
                            .mask(silhouette)
                    }
                    .shadow(color: .black.opacity(piece.color == .white ? 0.62 : 0.84), radius: isSmall ? 2 : 5, x: 0, y: isSmall ? 1.5 : 4)
                    .shadow(color: piece.color == .white ? .white.opacity(0.34) : .blue.opacity(0.30), radius: isSmall ? 1.4 : 3.2, x: -1, y: -1)
            }
            .padding(isSmall ? 3 : 1.5)
        }
        .accessibilityLabel("\(piece.color == .white ? "Белая" : "Чёрная") фигура: \(piece.kind.rawValue)")
    }
}

// MARK: - Экран шахмат

@MainActor struct ChessHomeView: View {
    var isActive: Bool = false
    @Environment(\.scenePhase) private var scenePhase

    @State private var position = ChessPosition.initial
    @State private var legalCache = ChessPosition.initial.legalMoves()
    @State private var history: [ChessPosition] = [.initial]
    // Ключ каждой позиции рассчитывается один раз при добавлении в историю.
    // Это не позволяет каждому обновлению SwiftUI заново генерировать все легальные ходы.
    @State private var repetitionKeys: [String] = [ChessPosition.initial.repetitionKey]
    @State private var selected: Int?
    @State private var difficulty = 5
    @State private var theme: ChessBoardTheme = .classic
    @State private var pieceStyle: ChessPieceStyle = .ivory
    @State private var playerColor: ChessColor = .white
    @State private var thinking = false
    @State private var gameStarted = false
    @State private var showWelcome = false
    @State private var promotionChoices: [ChessMove] = []
    @State private var lastMove: ChessMove?
    @State private var hintMove: ChessMove?
    @State private var moveLog: [String] = []
    @State private var botTaskID = UUID()
    @State private var botComputation: Task<Void, Never>?
    @State private var hintComputation: Task<Void, Never>?
    @State private var whiteSeconds = 600
    @State private var blackSeconds = 600
    @State private var flagFallen: ChessColor?
    @StateObject private var audio = ChessAudio()
    @Namespace private var pieceNamespace

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 8)
    private var legal: [ChessMove] { legalCache }
    private var repetitionCount: Int {
        guard let currentKey = repetitionKeys.last else { return 1 }
        return repetitionKeys.reduce(into: 0) { count, key in
            if key == currentKey { count += 1 }
        }
    }
    private var gameOver: Bool { legalCache.isEmpty || repetitionCount >= 3 || position.halfmove >= 100 || position.isInsufficientMaterial() || flagFallen != nil }
    private var humanTurn: Bool { position.turn == playerColor && !thinking && !gameOver }

    var body: some View {
        NavigationStack {
            Group {
                if gameStarted { gameContent }
                else { setupContent }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BackgroundView())
            .navigationTitle(gameStarted ? "Партия" : "Шахматы")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if gameStarted {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { leaveGame() } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("К настройкам партии")
                    }
                }
            }
            .alert("Давай улучшим стратегическое мышление", isPresented: $showWelcome) {
                Button("Поехали", role: .cancel) { }
            } message: {
                Text("Выбери уровень соперника и настрой шахматы под себя. Доска появится после нажатия «Начать игру».")
            }
            .confirmationDialog("Выбери фигуру для превращения", isPresented: Binding(
                get: { !promotionChoices.isEmpty },
                set: { if !$0 { promotionChoices = [] } }
            ), titleVisibility: .visible) {
                ForEach(promotionChoices, id: \.self) { move in
                    Button(promotionTitle(move.promotion)) { makeMove(move) }
                }
                Button("Отмена", role: .cancel) { promotionChoices = [] }
            }
            .onAppear {
                if isActive { showWelcome = true; audio.start() }
            }
            .onChange(of: isActive) { _, active in
                if active { showWelcome = true; audio.start() }
                else {
                    audio.stop()
                    botTaskID = UUID()
                    botComputation?.cancel()
                    botComputation = nil
                    hintComputation?.cancel()
                    hintComputation = nil
                    thinking = false
                }
            }
            .onDisappear {
                audio.stop()
                botTaskID = UUID()
                botComputation?.cancel()
                botComputation = nil
                hintComputation?.cancel()
                hintComputation = nil
                thinking = false
            }
            .onChange(of: audio.musicEnabled) { _, _ in audio.updateMusic() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, isActive { audio.start() }
                else if phase != .active { audio.stop() }
            }
            .task(id: gameStarted) { await runClock() }
        }
    }

    private var setupContent: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 9) {
                    Image(systemName: "crown.fill")
                        .font(.system(size: 66, weight: .medium))
                        .foregroundStyle(LinearGradient(colors: [Color.purple, Color.blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .symbolEffect(.pulse, options: .repeating)
                    Text("Давай улучшим\nстратегическое мышление")
                        .font(.title2.bold()).multilineTextAlignment(.center)
                    Text("Тренируй логику, планирование и внимание в шахматной партии.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(.top, 22)

                VStack(alignment: .leading, spacing: 14) {
                    setupPicker(title: "Сложность соперника") {
                        Picker("Сложность", selection: $difficulty) {
                            ForEach(1...10, id: \.self) { level in
                                Text("\(level) · \(difficultyName(level))").tag(level)
                            }
                        }.pickerStyle(.menu)
                    }
                    setupPicker(title: "Цвет фигур") {
                        Picker("Ваш цвет", selection: $playerColor) {
                            Text("Белые").tag(ChessColor.white)
                            Text("Чёрные").tag(ChessColor.black)
                        }.pickerStyle(.segmented)
                    }
                    setupPicker(title: "Тема доски") {
                        Picker("Тема", selection: $theme) {
                            ForEach(ChessBoardTheme.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.menu)
                    }
                    setupPicker(title: "Стиль фигур") {
                        Picker("Фигуры", selection: $pieceStyle) {
                            ForEach(ChessPieceStyle.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.menu)
                    }
                }
                .padding(16)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: $audio.musicEnabled) {
                        Label("Расслабляющая музыка", systemImage: "music.note")
                    }
                    Toggle(isOn: $audio.soundsEnabled) {
                        Label("Звуки ходов", systemImage: "waveform")
                    }
                    Text("Музыка включается при входе в шахматы и выключается, когда ты уходишь из раздела.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                Button(action: startGame) {
                    HStack(spacing: 10) {
                        Image(systemName: "play.fill")
                        Text("Начать игру")
                    }
                    .font(.headline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .foregroundStyle(.white)
                    .background(LinearGradient(colors: [Color.purple, Color(red: 0.48, green: 0.30, blue: 0.82)], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(PressScaleButtonStyle())
                .padding(.top, 2)
                Text("После запуска останутся только доска, часы и управление партией. Контроль времени — 10 минут каждому.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(18)
        }
    }

    private func setupPicker<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private var gameContent: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 9) {
                clockCard(title: "КОМПЬЮТЕР", seconds: playerColor == .white ? blackSeconds : whiteSeconds,
                          active: position.turn != playerColor && !gameOver,
                          color: playerColor.opposite)
                chessBoard
                clockCard(title: "ВЫ", seconds: playerColor == .white ? whiteSeconds : blackSeconds,
                          active: position.turn == playerColor && !gameOver,
                          color: playerColor)
                moveStatusCard
                gameControls
                if gameOver {
                    Text(flagFallen == nil ? position.status(using: legalCache, repetitionCount: repetitionCount) : "Время вышло. Победили \(flagFallen == .white ? "чёрные" : "белые")")
                        .font(.headline).foregroundStyle(.orange).multilineTextAlignment(.center)
                        .glassCard()
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var chessBoard: some View {
        let targets = Set(legalCache.lazy.filter { $0.from == selected }.map(\.to))
        return LazyVGrid(columns: columns, spacing: 0) {
            ForEach(0..<64, id: \.self) { displayIndex in
                boardSquare(displayIndex, selectedTargets: targets)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(9)
        .background {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .fill(LinearGradient(colors: [
                    Color(red: 0.55, green: 0.31, blue: 0.15),
                    Color(red: 0.24, green: 0.12, blue: 0.065),
                    Color(red: 0.46, green: 0.24, blue: 0.11),
                    Color(red: 0.18, green: 0.09, blue: 0.055)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .stroke(LinearGradient(colors: [Color.white.opacity(0.62), Color(red: 0.16, green: 0.08, blue: 0.04), Color(red: 0.82, green: 0.57, blue: 0.30).opacity(0.72)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3)
                        .padding(2)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color.black.opacity(0.58), lineWidth: 1)
                        .padding(6)
                }
        }
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.white.opacity(0.20), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.58), radius: 17, x: 0, y: 9)
        .animation(.spring(response: 0.36, dampingFraction: 0.78), value: position)
    }

    private func boardSquare(_ displayIndex: Int, selectedTargets: Set<Int>) -> some View {
        let square = playerColor == .white ? displayIndex : 63 - displayIndex
        let piece = position.board[square]
        let isLightSquare = (square / 8 + square % 8) % 2 == 0
        return Button { tapSquare(square) } label: {
            ZStack {
                Rectangle().fill(LinearGradient(
                    colors: isLightSquare
                        ? [theme.light, theme.light.opacity(0.82)]
                        : [theme.dark.opacity(0.96), theme.dark.opacity(0.78)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                Rectangle().stroke(Color.black.opacity(0.08), lineWidth: 0.45)
                if lastMove?.from == square || lastMove?.to == square {
                    Rectangle().fill(Color.yellow.opacity(0.30))
                }
                if hintMove?.from == square || hintMove?.to == square {
                    Rectangle().fill(Color.green.opacity(0.30))
                }
                if selected == square {
                    Rectangle().fill(Color.blue.opacity(0.34))
                    Rectangle().stroke(Color.cyan.opacity(0.96), lineWidth: 2.5)
                        .shadow(color: .cyan.opacity(0.75), radius: 5)
                }
                if selectedTargets.contains(square) {
                    Circle().fill(Color.black.opacity(piece == nil ? 0.25 : 0))
                        .frame(width: piece == nil ? 13 : 0, height: piece == nil ? 13 : 0)
                    if piece != nil {
                        Circle().stroke(Color.black.opacity(0.48), lineWidth: 3.5).padding(4)
                    }
                }
                if let piece {
                    ChessPieceView(piece: piece, style: pieceStyle)
                        .matchedGeometryEffect(id: piece.id, in: pieceNamespace)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                        .padding(1)
                }
                if square % 8 == 0 {
                    Text("\(8 - square / 8)")
                        .font(.system(size: 8, weight: .heavy, design: .rounded))
                        .foregroundStyle(isLightSquare ? theme.dark : theme.light)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(3)
                }
                if square / 8 == 7 {
                    Text(String(UnicodeScalar(97 + square % 8)!))
                        .font(.system(size: 8, weight: .heavy, design: .rounded))
                        .foregroundStyle(isLightSquare ? theme.dark : theme.light)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(3)
                }
            }
            .aspectRatio(1, contentMode: .fit)
        }
        .buttonStyle(.plain)
        .disabled(!humanTurn)
        .accessibilityLabel("Клетка \(squareName(square))")
    }

    private var moveStatusCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "info.circle.fill").foregroundStyle(Color.cyan)
                Text(thinking ? "Компьютер обдумывает ход…" : (position.turn == .white ? "Ход белых" : "Ход чёрных"))
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if thinking { ProgressView().controlSize(.small) }
            }
            if !moveLog.isEmpty {
                Text(moveLog.suffix(8).joined(separator: "    "))
                    .font(.caption.monospaced().weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(position.status(using: legalCache, repetitionCount: repetitionCount))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .glassCard(cornerRadius: 15)
    }

    private var gameControls: some View {
        HStack(spacing: 8) {
            Button { undo() } label: {
                Label("Назад", systemImage: "arrow.uturn.backward")
                    .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 11)
            }
            .buttonStyle(.bordered).disabled(history.count < 2 || thinking)
            Button { requestHint() } label: {
                Label("Подсказка", systemImage: "lightbulb")
                    .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 11)
            }
            .buttonStyle(.bordered).disabled(!humanTurn)
            Button { resetAndContinue() } label: {
                Label("Новая", systemImage: "arrow.clockwise")
                    .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 11)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func clockCard(title: String, seconds: Int, active: Bool, color: ChessColor) -> some View {
        HStack(spacing: 11) {
            ZStack {
                Circle().fill(color == .white
                    ? LinearGradient(colors: [.white, Color(red: 0.78, green: 0.75, blue: 0.68)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    : LinearGradient(colors: [Color(red: 0.35, green: 0.39, blue: 0.49), Color(red: 0.025, green: 0.035, blue: 0.07)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().stroke(Color.white.opacity(0.54), lineWidth: 1)
                Image(systemName: color == playerColor ? "person.fill" : "cpu.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(color == .white ? Color(red: 0.20, green: 0.22, blue: 0.28) : .white)
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.bold)).tracking(0.5)
                Text(color == .white ? "Светлые фигуры" : "Тёмные фигуры")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text(timeText(seconds))
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(seconds <= 30 ? Color.red : Color.primary)
            if active {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                    .shadow(color: .green.opacity(0.75), radius: 5)
                    .symbolEffect(.pulse, options: .repeating)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.025, green: 0.045, blue: 0.105).opacity(0.86))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(active ? 0.34 : 0.16), lineWidth: active ? 1.3 : 1))
        .shadow(color: active ? Color.blue.opacity(0.18) : .black.opacity(0.20), radius: 9, y: 4)
    }

    private func timeText(_ seconds: Int) -> String {
        String(format: "%02d:%02d", max(0, seconds) / 60, max(0, seconds) % 60)
    }

    private func runClock() async {
        guard gameStarted else { return }
        while !Task.isCancelled && gameStarted && !gameOver {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, gameStarted, !gameOver else { break }
            if position.turn == .white {
                if whiteSeconds <= 1 { whiteSeconds = 0; flagFallen = .white }
                else { whiteSeconds -= 1 }
            } else {
                if blackSeconds <= 1 { blackSeconds = 0; flagFallen = .black }
                else { blackSeconds -= 1 }
            }
        }
    }

    private func startGame() {
        resetPosition()
        gameStarted = true
        audio.start()
        startBotIfNeeded()
    }

    private func resetPosition() {
        botTaskID = UUID()
        botComputation?.cancel()
        botComputation = nil
        hintComputation?.cancel()
        hintComputation = nil
        thinking = false
        position = .initial
        legalCache = position.legalMoves()
        history = [position]
        repetitionKeys = [position.repetitionKey]
        selected = nil
        lastMove = nil
        hintMove = nil
        promotionChoices = []
        moveLog = []
        whiteSeconds = 600
        blackSeconds = 600
        flagFallen = nil
    }

    private func resetAndContinue() {
        resetPosition()
        startBotIfNeeded()
    }

    private func leaveGame() {
        botTaskID = UUID()
        botComputation?.cancel()
        botComputation = nil
        hintComputation?.cancel()
        hintComputation = nil
        thinking = false
        gameStarted = false
        promotionChoices = []
        audio.start()
    }

    private func tapSquare(_ square: Int) {
        guard humanTurn else { return }
        if let from = selected {
            let choices = legal.filter { $0.from == from && $0.to == square }
            if choices.count > 1 {
                promotionChoices = choices
                return
            }
            if let move = choices.first { makeMove(move); return }
        }
        if let piece = position.board[square], piece.color == playerColor {
            withAnimation(.easeInOut(duration: 0.14)) { selected = selected == square ? nil : square }
        } else {
            selected = nil
        }
    }

    private func makeMove(_ move: ChessMove) {
        guard humanTurn else { return }
        hintComputation?.cancel()
        hintComputation = nil
        let captured = position.board[move.to] != nil || move.enPassant
        moveLog.append("\(squareName(move.from))\(captured ? "×" : "–")\(squareName(move.to))")
        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
            position = position.applying(move)
            legalCache = position.legalMoves()
            history.append(position)
            repetitionKeys.append(position.repetitionKey)
            lastMove = move
            selected = nil
            hintMove = nil
            promotionChoices = []
        }
        if captured { audio.capture() } else { audio.move() }
        startBotIfNeeded()
    }

    private func startBotIfNeeded() {
        guard gameStarted, position.turn != playerColor, !gameOver, !thinking else { return }
        thinking = true
        let snapshot = position
        let level = difficulty
        botComputation?.cancel()
        let taskID = UUID()
        botTaskID = taskID
        botComputation = Task.detached(priority: .userInitiated) {
            // Пауза перед поиском создаёт ощущение обдумывания, а отмена
            // не позволяет продолжать вычисление после ухода с экрана.
            let thinkingDelay = UInt64(550_000_000 + level * 45_000_000)
            do { try await Task.sleep(nanoseconds: thinkingDelay) }
            catch { return }
            guard !Task.isCancelled else { return }
            let move = ChessEngine.bestMove(in: snapshot, level: level)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.botTaskID == taskID else { return }
                defer {
                    self.botComputation = nil
                    self.thinking = false
                }
                if let move, self.position == snapshot, self.gameStarted {
                    let captured = self.position.board[move.to] != nil || move.enPassant
                    self.moveLog.append("\(self.squareName(move.from))\(captured ? "×" : "–")\(self.squareName(move.to))")
                    withAnimation(.spring(response: 0.40, dampingFraction: 0.78)) {
                        self.position = self.position.applying(move)
                        self.legalCache = self.position.legalMoves()
                        self.history.append(self.position)
                        self.repetitionKeys.append(self.position.repetitionKey)
                        self.lastMove = move
                    }
                    if captured { self.audio.capture() } else { self.audio.move() }
                }
            }
        }
    }

    private func undo() {
        guard history.count > 1, !thinking else { return }
        botTaskID = UUID()
        hintComputation?.cancel()
        hintComputation = nil
        history.removeLast()
        if repetitionKeys.count > 1 { repetitionKeys.removeLast() }
        if !moveLog.isEmpty { moveLog.removeLast() }
        if history.count > 1 {
            history.removeLast()
            if repetitionKeys.count > 1 { repetitionKeys.removeLast() }
            if !moveLog.isEmpty { moveLog.removeLast() }
        }
        position = history.last ?? .initial
        legalCache = position.legalMoves()
        selected = nil
        lastMove = nil
        hintMove = nil
        startBotIfNeeded()
    }

    private func requestHint() {
        let snapshot = position
        let level = min(7, max(3, difficulty))
        hintMove = nil
        hintComputation?.cancel()
        hintComputation = Task.detached(priority: .utility) {
            let move = ChessEngine.bestMove(in: snapshot, level: level)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.position == snapshot, self.gameStarted, let move else { return }
                self.hintMove = move
                self.hintComputation = nil
            }
        }
    }

    private func squareName(_ square: Int) -> String {
        "\(String(UnicodeScalar(97 + square % 8)!))\(8 - square / 8)"
    }

    private func promotionTitle(_ kind: ChessKind?) -> String {
        switch kind {
        case .queen: "Ферзь"
        case .rook: "Ладья"
        case .bishop: "Слон"
        case .knight: "Конь"
        default: "Фигура"
        }
    }

    private func difficultyName(_ level: Int) -> String {
        ["Учебный", "Очень лёгкий", "Лёгкий", "Ниже среднего", "Средний", "Уверенный", "Сильный", "Очень сильный", "Мастер", "Эксперт"][level - 1]
    }
}
