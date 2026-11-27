import VitalsKernel

enum DotfilesCLI {
    static func run(arguments: [String]) -> Int32 {
        guard arguments.isEmpty else {
            Printer.err("usage: vitals dotfiles")
            return 2
        }
        let checks = DotfilesStatus.read()
        for check in checks { Printer.out(check.line) }
        return checks.allSatisfy(\.passed) ? 0 : 1
    }
}
