// The executable, helper and launchctl paths here are all fixture-only.
import Foundation
import Darwin

@main struct LeaseCheck {
    static func main() throws {
        umask(0o077)
        let scratch=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let hash=CommandLine.arguments[2]
        let pid=Int32(CommandLine.arguments[3])!
        if pid == 0 {
            let standalone = Baseline(build:"none",user:getuid(),targetUID:"dell",eqUID:"EQMOutputCapture",
                                      builtinUID:"builtin",eqLevel:.safe,eqSHA:nil,helperSHA:nil,
                                      plistSHA:nil,receipt:String(repeating:"1",count:64))
            precondition(standalone.matches(target:"dell",owner:getuid(),release:"none"))
            let directory=scratch.appendingPathComponent("standalone")
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
            let ledger=try Ledger(directory:directory,build:"none")
            let owner=Legacy(base:standalone,ledger:ledger,eqPin:"unbound")
            try owner.claim(session:da_login_session(getuid()))
            precondition(!owner.canReturn && ledger.value.ownsLegacy && !ledger.value.helper && ledger.value.eq==nil)
            try owner.resumeHelper()
            precondition(!ledger.value.ownsLegacy)
            print("PASS real lease code without eqMac, helper, service or pins")
            return
        }
        let level=Level(scalar:0.36,muted:true)
        let base=try Baseline(build:"test", user:getuid(), targetUID:"dell",eqUID:"EQMOutputCapture",
                              builtinUID:"builtin",eqLevel:level,eqSHA:digest(URL(fileURLWithPath:Locations.eq)),
                              helperSHA:digest(Locations.helper),plistSHA:digest(Locations.helperPlist),receipt:String(repeating:"1",count:64))
        let before=try Ledger(directory:scratch,build:"test")
        let login=da_login_session(getuid())
        guard login>0 && pid>1 && da_owned_process(Locations.eq)==pid else { exit(9) }
        func observed() -> Bool {
            var birth:UInt64=0
            var stopped:Int32=0
            return da_lease_pid(pid,Locations.eq,&birth,&stopped) && stopped==1
        }
        func reject(_ task:() throws ->Void) {
            do { try task(); exit(50) } catch {}
        }
        let wrong=Legacy(base:base,ledger:before,eqPin:String(repeating:"0",count:40))
        reject { try wrong.claim(session:login) }
        let prior=Legacy(base:base,ledger:before,eqPin:hash)
        reject { try prior.claim(session:login+1) }
        guard !observed() && !before.value.ownsLegacy else { exit(10) }
        try prior.claim(session:login)
        guard observed(),before.value.eq?.pid==pid,before.value.helper,before.value.ownsLegacy else { exit(11) }
        // Reopen the lease after a simulated controller crash.
        let after=try Ledger(directory:scratch,build:"test")
        let next=Legacy(base:base,ledger:after,eqPin:hash)
        try next.claim(session:login)
        guard let mark=after.value.eq,observed(),mark.pid==pid else { exit(12) }
        try after.update { $0.eq=LegacyPID(pid:pid,birth:mark.birth+1) }
        reject { try next.resumePaused() }
        guard observed() else { exit(13) }
        try after.update { $0.eq=mark }
        try next.resumeEQ(openIfMissing:false)
        try next.resumeHelper()
        guard !observed() && after.value.eq==nil && !after.value.ownsLegacy && !after.value.helper else { exit(14) }
        print("PASS isolated signed process stop/resume, digest and session checks, lease reload, PID birth mismatch, mock login helper restore")
    }
}
