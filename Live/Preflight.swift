import Foundation
@main struct Preflight {
    static func main() throws {
        let inventory = Inventory()
        FileHandle.standardOutput.write(try inventory.json())
        if inventory.dOut.isEmpty || inventory.sOut.isEmpty || inventory.devices.isEmpty { exit(1) }
    }
}
