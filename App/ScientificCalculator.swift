import SwiftUI
import Foundation
import UIKit

// MARK: - Плавающий научный калькулятор

struct FloatingScientificCalculator: View {
    @State private var isOpen = false
    @State private var panelSize = CGSize(width: 336, height: 520)
    @State private var center: CGPoint = .zero
    @State private var didPlace = false
    @State private var dragOrigin: CGPoint?
    @State private var sizeOrigin: CGSize?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if isOpen {
                    ScientificCalculatorPanel(
                        onClose: { withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { isOpen = false } },
                        onDragChanged: { translation in
                            if dragOrigin == nil { dragOrigin = center }
                            guard let origin = dragOrigin else { return }
                            center = clampedPoint(
                                CGPoint(x: origin.x + translation.width, y: origin.y + translation.height),
                                in: proxy.size
                            )
                        },
                        onDragEnded: {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                center = clampedPoint(center, in: proxy.size)
                            }
                            dragOrigin = nil
                        },
                        onResizeChanged: { translation in
                            if sizeOrigin == nil { sizeOrigin = panelSize }
                            guard let origin = sizeOrigin else { return }
                            panelSize = clampedSize(
                                CGSize(width: origin.width + translation.width,
                                       height: origin.height + translation.height),
                                in: proxy.size
                            )
                            center = clampedPoint(center, in: proxy.size)
                        },
                        onResizeEnded: {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                                panelSize = clampedSize(panelSize, in: proxy.size)
                            }
                            sizeOrigin = nil
                        }
                    )
                    .frame(width: panelSize.width, height: panelSize.height)
                    .position(center)
                    .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                } else {
                    Button {
                        if !didPlace {
                            center = CGPoint(x: proxy.size.width - min(panelSize.width / 2 + 14, proxy.size.width / 2),
                                             y: proxy.size.height - min(panelSize.height / 2 + 18, proxy.size.height / 2))
                            didPlace = true
                        }
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) { isOpen = true }
                    } label: {
                        Image(systemName: "function")
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 54, height: 54)
                            .background(.blue.gradient, in: Circle())
                            .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .position(x: proxy.size.width - 38, y: proxy.size.height - 42)
                    .accessibilityLabel("Открыть научный калькулятор")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                panelSize = clampedSize(panelSize, in: proxy.size)
                if didPlace {
                    center = clampedPoint(center, in: proxy.size)
                }
            }
            .animation(.interactiveSpring(response: 0.20, dampingFraction: 0.86), value: center)
            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: isOpen)
        }
        .allowsHitTesting(true)
    }

    private func clampedPoint(_ point: CGPoint, in bounds: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, panelSize.width / 2 + 8), bounds.width - panelSize.width / 2 - 8),
                y: min(max(point.y, panelSize.height / 2 + 8), bounds.height - panelSize.height / 2 - 8))
    }

    private func clampedSize(_ size: CGSize, in bounds: CGSize) -> CGSize {
        // Высота не опускается ниже полного набора клавиш: при изменении
        // размера панель не обрезает нижний ряд и не перестраивает сетку.
        CGSize(width: min(max(size.width, 286), max(286, bounds.width - 16)),
               height: min(max(size.height, 500), max(500, bounds.height - 16)))
    }
}

private struct CalculatorKeyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .brightness(configuration.isPressed ? 0.10 : 0)
            .animation(.spring(response: 0.18, dampingFraction: 0.62), value: configuration.isPressed)
    }
}

private struct ScientificCalculatorPanel: View {
    let onClose: () -> Void
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: () -> Void
    let onResizeChanged: (CGSize) -> Void
    let onResizeEnded: () -> Void

    @State private var expression = ""
    @State private var result = "0"
    @State private var errorText: String?
    @State private var degrees = true

    private let keys: [[String]] = [
        ["sin", "cos", "tan", "ln", "log"],
        ["√", "x²", "xʸ", "π", "e"],
        ["(", ")", "⌫", "AC", "÷"],
        ["7", "8", "9", "×", "−"],
        ["4", "5", "6", "+", "!"],
        ["1", "2", "3", ".", "="],
        ["0", "atan", "±", "asin", "acos"]
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("CLASSWIZ").font(.system(size: 12, weight: .black, design: .rounded)).tracking(1.2).foregroundStyle(Color(red: 0.77, green: 0.84, blue: 0.86))
                Text("SCIENTIFIC").font(.system(size: 9, weight: .bold, design: .rounded)).tracking(1).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                Spacer(minLength: 2)
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.caption.bold()).frame(width: 28, height: 28)
                        .background(Color.secondary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { onDragChanged($0.translation) }
                .onEnded { _ in onDragEnded() })

            Divider()
            VStack(alignment: .trailing, spacing: 5) {
                HStack {
                    Text(degrees ? "DEG" : "RAD")
                        .font(.caption.bold()).foregroundStyle(.blue)
                    Spacer()
                    Button(degrees ? "Градусы" : "Радианы") { degrees.toggle() }
                        .font(.caption.weight(.medium)).buttonStyle(.bordered).controlSize(.mini)
                }
                Text(expression.isEmpty ? "Введите выражение" : expression)
                    .font(.system(size: 16, design: .rounded)).foregroundStyle(Color(red: 0.15, green: 0.23, blue: 0.18))
                    .lineLimit(2).minimumScaleFactor(0.6).frame(maxWidth: .infinity, alignment: .trailing)
                    .frame(height: 38, alignment: .bottomTrailing)
                Text(result).font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(red: 0.06, green: 0.18, blue: 0.12))
                    .lineLimit(1).minimumScaleFactor(0.5).frame(maxWidth: .infinity, alignment: .trailing)
                if let errorText {
                    Text(errorText).font(.caption2).foregroundStyle(.red).frame(height: 13, alignment: .trailing)
                } else {
                    Color.clear.frame(height: 13)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .frame(height: 118)
            .background(LinearGradient(colors: [Color(red: 0.76, green: 0.82, blue: 0.72), Color(red: 0.62, green: 0.70, blue: 0.60)], startPoint: .top, endPoint: .bottom))
            .overlay(Rectangle().stroke(Color.black.opacity(0.35), lineWidth: 1))

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 7) {
                ForEach(keys.flatMap { $0 }, id: \.self) { key in
                    Button { tap(key) } label: {
                        Text(key)
                            .font(.system(size: key.count > 2 ? 12 : 17, weight: .bold, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .foregroundStyle(key == "=" ? .white : keyColor(key))
                            .background(key == "=" ? Color(red: 0.87, green: 0.43, blue: 0.12) : keyBackground(key), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.12), lineWidth: 1))
                            .shadow(color: .black.opacity(0.20), radius: 1.5, x: 0, y: 2)
                    }
                    .buttonStyle(CalculatorKeyButtonStyle())
                }
            }
            .padding(9)
            .frame(height: 302, alignment: .top)
            HStack {
                Text("Перетащите за заголовок · Измените размер за угол")
                    .font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(width: 25, height: 25)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { onResizeChanged($0.translation) }
                        .onEnded { _ in onResizeEnded() })
            }
            .padding(.horizontal, 10).padding(.bottom, 7)
        }
        .background(LinearGradient(colors: [Color(red: 0.25, green: 0.29, blue: 0.32), Color(red: 0.10, green: 0.12, blue: 0.14)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.white.opacity(0.18), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
    }

    private func keyColor(_ key: String) -> Color {
        if ["÷", "×", "−", "+", "xʸ", "!"].contains(key) { return Color(red: 0.83, green: 0.88, blue: 0.92) }
        if ["AC", "⌫"].contains(key) { return Color(red: 1.0, green: 0.58, blue: 0.48) }
        if ["sin", "cos", "tan", "ln", "log", "√", "x²", "asin", "acos", "atan", "π", "e"].contains(key) { return Color(red: 0.78, green: 0.72, blue: 1.0) }
        return Color(red: 0.93, green: 0.95, blue: 0.97)
    }

    private func keyBackground(_ key: String) -> Color {
        if ["÷", "×", "−", "+", "xʸ", "!"].contains(key) { return Color(red: 0.25, green: 0.34, blue: 0.40) }
        if ["AC", "⌫"].contains(key) { return Color(red: 0.43, green: 0.21, blue: 0.20) }
        if ["sin", "cos", "tan", "ln", "log", "√", "x²", "asin", "acos", "atan", "π", "e"].contains(key) { return Color(red: 0.31, green: 0.28, blue: 0.43) }
        return Color(red: 0.31, green: 0.35, blue: 0.38)
    }

    private func tap(_ key: String) {
        errorText = nil
        switch key {
        case "AC": expression = ""; result = "0"
        case "⌫": if !expression.isEmpty { expression.removeLast() }
        case "=": calculate()
        case "±":
            if expression.isEmpty { expression = "−" }
            else { expression = "−(" + expression + ")" }
        case "sin", "cos", "tan", "ln", "log", "asin", "acos", "atan": expression += key + "("
        case "√": expression += "sqrt("
        case "x²": expression += "^2"
        case "xʸ": expression += "^"
        case "π": expression += "π"
        default: expression += key
        }
    }

    private func calculate() {
        do {
            var parser = ScientificExpressionParser(expression: expression, degrees: degrees)
            let value = try parser.parse()
            guard value.isFinite else { throw ScientificCalculatorError.invalid }
            result = String(format: "%.10g", locale: Locale(identifier: "en_US_POSIX"), value)
            errorText = nil
        } catch {
            errorText = "Проверьте выражение"
        }
    }
}

private enum ScientificCalculatorError: Error { case invalid }

private struct ScientificExpressionParser {
    private let chars: [Character]
    private var index = 0
    private let degrees: Bool

    init(expression: String, degrees: Bool) {
        self.chars = Array(expression.replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: ",", with: "."))
        self.degrees = degrees
    }

    mutating func parse() throws -> Double {
        let value = try parseExpression()
        skipSpaces()
        guard index == chars.count else { throw ScientificCalculatorError.invalid }
        return value
    }

    private mutating func parseExpression() throws -> Double {
        var value = try parseTerm()
        while true {
            skipSpaces()
            if consume("+") { value += try parseTerm() }
            else if consume("-") { value -= try parseTerm() }
            else { return value }
        }
    }

    private mutating func parseTerm() throws -> Double {
        var value = try parseUnary()
        while true {
            skipSpaces()
            if consume("*") { value *= try parseUnary() }
            else if consume("/") {
                let divisor = try parseUnary()
                guard divisor != 0 else { throw ScientificCalculatorError.invalid }
                value /= divisor
            } else { return value }
        }
    }

    // Степень выполняется раньше унарного минуса: -2^2 = -(2^2) = -4.
    // Вызов parseUnary справа сохраняет правоассоциативность и позволяет 2^-2.
    private mutating func parsePower() throws -> Double {
        let base = try parsePrimary()
        skipSpaces()
        if consume("^") { return pow(base, try parseUnary()) }
        return base
    }

    private mutating func parseUnary() throws -> Double {
        skipSpaces()
        if consume("+") { return try parseUnary() }
        if consume("-") { return -(try parseUnary()) }
        return try parsePower()
    }

    private mutating func parsePrimary() throws -> Double {
        skipSpaces()
        var value: Double
        if consume("(") {
            value = try parseExpression()
            guard consume(")") else { throw ScientificCalculatorError.invalid }
        } else if index < chars.count, chars[index].isNumber || chars[index] == "." {
            value = try parseNumber()
        } else {
            let name = parseName()
            if name == "π" { value = Double.pi }
            else if name == "e" { value = exp(1) }
            else {
                guard !name.isEmpty, consume("(") else { throw ScientificCalculatorError.invalid }
                let argument = try parseExpression()
                guard consume(")") else { throw ScientificCalculatorError.invalid }
                value = try apply(name, to: argument)
            }
        }
        while consume("!") {
            guard value >= 0, value <= 170, value.rounded() == value else { throw ScientificCalculatorError.invalid }
            if value <= 1 { value = 1 }
            else { value = (2...Int(value)).reduce(1.0) { $0 * Double($1) } }
        }
        return value
    }

    private mutating func parseNumber() throws -> Double {
        let start = index
        var dotSeen = false
        while index < chars.count {
            let c = chars[index]
            if c.isNumber { index += 1 }
            else if c == ".", !dotSeen { dotSeen = true; index += 1 }
            else { break }
        }
        guard let value = Double(String(chars[start..<index])) else { throw ScientificCalculatorError.invalid }
        return value
    }

    private mutating func parseName() -> String {
        let start = index
        while index < chars.count && (chars[index].isLetter || chars[index] == "π") { index += 1 }
        return String(chars[start..<index])
    }

    private mutating func consume(_ character: Character) -> Bool {
        skipSpaces()
        guard index < chars.count, chars[index] == character else { return false }
        index += 1
        return true
    }

    private mutating func skipSpaces() {
        while index < chars.count && chars[index].isWhitespace { index += 1 }
    }

    private func apply(_ name: String, to x: Double) throws -> Double {
        let angle = degrees ? x * Double.pi / 180 : x
        switch name {
        case "sin": return sin(angle)
        case "cos": return cos(angle)
        case "tan":
            let cosine = cos(angle)
            guard abs(cosine) > 1e-12 else { throw ScientificCalculatorError.invalid }
            return sin(angle) / cosine
        case "asin":
            guard (-1...1).contains(x) else { throw ScientificCalculatorError.invalid }
            return degrees ? asin(x) * 180 / Double.pi : asin(x)
        case "acos":
            guard (-1...1).contains(x) else { throw ScientificCalculatorError.invalid }
            return degrees ? acos(x) * 180 / Double.pi : acos(x)
        case "atan": return degrees ? atan(x) * 180 / Double.pi : atan(x)
        case "sqrt": guard x >= 0 else { throw ScientificCalculatorError.invalid }; return sqrt(x)
        case "ln": guard x > 0 else { throw ScientificCalculatorError.invalid }; return log(x)
        case "log": guard x > 0 else { throw ScientificCalculatorError.invalid }; return log10(x)
        case "abs": return abs(x)
        case "exp": return exp(x)
        default: throw ScientificCalculatorError.invalid
        }
    }
}
