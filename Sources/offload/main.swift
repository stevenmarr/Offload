import Foundation
import OffloadCore

@main
struct OffloadCLI {
    static func main() async {
        do {
            let code = try await OffloadCommand.run(Array(CommandLine.arguments.dropFirst()))
            exit(code)
        } catch {
            let message = (error as? OffloadError)?.description ?? String(describing: error)
            fputs("offload: \(message)\n", stderr)
            exit(1)
        }
    }
}
