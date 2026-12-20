






import Foundation








public protocol NodeVisitor {
    






    func head(_ node: Node, _ depth: Int) throws

    






    func tail(_ node: Node, _ depth: Int) throws
}
