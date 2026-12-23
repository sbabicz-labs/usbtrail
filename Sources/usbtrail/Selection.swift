import Foundation

extension Snapshot {
    func selecting(port: Int?, connected: Bool = false) throws -> Snapshot {
        var selected = self
        if let port {
            guard ports[port] != nil || rootPorts.values.contains(port) else {
                throw Failure("USB-C \(port) is unavailable. Run usbtrail list to see the ports on this Mac")
            }
            selected.ports = ports.filter { $0.key == port }
            selected.rootPorts = rootPorts.filter { $0.value == port }
            selected.devices = devices.filter { rootPorts[$0.value.location & 0xfff00000] == port }
            selected.disks = disks.filter { selected.devices[$0.value.device] != nil }
            // A shared controller's operation count cannot be attributed to one connector.
            selected.operations = operations.filter { bus, _ in
                Set(rootPorts.filter { $0.key >> 24 == bus }.values) == [port]
            }
        }
        if connected {
            selected.ports = selected.ports.filter { $0.value.connected }
        }
        return selected
    }
}
