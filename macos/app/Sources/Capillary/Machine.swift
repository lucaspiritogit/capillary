import CapillaryCore
import Foundation
import Virtualization

/// Runs the Linux VM and opens its dashboard on this Mac. macos/guest/README.md describes the VM.
@MainActor
final class Machine: NSObject, VZVirtualMachineDelegate {
    enum State {
        case stopped, starting, stopping
        /// The address includes the token, so never print or log it.
        case running(dashboard: URL, port: UInt16)
        case failed(String)
    }

    private(set) var state = State.stopped {
        didSet { changed(state) }
    }
    var changed: (State) -> Void = { _ in }
    /// Why some published ports are not open on this Mac.
    private(set) var portProblems: [String] = [] {
        didSet { if portProblems != oldValue { portProblemsChanged(portProblems) } }
    }
    var portProblemsChanged: ([String]) -> Void = { _ in }

    private let files: Files
    private var log: FileHandle?
    private var vm: VZVirtualMachine?
    private var loopback: Loopback?
    private var forwarder: PortForwarder?
    private var following: Task<Void, Never>?
    private var token = ""
    /// Numbers the lists of published ports, because their answers can arrive in another order.
    private var asked = 0, applied = 0
    private var activity: NSObjectProtocol?
    /// Changes with every start and stop, so that a start notices when it is no longer wanted.
    private var attempt = 0

    init(files: Files) { self.files = files }

    // MARK: Starting

    func start() {
        attempt += 1
        state = .starting
        let mine = attempt
        Task {
            do {
                try await boot(mine)
            } catch {
                if mine == attempt { fail(error.localizedDescription) }
            }
        }
    }

    private func boot(_ mine: Int) async throws {
        // After a failure the VM may still be there, and it uses the data disk.
        await powerOff()
        guard mine == attempt else { return }

        try files.createDiskIfMissing()
        let log = try files.newLog()
        self.log = log
        let vm = VZVirtualMachine(configuration: try configuration(log: log))
        vm.delegate = self
        self.vm = vm
        // Without this, macOS slows the app down while its window is closed.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Running containers")
        let started: Result<Void, Error> = await withCheckedContinuation { c in
            vm.start { c.resume(returning: $0) }
        }
        guard mine == attempt else { return }
        if case .failure(let error) = started {
            forget(vm)
            throw error
        }

        // Much longer than a start should take, but the disk may need a repair after a crash.
        let deadline = Date(timeIntervalSinceNow: 120)
        while Date() < deadline {
            let line = await ask(vm, GuestPort.ready, timeout: 60)
            guard mine == attempt, self.vm === vm else { return }
            switch line.flatMap(Readiness.init(line:)) {
            case .ready(let token, _):
                return try await open(vm, token: token, mine)
            case .failed(let reason):
                return fail("The Linux system that runs your containers reports: \(reason).")
            case nil:
                await pause(0.2)
                guard mine == attempt, self.vm === vm else { return }
            }
        }
        fail("The Linux system that runs your containers did not get ready in time.")
    }

    private func open(_ vm: VZVirtualMachine, token: String, _ mine: Int) async throws {
        // The VM has a clock of its own. This makes sure it is right before anything uses HTTPS.
        await setClock()
        guard mine == attempt, self.vm === vm else { return }
        let loopback = try Loopback.open(preferring: 7117) { [weak self] reply in
            Task { @MainActor in
                guard let self, self.vm === vm else { return reply(nil) }
                reply(await self.connect(vm, GuestPort.dashboard, timeout: 10))
            }
        }
        self.loopback = loopback
        note("the dashboard is on port \(loopback.port)")
        self.token = token
        followPorts(vm)
        state = .running(dashboard: URL(string: "http://127.0.0.1:\(loopback.port)/#token=\(token)")!, port: loopback.port)
    }

    // MARK: Published ports

    /// Keeps the published ports open on this Mac. The engine does not report changes, so this asks.
    private func followPorts(_ vm: VZVirtualMachine) {
        forwarder = PortForwarder { [weak self] target, reply in
            Task { @MainActor in
                guard let self, self.vm === vm else { return reply(nil) }
                reply(await self.connect(vm, GuestPort.published, timeout: 10).flatMap(target.connect(through:)))
            }
        }
        following = Task { [weak self] in
            while !Task.isCancelled {
                await self?.updatePorts()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// If the engine does not answer, the ports stay as they are.
    private func updatePorts(patience: Double = 10) async {
        guard let vm, let forwarder else { return }
        asked += 1
        let mine = asked, token = token
        guard let fd = await connect(vm, GuestPort.dashboard, timeout: 5) else { return }
        let answer = await withCheckedContinuation { c in
            DispatchQueue.global().async { c.resume(returning: fetch(fd, "/containers/json", token: token, timeout: 10)) }
        }
        guard self.forwarder === forwarder, mine > applied, let published = answer.flatMap(PublishedPort.list) else { return }
        applied = mine
        let before = forwarder.ports
        forwarder.update(published, patience: patience)
        if forwarder.ports != before { note("published ports open on this Mac: \(forwarder.ports)") }
        if forwarder.problems != portProblems { forwarder.problems.forEach(note) }
        portProblems = forwarder.problems
    }

    /// Where a link to a published port leads. Checks first, because the port may be new.
    func follow(_ url: URL) async -> PortForwarder.Link {
        await updatePorts(patience: 0)
        return forwarder?.follow(url) ?? .problem("Capillary is not running.")
    }

    private func configuration(log: FileHandle) throws -> VZVirtualMachineConfiguration {
        guard VZVirtualMachine.isSupported else { throw Problem("This Mac cannot run virtual machines.") }
        guard let guest = Bundle.main.resourceURL?.appendingPathComponent("guest"),
              ["Image", "initrd.img", "root.img"].allSatisfy({
                  FileManager.default.fileExists(atPath: guest.appendingPathComponent($0).path)
              })
        else { throw Problem("This copy of Capillary is incomplete. Please install it again.") }

        let config = VZVirtualMachineConfiguration()
        let boot = VZLinuxBootLoader(kernelURL: guest.appendingPathComponent("Image"))
        boot.initialRamdiskURL = guest.appendingPathComponent("initrd.img")
        boot.commandLine = "console=hvc0 quiet panic=1"
        config.bootLoader = boot
        config.platform = VZGenericPlatformConfiguration()
        let cores = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        config.cpuCount = min(max(cores, VZVirtualMachineConfiguration.minimumAllowedCPUCount),
                              VZVirtualMachineConfiguration.maximumAllowedCPUCount)
        config.memorySize = min(2 << 30, VZVirtualMachineConfiguration.maximumAllowedMemorySize)

        let root = try VZDiskImageStorageDeviceAttachment(url: guest.appendingPathComponent("root.img"), readOnly: true)
        // Linux guests have lost data with the automatic caching mode: github.com/utmapp/UTM/pull/5919
        let data = try VZDiskImageStorageDeviceAttachment(url: files.disk, readOnly: false, cachingMode: .cached, synchronizationMode: .full)
        config.storageDevices = [root, data].map { VZVirtioBlockDeviceConfiguration(attachment: $0) }

        let network = VZVirtioNetworkDeviceConfiguration()
        network.attachment = VZNATNetworkDeviceAttachment()
        network.macAddress = macAddress()
        config.networkDevices = [network]
        config.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]

        let console = VZVirtioConsoleDeviceSerialPortConfiguration()
        console.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: nil, fileHandleForWriting: log)
        config.serialPorts = [console]
        try config.validate()
        return config
    }

    /// Always the same one, because macOS keeps an IP address reserved for every address it has seen.
    private func macAddress() -> VZMACAddress {
        let key = "macAddress"
        if let kept = UserDefaults.standard.string(forKey: key).flatMap(VZMACAddress.init(string:)) { return kept }
        let new = VZMACAddress.randomLocallyAdministered()
        UserDefaults.standard.set(new.string, forKey: key)
        return new
    }

    // MARK: Stopping

    /// Stops the containers and the VM. Takes 25 seconds or so at most.
    func stop() async {
        attempt += 1
        state = .stopping
        await powerOff()
        state = .stopped
    }

    private func powerOff() async {
        guard let vm else { return }
        closeDashboard()
        let deadline = Date(timeIntervalSinceNow: 20)
        var accepted = false
        while self.vm === vm, vm.state != .stopped, vm.state != .error, Date() < deadline {
            if !accepted {
                accepted = await ask(vm, GuestPort.control, "shutdown", timeout: 3) == "ok"
                if !accepted, vm.canRequestStop { try? vm.requestStop() }
            }
            await pause(0.2)
        }
        guard self.vm === vm else { return }
        if vm.canStop {
            note("the VM did not shut down in time, so it was stopped")
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let once = Once(c)
                vm.stop { _ in once.finish(()) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { once.finish(()) }
            }
        }
        forget(vm)
    }

    private func closeDashboard() {
        loopback?.stop()
        loopback = nil
        following?.cancel()
        following = nil
        forwarder?.closeAll()
        forwarder = nil
        portProblems = []
    }

    private func forget(_ gone: VZVirtualMachine) {
        guard vm === gone else { return }
        closeDashboard()
        vm = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func fail(_ reason: String) {
        attempt += 1
        note(reason)
        closeDashboard()
        state = .failed(reason)
    }

    func guestDidStop(_ gone: VZVirtualMachine) {
        stopped(gone, "The Linux system that runs your containers stopped.")
    }

    func virtualMachine(_ gone: VZVirtualMachine, didStopWithError error: Error) {
        stopped(gone, "The Linux system that runs your containers stopped: \(error.localizedDescription)")
    }

    private func stopped(_ gone: VZVirtualMachine, _ reason: String) {
        guard vm === gone else { return }
        forget(gone)
        switch state {
        case .starting, .running: fail(reason)
        case .stopped, .stopping, .failed: break
        }
    }

    // MARK: Talking to the VM

    /// Corrects the VM's clock, which stands still while the Mac sleeps.
    func setClock() async {
        guard let vm else { return }
        let answer = await ask(vm, GuestPort.control, "time \(Int(Date().timeIntervalSince1970))", timeout: 5)
        if answer != "ok" { note("could not set the clock: \(answer ?? "no answer")") }
    }

    private func ask(_ vm: VZVirtualMachine, _ port: UInt32, _ line: String? = nil, timeout: Double) async -> String? {
        guard let fd = await connect(vm, port, timeout: 2) else { return nil }
        return await withCheckedContinuation { c in
            DispatchQueue.global().async { c.resume(returning: CapillaryCore.ask(fd, line, timeout: timeout)) }
        }
    }

    /// Opens a connection to a port in the VM. Returns a socket that the caller has to close.
    private func connect(_ vm: VZVirtualMachine, _ port: UInt32, timeout: Double) async -> Int32? {
        guard vm.state == .running, let device = vm.socketDevices.first as? VZVirtioSocketDevice else { return nil }
        return await withCheckedContinuation { c in
            let once = Once(c)
            device.connect(toPort: port) { result in
                guard case .success(let connection) = result else {
                    once.finish(nil)
                    return
                }
                // The connection object closes its socket when it goes away, so keep a copy.
                let fd = fcntl(connection.fileDescriptor, F_DUPFD_CLOEXEC, 0)
                connection.close()
                if !once.finish(fd >= 0 ? fd : nil), fd >= 0 { close(fd) }
            }
            // If nothing listens on the port, there may never be an answer.
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once.finish(nil) }
        }
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// Adds a line to the log, which otherwise has the VM's console.
    private func note(_ text: String) { try? log?.write(contentsOf: Data("app: \(text)\n".utf8)) }
}

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
