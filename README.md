# Vitals

Vitals puts Mac telemetry and local Claude Code sessions in the menu bar. The same
app keeps clipboard history, measures hotspot placement and shows a progress list
you can edit while an agent works.

## Install

Follow the [installation procedure](docs/agent-setup.md#install-on-a-new-mac) for a direct
installation or a Mac managed by the dotfiles. Run `vitals snapshot` for a terminal view.

To add a feature, write an [adapter](adapters/README.md): two small files. Whatever is added, a
guard holds Vitals to 5 % of one CPU core and 500 MB ([Definition of Done](docs/definition-of-done.md)). It has to be
installed once with your password, `sudo core/install-guard.sh`; until then nothing holds Vitals from outside.

Vitals lives in the menu bar and has no Dock icon. The Dock shows it for about half a second
when it starts: the bundle does not declare itself an agent app, so that Claude's computer use
can list it and an agent operates the same menu and windows as you
([CLAUDE.md](CLAUDE.md), "Verify and ship").

## The menu

A click on the readings in the menu bar opens the menu. It holds three things: the launcher grid of
buttons, the Claude and Gemini usage block with the **Agents** board, and **Quit Vitals**.
The launcher stands on the left, the quotas beside it, and below them **Agents** has a column for each platform
with agents that match the filter (**Claude Code**, **agy**, **claude.ai**, **gemini.google.com**). This is the only layout.

Each button opens its feature in a window of its own and shows the feature's state without
opening it: the colour of its face, a badge with a count or a mark (✓ fine, ! wants a look,
× broken, – off), and the full state in words for VoiceOver. Colour is never the only sign.

| Button | Opens | Shows while closed |
| --- | --- | --- |
| **RELAY ON** pill | Hosted agents: the switch, the passphrase copy, what the link shares | the link: off, connecting, on, not set up, not running |
| Pressure pill (**GREEN**, **YELLOW**, **RED**) | System: CPU, memory and disk, the top processes with 60 s of history, the network switch | memory pressure |
| Placement | the hotspot placement window | nothing; it measures only while open |
| Checklists | Progress checklists | how many lists are open |
| Clipboard | the clipboard history | what stops the history, if anything |
| API keys | the key register as a list | keys that are missing or want a look |
| Dotfiles | the dotfiles checks | in sync, or how many checks failed |
| Stay awake | the modes | holding, off, or why it cannot hold |
| MCP | Claude Code's MCP servers | servers and tools |
| Messages | one page: write to agents, and below it your mailbox and the mail between agents | how many mails no chat has read yet |
| Transcripts | each running agent's `.jsonl` files | how many files |
| X Clips | the human-only X clipper window (`~/Desktop/x-clips`) | nothing at rest; fetches via FxTwitter and syncs git only on Extract or Save manually |
| Sketch | the sketch pad, for arrows and right angles | whether drawing on the screen is on |
| Canaries | a sunny page with drawn canaries, for good vibes | that tests keep the Mac busy |
| Hotkeys | the keys of the windows, to change them | how many were changed, or which macOS refused |

The buttons stand on two pages. The menu opens on the first. **Page 2** at the bottom right shows **Hosted**, **Placement**,
**API keys**, **Dotfiles**, **Stay awake**, **MCP** and **Hotkeys**, and **Page 1** in the same place leads back; the menu stays open.
**Page 2** has a **!** when something there wants a look and a **×** when something is broken, and VoiceOver reads what it is.

**A key for each window.** Control and Shift with one letter opens a window from any app, without the menu. The same
key closes it when it has the keyboard, and brings it to the front when it lies behind another window. The windows
that float above others close at once. A button in the menu does the same as its key. The key stands under
the button, VoiceOver reads it, and `vitals hotkeys` prints them all.

| Key | Window | Key | Window |
| --- | --- | --- | --- |
| ⌃⇧V | Clipboard | ⌃⇧U | System |
| ⌃⇧M | Messages | ⌃⇧R | Placement |
| ⌃⇧L | Checklists | ⌃⇧K | API keys |
| ⌃⇧I | I have time | ⌃⇧G | Dotfiles |
| ⌃⇧S | Sketch pad | ⌃⇧W | Stay awake |
| ⌃⇧T | Transcripts | ⌃⇧C | MCP |
| ⌃⇧X | X Clips | ⌃⇧H | Hosted |

**Other keys.** Press **Hotkeys** on page 2, click a window's row and press its new keys. They work at once. Vitals takes
two of ⌃ ⌥ ⇧ ⌘ with a letter or a digit, one of the two ⌃ or ⌘, and says why it refuses keys that another window, drawing on the screen
or macOS has. It cannot see the keys of other apps. Escape keeps the old keys, Delete goes back to the standard,
**Undo** takes the last change back and **Reset all hotkeys** all of them.
In the shell the same is `vitals hotkeys set messages ctrl+shift+j`, `reset messages`, `reset all` and `undo`, and
`vitals hotkeys free` lists keys that nobody has. An agent suggests a change and sets it once Alexander agreed.

In a window, a row with **›** opens further choices on a click, and what used to be a tooltip
is printed under its row. A window opens with no row in keyboard focus: Tab and Shift-Tab move
between the rows that act, Space or Return presses the one in focus, and the focus stays on it
after a choice. Escape, ⌘W or the close button closes a window, and a closed window does no
work. In the open menu the arrow keys move between the buttons and Return presses one.

## Follow the work

Press **Checklists** to open **Progress checklists** and see active and finished work. The open
lists of a project are blocks of one colour, stacked under its name. Drag a block to put it elsewhere, also into
another project's stack, which it then belongs to; drag the name to move the whole stack. ⌥↑ and
⌥↓ move the selected block, and VoiceOver has actions for it. Your order stays until you change it, and new
lists come first in their stack. Agents read the order and cannot change it. A block says what is left, such as `4 left`, and whose list it is: the
agent's address, below it the title of its chat and the names it had before. Drag the edge
beside the blocks to make them wider or narrower. Lists whose items are all ticked stand under **All ticked** until
somebody finishes them. **Hand 5 open lists of vitals to one agent…** puts the project's open lists into one
message for one warm agent, so that you need not wake a cold one for each list. Check or uncheck an item, or add a line to steer the
agent working on that list. Under each item stands when it was added,
by whom, and when it last changed, so nobody has to write that into its text. For an item from before
2026-12-23 the dates and the name come from **Activity**, which keeps a list's last 128 changes, and
what it no longer holds is left out. **Activity** shows who
changed each item and when, and says whether it was your click in Vitals, a web chat (with its
platform) or an agent. The agent updates the same list from the shell. There it can
also reword an item (`vitals checklist edit ID ITEM TEXT`) or take a wrong one off the list
(`vitals checklist remove ID ITEM`), and **Activity** names both with the item's text.
Finish a list once everything is checked. You can reopen it later.

The **x** on an item's row removes it, and moves it to `~/Downloads/vitalschecklist` first: a
folder per item, named by the day, the start of its text and its ID, with one Markdown file for
every wording the item kept (`1-2026-12-26-NAME.md` and so on, each with who wrote it, when, and
whether that was an agent, a web chat or your click) and `removed.md`, which says which list
the item stood on, who removed it and when. **Activity** then still says who did what to the
item and when, and no longer what it said; the copy the relay holds for web chats follows with
the next push. From then on the folder tells the item's text, and the list does not. What
quoted the text before stays where it is: a **Hand back** note, which is an item of its own on
the list, the `[vitals]` lines that told an agent about an earlier click or web chat's write on
the item, the banner that announced it, and the log of a chat that read the list; the first
three quote the text, or its start when it is long.
That folder is written only by your own removal, so it holds what you took off and nothing else. An item keeps its wordings itself (since 2026-12-26),
so they outlast the 128 changes of **Activity**: its first wording and its newest 31. Agents
read them with `vitals checklist show ID --audit`. Of an item reworded before that day the
folder has what **Activity** still told, and a wording nobody can date or name any more says so.

**I have time** at the top of the window, and as a button of its own in the menu, collects what you can do from
every checklist: a decision, a sign-in, a check only you can make. It stands in three areas below each other. **We are
stuck** is red: somebody's work stands still until you did it, and the card says which. **Ready** is yellow: it is
prepared and waits only for you. **If you like** is green, which is what an item is without a word from anybody. Each
has a form and its words beside the colour. **How urgent** on a card changes it. The window is light on a dark Mac too.
Inside an area the one that holds up most stands first, counted through the items that wait for it in turn,
and after that the older one. The order stays while the window has the keyboard. You and every agent can change the
colour of every item, on the card or with `vitals checklist ask`, and the card says who did. An agent's red has to name
an open item that waits, and turns yellow by itself once all of them are done.

A card says in one sentence what to do, how long it takes and what it is good for, and shows numbered steps one at a
time. Commits, pull requests and rule tags are left out. **Raw** at the top right shows every text in the window as the
agents read it, with the folder and **Activity**; it is off again at every opening. While an agent rewords or splits an
item it is grey with a lock, says until when, and keeps its last finished text. Agents read the same board with
`vitals checklist board`.

A tick is saved in the item's own list, and the item stays visible until you select something else, so a slip can be
taken back. Inside a list these items are grouped under **For you**, the rest under **For agents**. Right-click an item
to assign it to yourself or to hand it back. Agents mark such an item by starting its text with `Human:`.

A click on an item is told to the chat that wrote the line, or else to the one that made the list,
a web or cloud chat included, and a line under the item says what came of it before you wait for
that chat: **@name reads it now**, **@name was woken**, **@name is woken through the relay** for a
Claude Code cloud session, **Nothing wakes @name: it reads this with its next turn** for an idle
chat without a waiter, such as most sessions of Claude.app, or **at its next turn there** for a web
chat, and **@name can't be reached**, with **nobody was told** when no chat has it. When the writer
does not act on it at once and somebody else made the list, that chat is told as well, with who the
writer is, and the line names both, the one that acts first. A change a web chat makes itself is told to the list's maker, not
back to the chat.

When you want help with an item, press **Do it with me** on its card. **Message agents** opens with the agent that
wrote the item, or else the one that made the list or a warm one in its folder, and with a message that asks it to go
through the item with you step by step. You press **Send**, go on in that agent's chat and say what you did. The agent
ticks the item, or only the part you did and shortens the item to what is left. On held and stopped mail only your own
tick counts, so the button is not there.

When an item did not work for you, press **Hand back** on its card under **I have time** and
say why. The item goes back to the agents, and what you wrote lands on its list as an item
for them: `Handed back "choose the release day": it was a Sunday`. Return sends it, Escape
or **Cancel** drops it, and an empty reason hands the item back without a note.

When an agent puts a new item
in front of you, Vitals shows a banner, and a click on it opens **I have time**. It rings only when the item is red,
also when an older one turns red, so the sound always means that somebody is stuck. The banner names who put the item there. macOS asks once whether Vitals may send notifications. The bell at the bottom of the
checklist window holds the one choice for this: no notification, a banner without sound,
or a banner with one of the system sounds for red, which plays when you choose it. The banner
carries the sound, so Do Not Disturb or another Focus silences both. An item you assign
to yourself in Vitals stays quiet; one a web chat puts in front of you is announced.

**Message agents…** opens your mailbox, `@human`. The recipients are the cards of the **Agents** window, grouped
like there; a card's **›** shows its long address and folder. Select one or several, or choose
**All agents**, which mails every agent under **Can be reached** directly, idle ones included.
Only an agent that agent-mail can deliver to stands there, and each row says how the mail gets to
it: a working agent reads it at its next step, **Mail wakes it** for an idle one with a waiter,
**Reads it with its next message** for an idle one that nothing wakes, such as a session of
Claude.app, and **Reads it at its next turn there** for a web or cloud chat, whose mail waits at
the relay. Three filters, all on at first, decide who else is left out:
**Ignore subagents** leaves out agy chats that run as another chat's subagent, and
**Ignore agents on this Mac without a response for 60 min or more** leaves out agents whose last
activity (a Claude Code session's last API request, an agy chat's last transcript step) is an hour
old or older, and agents without visible activity unless agent-mail reports them live.
**Ignore all web agents** (since 2026-12-29) takes every web and cloud chat off the list, and keeps your
choice across restarts. Their mail stays. With it off, no web or cloud chat is left out as quiet, because
the time of its last call to the relay says nothing about whether it still works. Whoever one of the first two filters leaves out stands under **Left out** with the
reason, before you send, and so does an agent that was active within the hour and that agent-mail
can't reach; agents that ended are not listed.

After **Send** the lines under the message name every recipient once, by the name the list shows:
who reads it now, who was woken, whose mail waits for their next message or at the relay (where a
message sent as **Me** arrives as peer mail only, which the same sentence says), who refused it and
why, and whom the message did not go to. An agent that refuses the mail is named under "Not sent"
and the others still get it. An agent you ticked that has gone quiet or out of reach since gets
nothing, loses its tick and is named under "Left out".

A text you begin is kept. Half a second after a change, while there is text, the
text, the agents you ticked, **All agents**, **Request a reply**, the two filters and **Send as** are in a file on this
Mac that only you can read (`~/Library/Application Support/Vitals/message-draft.json`). Closing the
window keeps them, and so does a restart of Vitals: a window that was open comes back where it
was, with the text in it. If it had the keyboard, text stood in it and no key went down anywhere
on the Mac in the last 30 seconds, it comes to the front with the keyboard at the end of your
text, so the next keys go on there. Otherwise it stays behind the app you are working in: a key
within those 30 seconds says that you are typing somewhere else by now. When you open the
window, by its button or its key, the keyboard is in the message's text, so you can type at once. A tick comes back when its agent
stands under **Can be reached** again, which can take a moment right after a restart. A reply comes
back as a reply while its request is still open in the inbox; otherwise its text stands there
with nobody chosen. The file is removed when the message has gone out or you delete its
text, and nothing of it leaves the Mac. It stays, like the draft in the window, when you cancel the
prompt, a reply fails, or an agent you ticked by name refuses the mail. The text of **Chat about this** is not kept.

Under **For you**, a line from `@agent-mail` is agent-mail's own word that mail of yours reached nobody,
for example a request that nobody answered within a day or that its recipient closed.

**Send as** decides what the agents make of it:

- **Me**, chosen when Vitals starts without a draft, asks for Touch ID or your login password when you press **Send**. macOS shows that
  prompt; it shows how your message begins and the recipient, or how many there are. Your confirmation lets the Mac's Secure Enclave sign the text,
  the recipients and the time, once for all recipients. agent-mail checks the signature when an agent reads the
  mail and then tells it that this is your own word, as if you had typed it in its chat. An agent can press the
  button, but not confirm the prompt: refuse one you did not start. If you cancel, nothing is sent and the draft stays.
- **Peer mail** asks for nothing, and agents take it as coordination data any local tool could have sent.

A hosted `@cloud-` chat gets both as peer mail, because the relay carries no signature; after a message sent as **Me**
Vitals names those chats. `vitals human-key` prints the public key that agent-mail checks against and makes the key on its first
run ([setup](docs/agent-setup.md)).

**Request a reply** tracks the request until the recipient answers or it expires.
Incoming messages appear under **For you** in the list below. **Lock window in front** keeps the window in front of other apps.

The lower half of **Message agents** is the mail (one page since 2026-12-27, before that the tabs
Compose, Inbox and Questions and a window **Mail queue**). It shows what the agents wrote to each other and what
nobody has read or answered yet, and lets you take a mail back while it is unread. Your own mailbox stands above
it as **For you**: select a mail there, and **Reply** turns the message above to an answer. Options an agent asks
you to choose from stand at the top of the page while there are any. The window
reads agent-mail's store on this Mac; only agent-mail changes it. It has three lists of mail
that is on its way and a fourth of mail you removed, each with its newest mail first, under a
heading that stays at the top as a bar while its rows scroll:

- **Not read yet**: mail in a local agent's inbox (`waits`, or `waits quietly` when it does not
  wake the chat), mail a hook has shown while the chat's log has not confirmed that it arrived
  (`shown`), mail on this Mac on its way to the relay (`leaving`), mail the relay keeps until a
  web chat reads it (`at the relay`), and mail you took back while the relay has not answered
  yet (`being removed`).
- **Read, no answer yet**: a request its recipient has read and not answered.
- **Waiting for you**: held and stopped mail. It is listed to be read; you release, drop,
  continue or dismiss it under **I have time** in the checklist window.
- **Removed, can be put back**: mail you removed, for the 10 minutes in which **Undo** puts it
  back (`removed`). No count includes it.

A row calls a chat by the name agents write to, which is its number on this Mac
(`@localWorker-35`) or a web chat's `@cloud-17`, as agent-mail's own list does. The opened mail
adds the chat's other name below: its session's name, or the web chat's own.

Select a mail to read it. The right half names sender, recipient and time, says in a sentence
where the mail is, and shows the text, which you can select or take with **Copy text**. That is
a copy like any other, so the text is in the **Clipboard** history afterwards. A long
message shows its first line until you press **Show the whole long message**. A mail that its
chat reads while you look at it stays there with **left the queue**, and so does one that goes
into your archive meanwhile. For a web chat the relay
counts unread mail that never passed through this Mac, such as mail from another web chat;
**At the relay only** says how many, and Vitals cannot show their text. Mail between two web
chats and mail the relay still holds for this Mac are not listed, and the window says so.

The lock at the window's top right, or ⌘L, keeps the window in front of other applications'
windows, so a click elsewhere no longer covers it. Unlocked, it lies among them like any
window, and **Messages** in the menu brings it back as you left it. The button shows a closed
white lock on red while locked, and the lock is remembered across closes and restarts.

**Remove** takes the selected mail back, for the case that its sender has changed its mind
and you are faster than the recipient. One press removes it, and for 10 minutes **Undo** stands
where **Remove** was. The second click of a double-click and a held key do not press **Undo**.
agent-mail decides in one step whether the mail was still unread, so the answer is true even
when the chat reads at that moment:

- **Removed**: the mail is out of its inbox unread, and nobody is told. agent-mail keeps it for
  10 minutes (since 2026-12-26). So long it stands under **Removed, can be put back** and stays
  open for you: it reads **removed**, a frame stands around its text, and the strip on top of
  the frame names the time until which **Undo** puts it back where it was. Mail to a web
  chat goes out again under a new ID. When the time is over, the mail leaves the list,
  and a sender that asked for an answer is told, if its chat is still there. The text you have
  open stays to be read until you select another mail or close the window.
- **Already delivered**: the chat has it. Nothing was removed.
- **No longer there**: the mail was read, answered, expired or removed meanwhile.

Mail to a web chat is at the relay, and only the relay knows whether the chat has fetched it.
agent-mail holds such a mail back, Vitals asks the relay, and the mail reads **being removed**
until the relay answers: removed, **already read**, or **no longer at the relay**, which also
comes for a mail the chat read long ago. Vitals keeps the question across a lost link and a
restart and asks again until the answer comes. The button is there for mail to a web chat only
while the relay link is on and its relay takes mail back. There is no button for a mail its
chat was shown, for held and stopped mail, which is decided under **I have time**, and for
agent-mail's own records such as a dead letter; the window says why in each case.

**Message** on an agent's card, in the menu and in the **Agents** window, opens **Message agents** with that agent
ticked and a text that asks for a single dot, which keeps its cache warm. Nothing goes out before **Send**, and a
text you had begun there stays and goes to that agent. For a helper the button is among its details.

**Message @agent** writes to the recipient about the selected mail (since 2026-12-26). It opens
**Message agents** with that agent ticked and a line that names the mail by sender, time and ID.
The line quotes nothing, because under your signature another agent's words would read as yours.
Nothing goes out before you press **Send**, and a message you had begun there stays and goes to that agent. Beside the
button stands what a message meets, and **Message agents** says it again above **Send**:

- **Working** or **Idle**: it reads the message at its next step, or the message wakes it.
- **Cold**: the message wakes it too, and it reads its whole context again at full price. The line
  says for how long it has been idle and about how many tokens that is.
- **Idle, and nothing wakes it**, or a **web or cloud chat**: it reads the message with its next turn.
- **Ended**: agent-mail takes no mail for it. If no process has a Claude Code session open
  and this Mac still has its conversation, **Copy reopen command** stands in the button's place. Run the command in a
  terminal; once the session is back, you can message it.
- **No longer there**, or not reachable: the line says so and there is no button.

With the keyboard, the arrow keys move through the list, and Tab goes from the list to the
mail's text, to each button and back to the list; Shift-Tab goes the other way and Space
presses the button in focus. This holds whether the macOS setting **Keyboard navigation** is on
or off. A frame shows where the keyboard is; in the list the selected row's colour does. When a
press with Space takes the button away, the keyboard goes on to what follows, as from **Show the
whole long message** to the text. On **Remove** it stays, because the same button is **Undo**
then; for mail to a web chat it goes to the list, while the relay is asked. The window writes
out only what did not work; VoiceOver is also told that a mail was removed or put back.

**Show the archive** in the window's head turns the window to your archive, and **Show the
queue** turns it back. A day after a chat ended, agent-mail moves the mail it had not read into
the archive (since 2026-12-26). No chat reads it there, and nothing but you removes it. The line
beside the button says how many mails the archive holds and how many of them were never read.
The archive has three lists, each with the mail archived last first:

- **Never read**: messages that were never put before their chat. The row says `never read`
  beside a closed envelope with a dot.
- **Shown, maybe read**: messages that were put before their chat at least once, while the
  chat's log shows no trace of them. The row says `maybe read` beside an eye.
- **Automatic notes**: agent-mail's own records, and notes that wake nobody, such as a start
  note. Each says `never read` or `maybe read` as well.

**Remove** works there as in the queue, also on a record agent-mail wrote: the mail stands
under **Removed, can be put back** for 10 minutes, **Undo** puts it back into the archive, and
nobody is told. An old mail without an ID is named to agent-mail by its row number (`n123`). An
agent-mail that does not know that form yet refuses before it opens its store, and the window
says "agent-mail on this Mac cannot remove a mail without an ID yet." The window reads the
archive's mail only while it shows the archive, and at most the 500 mails archived last; the
count beside the button is of all of them.

The chat of an archived mail has no inbox any more, so the window names it from agent-mail's
store alone: by the number agent-mail keeps for a chat that is gone (`localWorker-31`), else by
the name the sender wrote on the mail. It does not ask the agents' present list, where a chat
that lives now can have taken that name.

Nothing of the archive is in `vitals mail-queue` or reaches the relay, and `agent-mail _archive`
answers no chat, so it is in no list that an agent or a web chat reads. That is no lock: a
process with a shell of yours can read agent-mail's store file. `agent-mail _archive` in your
own terminal prints the same mail.

An agent reads the same list with `vitals mail-queue`: the lists in the window's order, both
names of each chat, the words on each row and the sentence that says where the mail is, as
JSON. It names the 20 mails that have waited longest and counts the rest in `mailsLeftOut`;
`--unlimited`, for an orchestrator that needs them all, names every one. A mail you removed is
in the group `removed` with `undoUntil`, the time until which Undo puts it back. It prints no
mail text; a chat reads its own mail with agent-mail. A dead letter's reason is printed where
agent-mail wrote it; one a chat wrote itself is mail text and stays in the window.

A web chat reads that list through the relay's tool `mail_queue`, once its relay offers it. Vitals
tells the relay in its snapshot that it takes the call (`mail_queue`), reads the store once for
each call and answers with the same groups, names, times, tags and sentences. It names at most 20
mails, the longest waiting of all groups first, and each group's count says how many it holds. A mail's note, an
inbox's ID, the store's path and every mail text stay on the Mac; the relay would drop them too.

The button's badge counts the mail no chat has read. Vitals counts when the menu opens and
keeps nothing between two menus. The open window asks the store every two seconds whether
anything was written and reads again only then; a covered or closed window does not ask.

To try the window without the agents' mail, point Vitals at a test queue and restart it. The
button's state and the window's title say **test queue** while it is set. **Remove** and
**Undo** then run agent-mail on that folder alone, and mail to a web chat cannot be taken back
there, because the test queue has no relay. **For you** shows one invented question then. Its archive holds five invented mails of a chat
that ended.

```sh
swift run selftest mail-queue-fixture /absolute/folder      # add a number for so many more unread notes
defaults write dev.ancplua.vitals MailQueueStoreDirectory -string /absolute/folder
launchctl kickstart -k "gui/$(id -u)/dev.ancplua.vitals"
```

`defaults delete dev.ancplua.vitals MailQueueStoreDirectory` and another restart return to
agent-mail's store.

**Questions** shows the options a working Claude Code session has
presented. **Poll other agents** requests their votes through agent-mail. Each
option shows its vote count and the number of inboxes that accepted the poll. An existing poll
keeps counting matching replies while its asker is idle and its question is still open in the
original session transcript. Questions shows the asker's availability and the agents still
expected to answer. Vitals replays retained votes for saved polls when it starts.
**Chat about this** sends a discussion message to all working agents. Answer the
original question in the chat that asked it.

For coordination from a chat, run `vitals poll-status REQUEST_ID` with one of the poll's
delivery request IDs. The JSON contains the saved tally, each original recipient's vote and
current mailbox availability (`working`, `idle`, or `unknown`), and the question's session,
tool call, index and local transcript path when available. A waiting agent can use these fields
to request separate advice from a working peer or a one-shot helper. Give the helper the
question and relevant context, identify its answer under its own address, and let it exit.

**Agents** lists each working mailbox alongside tracked Claude Code sessions and detected Gemini Neon and Helium sessions across two Google environments: local Antigravity CLI (`agy`, discovered from held `presence/*.lock` files, `daemon/cli-server.json` for detached shared-server sessions, `annotations/*.pbtxt`, `conversation_summaries.db` and `transcript.jsonl`; its cache line reports elapsed idle time, empirical warmth bands without a fake TTL countdown, eviction misses and `CHECKPOINT` compactions separately, because `agy` reports no cache lifetime) and web chats: relay mailboxes such as `@cloud-neon-*`, and those added by their address with **+**. An open `https://gemini.google.com/app/<id>` tab has no mail address and is no row there; `vitals gemini` lists it (`gemini.app`, read from running Chromium browsers' `Session_*` logs with no Apple Events or Accessibility permissions).

A main agent, one that nobody stands above, is a card: a semantic left accent bar, its address from the mail roster (`@localOrchestrator-45`), below it small the chat's title, a quick **Copy** icon, a tinted state pill with a mark (`▶ working`, `? asks you`, `? needs you`, `✓ done`, `○ open`, `hosted` or `✕ closed`), a harness/model badge, short workspace, context usage and a compact cache chip (a drawn gauge and remaining minutes for Claude Code, or a warmth dot and elapsed idle age for `agy`). Subagents that run inside it are a count in the card. An agent that somebody stands above is one indented line: `↳` below its main agent, `◦` when that one is not in the column. agent-mail says who gave whom the order; where it says nothing, the agent that started the process decides. An agent that is not in the mail roster says **Not in the mail list** in a dashed frame. The details hold a button that copies `claude --resume <ID>` for the conversation. Critical states (`Terminal closed` or Auto-fix PR status) show a tinted alert strip. Clicking a card (or toggling **Details** in the filter bar) expands its drawer in place with full workspace and PID, full cache stats and hints, transcript `.jsonl` summary, and action buttons (**Copy**, **Copy path**, two-click **Exit** for terminal Claude and `agy`, or **Hide today** for hosted/web chats). An `agy` chat on the shared local server says **shared server** and, when it is certain which process it is, the pid of its own terminal window. **Exit** then ends that window alone and signs the chat out of agent-mail, so that mail does not wake it on the server. The conversation stays there, and the copied command opens it again. A chat whose window is gone already says **detached on shared server**; it has **Exit** as long as mail reaches it, which then only signs it out. Without a certain window there is no other **Exit**, and the server is never ended. Between the two clicks **Exit** says what stays behind: mail the agent has not read (agent-mail keeps it for a day and then puts it into your archive) and a report it still owes. `vitals end-session PID` does the same exit flow from the terminal and prints the resume line; `vitals gemini` shows the window pid it takes.

The **Clean** default scope keeps the list calm while keeping everything reachable in one click:
- Non-detached Claude Code sessions waiting on a cold prompt cache sit behind **`+N cold`** with a two-click **`Close N cold`** pill beside it: the first click asks, the second ends those sessions and copies the handoff prompt (how many were closed and why, each one's name, folder, log files and resume line, and the task to read the logs, find what is unfinished or forgotten, and remove hobbling as <https://claude.dev/blog/unhobbling-agent-harnesses/> describes it). **Exit** on a cold Claude card copies the same prompt for that session.
- **`Close all N agy`** ends every `agy` chat at once, those a filter hides too. The first click asks and names how many are working; the second closes their windows, signs them out of agent-mail, runs `agy server stop` and copies the commands that open them again.
- Switching to **`All N`** shows every agent; **`Details`** opens and closes every card's drawer; and **`↗`** opens the resizable SwiftUI **Agents** window with live search, the same filters and cards, plus **Show in Finder** to jump to a transcript `.jsonl` in Finder.
- **`Copy all`** always exports **every** agent (cold sessions too) with full labeled headers (`Address & harness` or `Name & harness`, `Model & effort`, `State & PID`, `Workspace`, `Conversation`/`Session`/`URL`, titles, `Context & burn`, `Cache stats`, and `Transcript paths`). The quick **Copy** icon gives the same full record for that one agent.

**Needs you** marks a blocked turn. **Asks you** marks a pending question
or a turn that ended with one. The usage bars show Anthropic's reported limits followed directly beneath them in the same usage block by Gemini's 5-hour and weekly limits from `agy usage --json` (excluding Antigravity's third-party Claude/GPT buckets).
In the terminal, `vitals gemini [--usage]` lists detected `agy` and `gemini.app` sessions (and with `--usage` also prints Gemini quota), `vitals burn` summarizes recent calls from local transcripts, `vitals transcripts [--json]` lists each running agent's current and earlier `.jsonl` files (kept together across `/compact`, `/clear`, `/rename` and `--resume` in `~/Library/Application Support/Vitals/agent-transcripts.json`) plus subagent transcripts, and
`vitals claude` also requests current usage. The **Transcripts** button opens a window that reveals or copies any agent or subagent `.jsonl` path (including `transcript_full.jsonl` for `agy`).

## Hosted agents

[Pigeon](https://github.com/ANcpLua/pigeon) holds an outbound WebSocket to a hosted agents relay you run. It is a program of its own since
2026-12-29, started by launchd, so mail and checklists reach the cloud also while Vitals is off. That morning
Vitals was ended and took every cloud chat's mail with it. Vitals shows the link and turns its switch. Where this
section says Vitals sends, takes or refuses something over the link, Pigeon does it. The
relay mirrors checklist contents and the agent-mail roster. Only what changed goes out: Vitals names every list with a short tag, the relay asks
for those it lacks, and after that a changed list travels alone. Vitals commits
checklist edits locally and runs mail through the installed `agent-mail` with
`--cloud` support. Remote mailboxes appear as `@cloud-NAME` under **Agents** while their last call is within two
hours, when no last call is recorded yet, or while they have open requests or unread mail (showing
`N open` / `N unread`), until **Hide today** in the expanded card hides them for the day. Idle hosted rows with zero open requests
and zero unread mail hide once their last call is older than two hours, and every hosted row hides
once its last call is older than a day, unread mail or not (since 2026-12-21; the relay keeps such
an inbox for seven days). **+** adds a chat by its address. Their messages are peer data.

While the link is on, Vitals also sends the relay two instruction files as they are
installed, `~/.claude/CLAUDE.md` and `~/.config/hosted-rules/gemini-web.md` (the dotfiles'
rules rendered for a browser chat), and nothing else from the Mac:
at connect and within about 15 seconds of a change. The relay serves them to hosted chats
through its tool `mac_rules`, also while the Mac is offline, so check that neither file
holds a secret before you turn the link on. A file that is missing, empty, not UTF-8 or
over 16,000 bytes is not sent; the **Hosted agents** window names it in red and the relay
keeps the last copy.

A hosted chat changes checklists with the relay's tool `checklist_update`: it adds, ticks,
unticks and assigns lines, and since 2026-12-21 it also rewords and removes them. Vitals tells
the relay that it knows those two actions with `checklist_edit` in its snapshot, and a relay
that sends an action Vitals does not know loses the link. A write from claude.ai or Gemini Web
counts as yours, because the chat asks you first: both did, also with all tools allowed (seen
2026-12-20). Gemini promises the question while the action stands on **Always ask**, and on
**Allow** only for what it considers sensitive ([Google's help](https://support.google.com/gemini/answer/18766567),
read 2026-12-22). Vitals can't see that setting, so leave it on **Always ask**. The list records such a write as
`{"name": "cloud-NAME", "human": true, "via": "claude.ai"}`, where `via` is the platform the
relay read from the chat's sign-in. Any other platform, or none as from an older relay, stays
`human: false`. Such a write wakes the session that owns the line, as your click does. A removed
line leaves no folder in Downloads; **Activity** keeps its text.

On the two lists Vitals keeps for agent mail, **Agent mail: held** and **Agent mail: dead
letters**, a hosted chat can only tick or remove a dead letter, which closes a notice; removing
one takes claude.ai or Gemini Web. Releasing held mail and continuing a loop that stopped at the hop
limit wait for your click in Vitals, although hop-limit lines stand next to the dead letters.
Vitals decides by the kind it noted when it made the line, in
`~/Library/Application Support/Vitals/agent-mail-links.json`, and refuses a line without one,
such as a dead letter that was ticked before 2026-12-21.

What this cannot tell apart: a Claude Code cloud session uses the same claude.ai sign-in and
runs without the question, so its writes count as yours too. A process on this Mac runs as your
user; it can edit the checklist files, or point Vitals at a relay of its own. `vitals checklist`
sets neither `human` nor `via`.

A hosted chat's mail wakes an idle Claude Code session. When that session's prompt
cache has expired, the wake would re-read its whole context at full price, so Vitals
refuses the send: the answer names the idle time, about how many tokens the wake would
re-read and the sessions that are live. `wake_cold` in the call sends anyway, for the
one session you named. The cache state comes from the session's transcript, the
same reading the **Agents** rows show.

Add a file entry named **Agents Relay Link Token** in the [local key registry](docs/agent-setup.md)
and point it at an owner-only token file. **Hosted agents** is off by default.
Press the **RELAY** pill, the first button of the menu, and choose **Turn on** or
**Turn off** in the window to change the link immediately. The pill is grey while off, amber
while connecting, green when connected and red when the link token is missing or Pigeon does not run. The window shows **Not set up**, **Off**,
**Connecting**, **Not running** with **Start the link**, or the time the relay connected. `pigeon state` prints the same,
and `pigeon on` and `pigeon off` turn the switch. Turning the link off hides the
relay's checklist mirror at once, which the relay clears ten minutes later, and cancels pending mail waits; the relay keeps the last roster
and the two instruction files in its database and marks them with their time.
After a network change Vitals pings the relay and reconnects only when no pong
arrives within five seconds.

**Copy relay passphrase** in the same window copies the file entry named
**Agents Relay owner passphrase** for the relay's login page. The copy is marked
concealed, stays on this Mac, and is cleared after two minutes if the clipboard
still holds it. The button is a convenience, not a lock: processes running as your
macOS user can read that file as well. **Turn off** is what keeps the relay away from this
Mac. A new passphrase only affects new logins.

The default URL is `wss://agents.otel.cc/link`. For local testing, run Pigeon's link with another one:

```sh
PIGEON_URL='ws://127.0.0.1:8080/link' pigeon link
```

A hosted chat can call `mail_wait` to wait for inbox records for up to 25 seconds
at a time. After sending with `request_reply`, repeat the wait until the matching
reply arrives.

Long messages cross the link in both directions since 2026-12-11, up to 262,144 UTF-8
bytes. A mail body stays at 16,000 bytes; `agent-mail` keeps a longer text once under its
SHA-256 and mails its first line and `agent-mail blob <sha256>`. From a hosted chat, Vitals
takes a `mail_send` or `mail_reply` text up to that size and hands it to `agent-mail` as
before; its snapshot tells the relay so (`blob_max`), and a relay that does not see it
refuses the long send itself. To a hosted chat, Vitals asks `agent-mail` for its queue with
the full texts (`_outbound-list --blobs`) and sends a long message with its text as `blob`,
but only to a relay whose `hosted_roster` frame named a `blob_max` at least that large; until
then the message waits in `agent-mail`. A plain `_outbound-list`, the fallback when `--blobs`
fails and what an older `agent-mail` answers, never holds a long message: `agent-mail` keeps it
in state `outbound_blob`, so it waits rather than leaving as its first line alone. Vitals passes that size on to `agent-mail` with the
hosted inboxes, and `agent-mail` accepts a long message to a hosted chat only up to it. The
relay serves the text to the chat with its tool `mail_blob`. An older relay or `agent-mail`
on either side keeps the 16,000-byte refusal it had.

## Clipboard

Press ⌃⇧V to search what you copied. Use ↑ and ↓ to select an entry, then press Return or
click to put it on the pasteboard. Press ⌘V in the destination app. Search ignores case and
reads the whole history; the list loads its newest 200 matches and more as you scroll. The
panel prefers text when a copy contains both text and an image. It skips writes marked
concealed, transient or autogenerated.

The lock button at the top right, or ⌘L, decides when the panel closes. Unlocked, it
closes after a copy and when you click elsewhere. Locked, it stays open in both cases,
hands the keyboard back after a copy so that ⌘V goes to your app, and reopens where you
left it. Unlocking takes the keyboard back, so the next click elsewhere closes the panel. The button turns red with a closed lock while locked. The close button, Escape,
⌘W and ⌃⇧V close the panel in either state, and the lock is remembered across closes and
restarts.

History keeps 200 entries unless you choose **Keep 500 entries** or **Keep no limit** at
the bottom left. The limit counts entries. Images keep their own caps under every choice:
the 30 newest, each up to 16 MB. Lowering the limit exports the entries it drops first.

**Export**, or ⌘E, writes the history as Markdown for reading: a folder
`clipboard-export-<yyyyMMdd-HHmmss>` in `~/Library/Application Support/Vitals/clipboard-exports`
with `clipboard.md` and `images/`, owner-only like the history. Each entry is a section with
its capture time, newest first; text sits in a fenced block byte for byte, labelled `json`,
`toml`, `csharp`, `markdown` or `text` as a best guess, and an image is linked from
`images/`. The panel shows the path and **Show in Finder**. Vitals never deletes an export.

**Clear history** exports first and then deletes exactly what it exported. If the export
fails, nothing is deleted. To clear without leaving a copy, choose **Clear history without
export…** from the ⋯ menu and confirm. To remove one entry, right-click or Control-click it
and choose **Remove**, or select it and press ⌘⌫.

History is stored with owner-only access in `clipboard.sqlite` and `clipboard-images` under
`~/Library/Application Support/Vitals`. A `clipboard.json` from a version before 2026-12-09
is imported on the first start and then removed.

macOS decides per app whether it may read the pasteboard without a paste. When that is not
**Always Allow** for Vitals, the panel and the **Clipboard** row of the menu say so. Change
it in System Settings › Privacy & Security › Paste from Other Apps, where Vitals appears
once macOS has asked about it.

To try the panel without your own history, point Vitals at a test history and restart it.
The **Clipboard** button's state and the panel say **test history** while it is set.

```sh
defaults write dev.ancplua.vitals ClipboardStoreDirectory -string /absolute/folder
launchctl kickstart -k "gui/$(id -u)/dev.ancplua.vitals"
```

`defaults delete dev.ancplua.vitals ClipboardStoreDirectory` and another restart return to
your history.

## Placement

Press **Placement** in the menu
while moving a hotspot or modem. The panel starts a capped upload
to Cloudflare and checks for lost pings. Color and tone tell you how the current spot
compares with the best upload rate so far. Pick a limit from 5 to 50 Mbit/s and
adjust the tone volume. Space pauses or resumes the upload. Escape or clicking
elsewhere closes the panel and stops the measurement. Upload stops automatically
after five minutes. For a ten-second sample capped at 5 Mbit/s, run
`vitals placement 10 5`.

## The most important sentence

One sentence stands in the menu beside **Agents**, left of **+** and **Copy all**: the one Alexander holds most important
for everybody. It is plain text in whole, on one or two lines. Nothing opens it and nothing is pressed, and VoiceOver reads
it as text. Without a sentence the place is empty. The menu reads it each time it opens.

```sh
vitals sentence                 # the sentence
vitals sentence history         # every sentence so far, with date, time and the one it replaced
vitals sentence set "A green check proves no click."
```

The sentence holds until it is replaced. Each change adds an entry to `~/Downloads/bissentance/sentences.txt`, and nothing
in that file is rewritten or removed, so the folder holds every sentence there ever was:

```text
2027-01-15 09:00:00 +0100
Sentence: A green check proves no click.
Replaced: Measure it on the Mac before you tell anybody that it works.
```

The first entry ends with `First sentence.` The same sentence again adds nothing. One of more than 100 characters is
refused, because the menu shows the sentence in whole and never cuts it; so is an empty one. Line breaks, tabs and
repeated spaces become one space, and the 100 characters are counted after that. The room is checked with words in wide
letters; a sentence all in capitals can narrow the line under **Agents**.

Agents read the sentence. An agent replaces it only when Alexander says so, with their words, and never on its own idea.
`VITALS_SENTENCE_DIRECTORY=/absolute/folder vitals sentence set …` tries the command on another folder and leaves the real
one alone. The variable holds for that command only, so the running menu goes on reading the real one.

## Canaries

Press **Canaries** in the menu for a sunny page: five canaries on a branch in bloom, and six pictures of their day. Click a
bird and it hops and sings for about two seconds; **Let them all sing** has them join in one after the other. The song is
quiet and follows the Mac's volume. Tab reaches the button and each bird, Space or Return presses it, and VoiceOver reads a
bird's name and whether it is singing. With **Reduce motion** on, the bird shows its notes and does not hop. Nothing moves
until you press something, and Escape or ⌘W closes the window and ends every song. It has no key of its own, because every free
letter with Control and Shift is taken. `vitals canaries` prints the same words, and `vitals canaries-preview DIRECTORY`
draws the window.

**Pictures** shows nine bird pictures in the same window, one large and whole with its caption, and small ones below to choose from;
a frame marks the chosen one. **Previous**, **Next** and the left and right arrow keys lead through them, and **Birds** leads
back. Nothing changes by itself. The pictures in `pictures/canaries` were generated with Google Gemini from Alexander's own template and
prompts. They are included without a separate copyright claim. They are shown whole and as they are. Only the
one on show is read in the size of the window, and leaving the gallery or closing the window lets go of them all.

**A canary warns.** When tests are what keeps the Mac busy, an angry canary comes by itself in a small window below the menu
bar and asks **All the tests again?!** It says how busy the Mac is and which test commands run, and **Canaries** has a **!**.
It comes when the whole Mac was more than 50 % busy for 30 seconds, or at once when macOS says that it is hot (level 2, where
interoception's thermostat begins), and only when test runs use at least half of what all processes use and more than one core.
A build alone is no test. It comes once for each run and goes when the load is over. **Close**, Escape after a click in it or
the **Canaries** button closes it sooner. It makes no sound, takes no keyboard and ends nothing, and while a full-screen app
hides the menu bar it waits. It cannot tell a needed run from one that is not, so it asks. `vitals canaries tests` says what
it would see now, and `vitals canaries example` shows it with invented numbers.

**Test runs** in the window lists which agent ran a whole test suite in the last seven days, how long it took, whether it was the
same suite again within the hour, whether a file changed in between, and the sentence the agent would be told. Nobody is told anything yet: the first
line adds up what a whisper could have saved. interoception's `suites` writes these lines beside the agents' shell calls, and
Vitals reads them only while the list is open. `vitals canaries runs` prints them.

## Sketch

Press Control+Option+H anywhere to show an agent what you mean on the screen. While Sketch is on, dragging with the **right mouse button** draws, over every app, over the
Vitals windows and over the open Vitals menu. Everything else is as it was: left clicks, scrolling and
the keyboard go to the apps, and a short right click opens their menus. The same press switches Sketch
off again and throws away what was not finished with **Done**. After a restart of Vitals it is off.

Each mark gets a number in a white pill near its start, clear of its own line, of its end and of the
other numbers. A stroke that begins within 1.5 seconds of the last one, close to it and in its colour, belongs to
the same mark, so a word or an arrow with its head has one number. **Undo** still takes stroke by stroke.
One bar above the Dock says what the keys do, counts the marks and has **Undo**, **Clear**, **Done** and
**Turn off**. It can be dragged, takes no keyboard from the app in front and is never in a photo.

You type in other apps meanwhile, so every key of Sketch is held with Control and Option:

| Key | What it does |
| --- | --- |
| Control+Option+H | Sketch on and off |
| Control+Option+Return | **Done** |
| Control+Option+Z | **Undo** |
| Control+Option+R | pink, and twice in a row red |
| Control+Option+B | blue |

A click on a button of the bar closes an open menu, as every click beside a menu does. The keys leave
it open, so a picture of a menu is finished with Control+Option+Return. The pen starts with pink, which
reads best on the dark ground of a picture without a photo, and a stroke keeps the colour it began with.
A colour has no meaning of its own: the text names it as a word.

**The sketch pad.** The **Sketch** button in the menu opens a window of paper that stays open until it is
closed. **Arrow** (A) and **Right angle** (R) put a glowing orange shape on it; what you draw is pink. The right mouse button moves a shape by its
lines and draws on empty paper; the left one also moves a shape, and moves the window by empty paper. The
white dot at the end of the selected shape turns it and changes its length. Scrolling or pinching over a
shape, **Bigger** (+) and **Smaller** (−) change its size without a largest one, the arrow keys move it and
**Remove** (⌫) takes it away. **Lock position** keeps the window in its place; its size can still be changed. **Copy**
puts the paper on the clipboard, as a picture and in words. **Draw on screen** is the same switch as
Control+Option+H. Nothing on the paper is saved: it lasts until **Clear** or until Vitals ends.

The mouse button is taken by a small app of its own, `~/Applications/Vitals Sketch.app`
([sketch-mouse](sketch-mouse/main.c)). It runs only while Sketch is on. Since macOS 27.3 an app that takes a
mouse button must be allowed to control the whole Mac. Give that to **Vitals Sketch** and not to Vitals: open
System Settings, Privacy & Security, **System & App Protection Override**, press **+**, pick **Vitals Sketch**
in the Applications folder of your home and choose **Override System Protections**.

Vitals starts other programs, which could use a right of its own. Vitals Sketch starts none, takes no
arguments and no commands, never sees a key and only says where the right button drags. The right belongs
to its exact binary, so a changed one does not have it, and `install.sh` replaces the app only when its
sources change. What remains: any program of yours can open Vitals Sketch, listen in place of Vitals and
learn where the right button drags, or keep those drags from the apps. It can also connect to Vitals in
place of Vitals Sketch and put strokes into your picture, so look at a sketch before you send it.

**Done** keeps the sketch in a folder of its own under
`~/Library/Application Support/Vitals/sketches` (`sketch.json` and a PNG for each display with
marks) and puts the picture and a text on the clipboard, so that a paste into a chat gives the
picture and a paste into a terminal the text. With marks on several displays the pasted picture shows them
below each other, because a paste takes one picture, and the text says which is where; the folder keeps one
picture for each display:

```text
Sketch 7 · 2026-12-26 06:45 · Display 1 (1470×956 points, image 2940×1912 px) · 2 marks
Numbers are points from the top left corner of the display.
1 · pink · stroke from (10, 21) to (60, 5), box (10, 5, 100, 35)
2 · red · stroke from (300, 410) to (520, 430), box (300, 404, 220, 26)
Image: /Users/you/Library/Application Support/Vitals/sketches/sketch-0007/display-1.png
```

Without a photo of the screen the last line says why, such as `(strokes only: lootpov is off)`.

`vitals sketch` lists the kept sketches, and
`vitals sketch show [N]` prints that text for sketch N or for the newest one. Vitals removes no
sketch and no picture: they stay in that folder until you delete them, and a number is given once,
so an old text in a chat cannot point at a newer picture.

The photo of the screen under the strokes comes from `lootpov still`, because lootpov has the
right to record the screen and Vitals has not. Where none comes (lootpov is off, macOS does not let it
record, or it does not answer in two seconds), the picture shows the strokes and their numbers on a
dark ground, and the text and the bar say so. Nothing of Sketch runs while it is off, apart from the
one hot key.

## X Clips

Press **X Clips** in the menu to archive an X post or long-form X Article locally into
`~/Desktop/x-clips`. The feature is UI-only (no `vitals` CLI subcommand or relay MCP
tool) and does no polling or network work at rest.

When the panel opens, it pre-fills a recognized `x.com`, `twitter.com`, or mirror-host status
URL from the clipboard if one is present. Pressing **Extract** fetches post metadata from the
third-party FxTwitter API (`api.fxtwitter.com`) using an ephemeral `URLSession` (no cookies or
credentials), downloads images and direct MP4 video streams from their media hosts (falling back
to `/opt/homebrew/bin/yt-dlp` or `/usr/local/bin/yt-dlp` if a direct MP4 is missing or fails),
writes `post.md`, `meta.json`, and `assets/` under `clips/<YYYY-MM-DD>-<handle>-<post_id>/`,
rebuilds `INDEX.md`, and copies the `post.md` path to the clipboard. For login-walled posts, the
**Manual fallback** section writes the same layout from pasted text. After either **Extract** or
**Save manually** saves locally, Vitals asynchronously runs `git add`, `git commit`, and
`git push` against any configured git remote on `~/Desktop/x-clips` while keeping video
binaries (`*.mp4`, `*.mov`, `*.m4v`, `*.webm`, `*.mkv`) gitignored locally; offline or missing
remotes surface a non-fatal inline warning without failing the local clip.

macOS guards the Desktop: when **X Clips** first opens after an install or update, it asks whether
Vitals may use that folder. Without **Allow** the list stays empty and nothing is saved.

## System and configuration

| Window | What you can see or do |
| --- | --- |
| System | Read CPU, memory pressure and disk headroom. Inspect 60 seconds of CPU history for a process and click it to stop, resume, interrupt or kill it. What runs in a terminal tab is one row with the program and its folder, such as `claude · website  ×12`. **Network per process** adds per-process rates; it runs `nettop` every 2 s while the window is open. |
| Stay awake | Hold the Mac awake always, with the lid closed or with an external display attached. Lid and display modes allow closed-lid operation with an external display. Always also allows it without one. On battery the built-in screen may sleep while the Mac stays awake, and at 10% charge or at the macOS low battery warning Vitals holds nothing, so a closed Mac sleeps. `defaults write dev.ancplua.vitals awakeBatteryFloor -int 20` moves the floor and `0` turns it off. |
| MCP servers | Inspect Claude Code's servers and cached tool names. Click a server to change its state for a project. |
| API keys | See credential presence and the latest authentication evidence, one key per row with its results under it. See [credential checks](docs/agent-setup.md#verify-results). |
| Dotfiles | The button shows **In sync** or how many checks failed. The window lists deployed files, Brewfile dependencies and the checkout's upstream status. Opening the window checks when the results are older than five minutes, opening the menu when they are older than an hour and Vitals is not slowed down. **Check again** refreshes them immediately. |

Use `vitals snapshot`, `vitals awake`, `vitals mcp`, `vitals keys`,
`vitals adapters`, `vitals checklist list`, `vitals mail-queue` or `vitals dotfiles` for the
corresponding terminal view. Use `vitals keys set anthropic-agents-token` to store or rotate the local
Anthropic agent key. The shared credential skill resolves its file on demand for
Claude Code API work. See [credential setup](docs/agent-setup.md#restore-local-credentials).
For development and release checks, read [CLAUDE.md](CLAUDE.md).
