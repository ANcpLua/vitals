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
    // After a minute on no list a main agent is told to sign in, and a subagent is not.
    let toldAfterAMinute = { (subagent: Bool) in
        var agent = vc_agent()
        agent.on_this_mac = true
        agent.reachable = true
        agent.touch = VC_TOUCH_FREELY
        agent.subagent = subagent
        var step = vc_sign_in()
        for second in UInt64(1)...61 {
            let now = second * 1_000_000
            step = vc_sign_in_step(step.deadline, agent, vc_mail_list(readable: true, read_us: now), VC_NOT_DELIVERED, now)
        }
        return step.due
    }
    guard toldAfterAMinute(false) == VC_DO_TELL_SIGN_IN, toldAfterAMinute(true) == VC_DO_NOTHING, vc_seal() != 0 else {
        fail("sealed core: only a main agent is told to sign in")
    }
    let touch = { (name: String) in name.withCString { vc_touch_of(VC_PLATFORM_CLAUDE, [$0], 1, false) } }
    guard touch("@worker-1") == VC_TOUCH_FREELY, touch("@cordinator") == VC_TOUCH_NEVER,
          vc_touch_of(VC_PLATFORM_NEON, nil, 0, false) == VC_TOUCH_BY_HAND,
          vc_may_touch(VC_TOUCH_BY_HAND, VC_DEED_MESSAGE, VC_WORD_FOR_MANY), !vc_may_touch(VC_TOUCH_BY_HAND, VC_DEED_END, VC_WORD_FOR_MANY) else { fail("sealed core: a protected session") }
    print("ok    Swift reaches the sealed core")
}
