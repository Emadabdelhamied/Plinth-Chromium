import Darwin
import Foundation

/// Finds the VM service of a Flutter web app someone started outside Lintel (`flutter run -d web-server` in a
/// terminal or an editor), from the page's port alone.
///
/// `flutter run` serves the page itself, and once a browser connects it starts DDS (the Dart Development
/// Service) as a child process, giving it DWDS's own VM service address. That address then refuses direct
/// connections and names DDS's address instead, which is the one to use. Only this user's processes and
/// loopback addresses are involved.
enum FlutterDiscovery {
    struct Found: Equatable {
        /// The VM service to talk to (DDS's when there is one), as ws://…/ws.
        var webSocket: URL
        /// The project folder `flutter run` was started in.
        var directory: String?
        /// The device it runs on (`web-server`, `chrome`…).
        var device: String?
    }

    enum Failure: Error, Equatable {
        /// No `flutter run` serves that port (or it has no debug service yet: nothing connected).
        case notFound
        /// It was found but its VM service didn't answer.
        case noAnswer
    }

    /// Looks for the app served on `port`. Slow-ish (reads the process table): call it off the main thread.
    static func find(port: Int) async -> Result<Found, Failure> {
        guard let (ddsPID, target) = ddsProcess(servingPort: port) else { return .failure(.notFound) }
        let parent = ProcessTable.parent(of: ddsPID)
        let device = parent.flatMap(ProcessTable.arguments(of:)).flatMap(FlutterVMServiceAddress.flutterDevice(arguments:))
        let directory = parent.flatMap(ProcessTable.workingDirectory(of:))
        guard let service = await serviceAddress(behind: target) else { return .failure(.noAnswer) }
        return .success(Found(webSocket: service, directory: directory, device: device?.isEmpty == true ? nil : device))
    }

    /// The DDS process whose parent (flutter_tools) listens on `port`, with the VM service it was given.
    private static func ddsProcess(servingPort port: Int) -> (pid_t, URL)? {
        for pid in ProcessTable.allPIDs() where pid > 0 {
            guard let args = ProcessTable.arguments(of: pid), let target = FlutterVMServiceAddress.ddsTarget(arguments: args),
                  let parent = ProcessTable.parent(of: pid), ProcessTable.listeningPorts(of: parent).contains(UInt16(port))
            else { continue }
            return (pid, target)
        }
        return nil
    }

    /// DWDS's address refuses direct connections once DDS has taken over, and says where DDS is.
    private static func serviceAddress(behind target: URL) async -> URL? {
        guard let host = target.host, host == "127.0.0.1" || host == "localhost" || host == "::1" else { return nil }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.httpMethod = "GET"
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 403, let dds = FlutterVMServiceAddress.ddsAddress(inRefusal: String(decoding: data, as: UTF8.self)) {
            return FlutterVMServiceAddress.webSocket(dds)
        }
        return FlutterVMServiceAddress.webSocket(target)
    }
}

/// The few process-table reads discovery needs, through libproc and sysctl.
enum ProcessTable {
    static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let found = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return Array(pids.prefix(Int(max(0, found))))
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return ProcessArguments.parse(Array(buffer.prefix(size)))
    }

    static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// The TCP ports `pid` is listening on.
    static func listeningPorts(of pid: pid_t) -> Set<UInt16> {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 8)
        let used = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard used > 0 else { return [] }
        var ports = Set<UInt16>()
        for fd in fds.prefix(Int(used) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
            ports.insert(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
        }
        return ports
    }
}
