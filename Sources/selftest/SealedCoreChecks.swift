import VitalsRule

/// The rule itself is checked in core/test/check.c. This holds that Swift reaches the sealed core and
/// that its types arrive as they are meant.
func runSealedCoreChecks() {
    let now: UInt64 = 600_000_000
    let lists = vc_mail_list(readable: true, read_us: now)
    var agent = vc_agent()
    agent.on_this_mac = true
    guard vc_row_of(agent, lists, now) == VC_ROW_PROTECTED else { fail("sealed core: what is not known is not touched") }
    agent.touch = VC_TOUCH_FREELY
    guard vc_row_of(agent, lists, now) == VC_ROW_WAKE else { fail("sealed core: an agent without an address") }
    agent.subagent = true
    agent.listed = true
    guard vc_row_of(agent, lists, now) == VC_ROW_SUBAGENT else { fail("sealed core: a subagent looks like a main agent") }
    let step = vc_sign_in_step(vc_deadline(), agent, lists, VC_DELIVERED, now)
    guard step.due == VC_DO_NOTHING, vc_seal() != 0 else { fail("sealed core: a subagent is never told to sign in") }
    let touch = { (name: String) in name.withCString { vc_touch_of(VC_PLATFORM_CLAUDE, [$0], 1, false) } }
    guard touch("@worker-1") == VC_TOUCH_FREELY, touch("@cordinator") == VC_TOUCH_NEVER,
          vc_touch_of(VC_PLATFORM_NEON, nil, 0, false) == VC_TOUCH_BY_HAND else { fail("sealed core: a protected session") }
    print("ok    Swift reaches the sealed core")
}
