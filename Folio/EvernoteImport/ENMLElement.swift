import Foundation

/// Element tree for ENML. `XMLDocument` is not used because it discards whitespace between inline tags,
/// which would join words such as `<b>a</b> <i>b</i>`.
final class ENMLElement {
    enum Child {
        case element(ENMLElement)
        case text(String)
    }

    let name: String
    let attributes: [String: String]
    fileprivate(set) var children: [Child] = []

    fileprivate init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    var childElements: [ENMLElement] {
        children.compactMap { if case .element(let element) = $0 { element } else { nil } }
    }

    static func parse(_ source: String) -> ENMLElement? {
        let builder = TreeBuilder()
        let parser = XMLParser(data: Data(source.utf8))
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        return parser.parse() ? builder.root : nil
    }

    private final class TreeBuilder: NSObject, XMLParserDelegate {
        var root: ENMLElement?
        private var open: [ENMLElement] = []

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String]
        ) {
            let element = ENMLElement(name: name.lowercased(), attributes: attributes)
            open.last?.children.append(.element(element))
            root = root ?? element
            open.append(element)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            open.removeLast()
        }

        /// Text arrives in pieces, split at every entity, so neighbors are joined again.
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard let element = open.last else { return }
            if case .text(let existing) = element.children.last {
                element.children[element.children.count - 1] = .text(existing + string)
            } else {
                element.children.append(.text(string))
            }
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
        }
    }
}
