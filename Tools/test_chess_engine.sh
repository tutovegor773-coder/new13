#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

{
  echo 'import Foundation'
  sed -n '/^private enum ChessColor/,/^\/\/ MARK: - Звук/p' "$ROOT/App/Chess.swift" | sed '$d'
  cat <<'SWIFT'
private func perft(_ position: ChessPosition, _ depth: Int) -> Int {
    if depth == 0 { return 1 }
    return position.legalMoves().reduce(0) { total, move in
        total + perft(position.applying(move), depth - 1)
    }
}

let expected = [20, 400, 8_902, 197_281]
for depth in 1...4 {
    let actual = perft(.initial, depth)
    precondition(actual == expected[depth - 1], "perft mismatch at depth \(depth): \(actual)")
    print("perft depth \(depth): \(actual) OK")
}

for level in 1...10 {
    guard let move = ChessEngine.bestMove(in: .initial, level: level),
          ChessPosition.initial.legalMoves().contains(move) else {
        fatalError("Chess bot returned an invalid move at level \(level)")
    }
}
print("bot levels 1...10: legal moves OK")

var testedPlies = 0
for _ in 0..<120 {
    var position = ChessPosition.initial
    for _ in 0..<180 {
        let moves = position.legalMoves()
        guard let move = moves.randomElement() else { break }
        position = position.applying(move)
        testedPlies += 1
    }
}
print("random-game plies: \(testedPlies) OK")
SWIFT
} > "$TMP/ChessEngineRegression.swift"

swiftc -O "$TMP/ChessEngineRegression.swift" -o "$TMP/chess-engine-regression"
"$TMP/chess-engine-regression"
