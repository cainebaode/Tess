import Foundation

struct SelectionRewritePart: Identifiable, Equatable {
    let id: Int
    let original: String
    let proposal: String
    var accepted = true
    var changed: Bool { !original.utf16.elementsEqual(proposal.utf16) }
    var output: String { accepted ? proposal : original }
}

enum SelectionRewriteDiff {
    // Paragraph anchors keep partial acceptance meaningful on a multi-paragraph
    // rewrite. Small changed paragraphs get grapheme-safe inline differences.
    static func parts(_ original: String, _ proposal: String) -> [SelectionRewritePart] {
        var result = [SelectionRewritePart]()
        func add(_ before: String, _ after: String) {
            guard !before.isEmpty || !after.isEmpty else { return }
            result.append(.init(id: result.count, original: before, proposal: after))
        }
        func lines(_ text: String) -> [String] {
            var values: [String] = []
            var line = ""
            for c in text {
                line.append(c)
                if c.isNewline { values.append(line); line = "" }
            }
            if !line.isEmpty { values.append(line) }
            return values
        }
        chunks(lines(original), lines(proposal)) { old, new, same in
            let before = old.joined(), after = new.joined()
            if same || old.isEmpty || new.isEmpty || before.count + after.count > 2000 {
                add(before, after)
            } else {
                chunks(Array(before).map(String.init), Array(after).map(String.init)) { lhs, rhs, _ in add(lhs.joined(), rhs.joined()) }
            }
        }
        return result
    }

    private static func chunks(_ old: [String], _ new: [String], emit: ([String], [String], Bool) -> Void) {
        // Literal UTF-16 comparison also detects composed/decomposed replacements.
        guard old.count + new.count <= 4000 else { emit(old, new, false); return }
        let delta = new.difference(from: old, by: { $0.utf16.elementsEqual($1.utf16) })
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in delta {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let j, _, _): inserted.insert(j)
            }
        }
        var i = 0, j = 0
        while i < old.count || j < new.count {
            let startI = i, startJ = j
            while i < old.count, removed.contains(i) { i += 1 }
            while j < new.count, inserted.contains(j) { j += 1 }
            if startI != i || startJ != j {
                emit(Array(old[startI..<i]), Array(new[startJ..<j]), false)
            } else {
                while i < old.count, j < new.count, !removed.contains(i), !inserted.contains(j) { i += 1; j += 1 }
                emit(Array(old[startI..<i]), Array(new[startJ..<j]), true)
            }
        }
    }
}
