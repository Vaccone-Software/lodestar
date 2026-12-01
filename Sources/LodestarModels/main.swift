import Foundation
import LodestarCore
import LodestarMLX
import Stoic
import StoicXPC

Log.stdoutEnabled = false
withAmbient({ $0.instrumentation = CompositeInstrumentation([$0.instrumentation, StoicLog(alsoInfoFor: ["xpc."])]) }) {
    let host = XPCHost(build: Build.id, policy: XPCHostPolicy(idleExit: Models.idleExit))
    let service = ModelsService(host: host, engine: MLXModelsEngine())
    withExtendedLifetime(service) { host.run() }
}
