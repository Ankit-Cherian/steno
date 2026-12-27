import Foundation

/// One value inside a JSON document. StenoTests compiles this file too.
struct JSONPlace: CustomStringConvertible {
    enum Step: Equatable {
        case key(String)
        case index(Int)
    }

    var path: [Step]
    var value: Any

    var description: String {
        path.map { step in
            switch step {
            case .key(let key): key
            case .index(let index): "\(index)"
            }
        }.joined(separator: ".")
    }

    /// Every value, also the lists and groups that hold others, but not the document itself.
    static func all(in document: Any, at path: [Step] = []) -> [JSONPlace] {
        var found = path.isEmpty ? [] : [JSONPlace(path: path, value: document)]
        if let object = document as? [String: Any] {
            for key in object.keys.sorted() { found += all(in: object[key]!, at: path + [.key(key)]) }
        } else if let list = document as? [Any] {
            for (index, value) in list.enumerated() { found += all(in: value, at: path + [.index(index)]) }
        }
        return found
    }

    /// The document with another value here. Nil leaves the key out.
    func replacing(with new: Any?, in document: Any) -> Any {
        func change(_ part: Any, _ path: ArraySlice<Step>) -> Any? {
            guard let step = path.first else { return new }
            switch step {
            case .key(let key):
                var object = part as! [String: Any]
                object[key] = change(object[key]!, path.dropFirst())
                return object
            case .index(let index):
                var list = part as! [Any]
                if let value = change(list[index], path.dropFirst()) { list[index] = value } else { list.remove(at: index) }
                return list
            }
        }
        return change(document, path[...])!
    }

    /// What a newer version, another program or a bad disk can leave in the place of a value.
    /// `saysMore` means that it holds something to lose. A group with an extra key is still that group, so it becomes a list.
    var damages: [(name: String, value: Any?, saysMore: Bool)] { [
        ("an unknown word", "from a newer version", true),
        ("another kind", value is [String: Any] ? ["a newer version"] : ["from": "a newer version"], true),
        ("null", NSNull(), false), ("nothing", nil, false), ("a negative number", -1, false),
    ] }
    static let marker = Data("a newer version".utf8)
}
