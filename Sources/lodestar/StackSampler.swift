import Darwin
import Foundation

/// Between suspend and resume nothing may allocate, log or look up symbols: the suspended thread may hold that lock.
struct StackSampler {
    let thread: thread_t
    let stackLow: UInt
    let stackHigh: UInt

    static let depth = 64

    static func current() -> StackSampler {
        let me = pthread_self()
        let high = UInt(bitPattern: pthread_get_stackaddr_np(me))
        let size = UInt(pthread_get_stacksize_np(me))
        return StackSampler(thread: pthread_mach_thread_np(me), stackLow: high - size, stackHigh: high)
    }

    func addresses() -> [UInt]? {
        guard thread != pthread_mach_thread_np(pthread_self()) else { return nil }
        let buffer = UnsafeMutableBufferPointer<UInt>.allocate(capacity: Self.depth)
        defer { buffer.deallocate() }
        var state = arm_thread_state64_t()
        var stateCount = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        var count = 0
        guard thread_suspend(thread) == KERN_SUCCESS else { return nil }
        let read = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(stateCount)) {
                thread_get_state(thread, ARM_THREAD_STATE64, $0, &stateCount)
            }
        }
        if read == KERN_SUCCESS {
            buffer[0] = Self.strip(UInt(state.__pc))
            count = 1
            var frame = UInt(state.__fp)
            while count < Self.depth, frame >= stackLow, frame + 16 <= stackHigh, frame & 7 == 0 {
                let words = UnsafePointer<UInt>(bitPattern: frame)!
                let caller = words[0], returnAddress = Self.strip(words[1])
                guard returnAddress != 0 else { break }
                buffer[count] = returnAddress
                count += 1
                guard caller > frame else { break }
                frame = caller
            }
        }
        thread_resume(thread)
        guard read == KERN_SUCCESS else { return nil }
        return Array(buffer[0 ..< count])
    }

    /// Strip pointer-authentication bits from return addresses: a user address fits in 47 bits.
    static func strip(_ address: UInt) -> UInt {
        address & 0x0000_7FFF_FFFF_FFFF
    }

    /// Return addresses point just past their call, so each is looked up one byte back.
    static func names(_ addresses: [UInt]) -> [String] {
        addresses.enumerated().map { index, address in
            name(of: index == 0 ? address : address &- 1)
        }
    }

    static func name(of address: UInt) -> String {
        var info = Dl_info()
        guard address != 0, dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0 else {
            return String(format: "0x%lx", address)
        }
        let image = info.dli_fname.map { URL(fileURLWithPath: String(cString: $0)).lastPathComponent } ?? "?"
        guard let symbol = info.dli_sname else {
            return "\(image) +\(address &- UInt(bitPattern: info.dli_fbase))"
        }
        return "\(image) \(shortened(demangled(String(cString: symbol))))"
    }

    static func demangled(_ symbol: String) -> String {
        guard let readable = symbol.withCString({ swift_demangle($0, strlen($0), nil, nil, 0) }) else { return symbol }
        defer { free(readable) }
        return String(cString: readable)
    }

    static func shortened(_ name: String, limit: Int = 160) -> String {
        name.count <= limit ? name : String(name.prefix(limit)) + "…"
    }
}

@_silgen_name("swift_demangle")
private func swift_demangle(_ mangledName: UnsafePointer<CChar>?, _ mangledNameLength: Int,
                            _ outputBuffer: UnsafeMutablePointer<CChar>?,
                            _ outputBufferSize: UnsafeMutablePointer<Int>?, _ flags: UInt32) -> UnsafeMutablePointer<CChar>?
