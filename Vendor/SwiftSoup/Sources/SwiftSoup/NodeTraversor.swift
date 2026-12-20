






import Foundation

open class NodeTraversor {
    private let visitor: NodeVisitor

    



    public init(_ visitor: NodeVisitor) {
        self.visitor = visitor
    }

    



    open func traverse(_ root: Node?) throws {
        var node: Node? = root
        var depth: Int = 0

        while (node != nil) {
            try visitor.head(node!, depth)
            if node!.hasChildNodes() {
                node = node!.childNode(0)
                depth += 1
            } else {
                while !node!.hasNextSibling() && depth > 0 {
                    let parent = node!.getParentNode()
                    try visitor.tail(node!, depth)
                    node = parent
                    depth -= 1
                }
                let nextSib = node!.nextSibling()
                try visitor.tail(node!, depth)
                if node === root {
                    break
                }
                node = nextSib
            }
        }
    }
}
