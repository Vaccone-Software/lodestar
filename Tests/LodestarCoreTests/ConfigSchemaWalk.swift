@testable import LodestarConfig
import StoicJSON
import StoicSchema

func jsonPath(_ keys: String...) -> JSONPath {
    JSONPath(keys.map { .key($0) })
}

enum ConfigSchemaWalk {
    struct Leaf {
        let address: String
        let doc: String?
        let node: StoicSchema.SchemaNode
    }

    static func leaves() -> [Leaf] {
        var out: [Leaf] = []
        walk(ConfigFile.schema.node, at: [], doc: nil, into: &out)
        return out
    }

    static func leafAddresses() -> Set<String> {
        Set(leaves().map(\.address))
    }

    private static func walk(_ node: StoicSchema.SchemaNode, at path: [String], doc: String?, into out: inout [Leaf]) {
        switch node {
        case let .object(object):
            for field in object.fields {
                walk(field.node, at: path + [field.key], doc: field.doc, into: &out)
            }
        case let .dictionary(value, _):
            walk(value, at: path + ["<key>"], doc: description(of: value), into: &out)
        case let .optional(wrapped, _):
            walk(wrapped, at: path, doc: doc, into: &out)
        case .transformed:
            if case .dictionary = unwrapped(node) {
                walk(unwrapped(node), at: path, doc: doc, into: &out)
            } else if case .json = unwrapped(node) {
                walk(unwrapped(node), at: path, doc: doc, into: &out)
            } else {
                out.append(Leaf(address: path.joined(separator: "."), doc: doc, node: node))
            }
        case .json:
            out.append(Leaf(address: (path + ["<key>"]).joined(separator: "."), doc: doc, node: node))
        default:
            out.append(Leaf(address: path.joined(separator: "."), doc: doc, node: node))
        }
    }

    private static func description(of value: StoicSchema.SchemaNode) -> String? {
        switch value {
        case let .transformed(transform):
            transform.keywords["description"]?.string ?? description(of: transform.base)
        case let .object(object):
            object.doc
        case let .dictionary(inner, _):
            description(of: inner)
        default:
            nil
        }
    }

    static func address(of path: [String]) -> String {
        var node = ConfigFile.schema.node
        var out: [String] = []
        for segment in path {
            switch unwrapped(node) {
            case let .object(object):
                out.append(segment)
                guard let field = object.fields.first(where: { $0.key == segment }) else { return out.joined(separator: ".") }
                node = field.node
            case let .dictionary(value, _):
                out.append("<key>")
                node = value
            case .json:
                out.append("<key>")
            default:
                out.append(segment)
            }
        }
        return out.joined(separator: ".")
    }

    private static func unwrapped(_ node: StoicSchema.SchemaNode) -> StoicSchema.SchemaNode {
        switch node {
        case let .optional(wrapped, _): unwrapped(wrapped)
        case let .transformed(transform): unwrapped(transform.base)
        default: node
        }
    }

    static func bounds(at path: [String]) -> (min: Double, max: Double)? {
        guard let leaf = leaves().first(where: { $0.address == path.joined(separator: ".") }) else { return nil }
        for constraint in leaf.node.constraints {
            if case let .range(range) = constraint.kind,
               let lower = range.lower?.value.double, let upper = range.upper?.value.double
            {
                return (lower, upper)
            }
        }
        return nil
    }

    static func objects() -> [(path: [String], object: ObjectNode)] {
        var out: [(path: [String], object: ObjectNode)] = []
        func visit(_ node: StoicSchema.SchemaNode, _ path: [String]) {
            switch node {
            case let .object(object):
                out.append((path, object))
                for field in object.fields {
                    visit(field.node, path + [field.key])
                }
            case let .dictionary(value, _): visit(value, path + ["<key>"])
            case let .optional(wrapped, _): visit(wrapped, path)
            case let .transformed(transform): visit(transform.base, path)
            default: break
            }
        }
        visit(ConfigFile.schema.node, [])
        return out
    }
}
