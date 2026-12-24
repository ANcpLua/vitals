import VitalsRule

/// The rule itself is checked in core/test/check.c. This holds that Swift reaches the sealed core and
/// that its types arrive as they are meant.
func runSealedCoreChecks() {
    let now: UInt64 = 600_000_000
    let lists = vc_mail_list(readable: true, read_us: now)
    var agent = vc_agent(subagent: false, on_this_mac: true, listed: false, role: VC_ROLE_NONE, asks_human: false)
    guard vc_row_of(agent, lists, now) == VC_ROW_WAKE else { fail("sealed core: an agent without an address") }
    agent.subagent = true
    agent.listed = true
    guard vc_row_of(agent, lists, now) == VC_ROW_SUBAGENT else { fail("sealed core: a subagent looks like a main agent") }
    let step = vc_sign_in_step(vc_deadline(), agent, lists, VC_DELIVERED, now)
    guard step.due == VC_DO_NOTHING, vc_seal() != 0 else { fail("sealed core: a subagent is never told to sign in") }
    print("ok    Swift reaches the sealed core")
}
