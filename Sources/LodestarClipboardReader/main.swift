import Foundation
import LodestarClipboard
import LodestarCore
import Stoic
import StoicXPC

Log.stdoutEnabled = false
withAmbient({ $0.instrumentation = CompositeInstrumentation([$0.instrumentation, StoicLog(alsoInfoFor: ["xpc."])]) }) {
    let host = XPCHost(build: Build.id)
    let service = PasteboardReaderService(host: host)
    withExtendedLifetime(service) { host.run() }
}
