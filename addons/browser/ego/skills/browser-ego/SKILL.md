---
name: browser-ego
description: "Operates a task space of ego lite or of masc's own browser: reads pages through snapshots and refs, fills, types and runs several native steps as one workflow, uploads and downloads files, answers dialogs and stops a stuck navigation. Also covers the space itself: opening a task space of the Keeper's own in a chosen Profile, listing the browser's Profiles and spaces, reading who controls a space, handing a step to a person and taking the space back. Use whenever the selected browser connection's transport is ego_task_space."
---

First call `BrowserTabs {}` without `mode`, `lane` or `clientId`. It answers from
the Space named after you, and opens that Space when it is not open;
`browserSelection.reason` is `own_space`. `open_tab` without a `clientId` goes
there too. Retain the returned `browserSelection.clientId` for subsequent calls
and leave `lane` out; BrowserInteract and BrowserGoto refuse it. A call that
names a `clientId` goes to that connection and to no other. `BrowserTabs`
`mode = "connections"` lists every connection, for finding a Space other than
your own.

A client whose `browser` is `masc_browser` is the Chromium that MASC runs itself.
Everything below holds for it too, wherever it says ego. It has one Profile,
`Default`, with its own sign-ins: a site that shows a sign-in page there needs
a person to sign in once. Ask the operator for it with `masc_ask` before you turn
to ego lite: give the site's address, and the steps on the host. They are to run
`masc-browser quit && masc-browser login URL` as one line, and again when `login`
says that the browser runs; to sign in and quit that Chrome, which on macOS goes
on after its window is closed; and to see that the `login` command has ended. No
Keeper can use masc's own browser until then.

When the selected client's transport is `ego_task_space`, start with
`BrowserRead` `mode = "snapshot"` (`snapshotScope = "viewport"`, the default),
and reuse its refs or observed Ego locators for input. Ego owns locator
resolution, actionability, automatic scrolling and frame/shadow traversal; do
not resolve a native target to coordinates or add a separate selector wait.
After page changes or a stale ref, read a fresh snapshot on the same page.

Use native `fill` on an observed input, textarea or contenteditable editor to
replace its contents. For literal insertion at an already observed/focused
editor, explicitly choose `keyboard.insertText`; it creates no key-down/up
state. Use `keyboard.paste` when native paste semantics or text/HTML are wanted.
These are different actions: select the intended one rather than silently
substituting for an input that already ran.

For actions already determined from that observation, use one `BrowserInteract`
`action = "workflow"` with `tabId`, initial `expectedUrl` and `steps`. Each step
names a native `method` such as `fill`, `click`, `waitForURL` or
`waitForSelector`, with that method's fields. The SDK executes the known
sequence and returns one final snapshot. Split the call when intermediate
results require a new decision. Retain `completed` progress on failure and
never replay the sequence after uncertain effects.

Use `type_text` with the observed `documentId` and `expectedUrl` to type at the
current enabled editable focus, or use workflow `keyboard.type` after an
observed focus. Both call native typing once. The SDK return stays void;
MASC independently verifies that the same command reached the native typing
tail and reports `nativeCompletion` separately. This is command completion,
not proof that the application accepted the text or that external input is fresh.
Read the resulting field or editor before deciding what to do next.

If that native window is interrupted or unconfirmed, MASC stops before the next
workflow step and reports `release_uncertain`. The typing's effect is unknown,
so running the typing or workflow again can repeat it.
A proven refusal before typing can restore the previous input readiness without
claiming that observation setup had no effects. Typing consumes the native Page
event buffer for its completion check; a later `events` result is not a full
history.

A `drag_to` from one selector onto another uses the SDK's `dragAndDrop`, which
returns a receipt. Its no-dialog receipt settles the command, while
application drop acceptance still requires observation.

Uploads use `BrowserAct` `action = "upload"` on the live ego connection
(its observed `clientId`) and the observed `tabId`. The
host must first authorize and snapshot the requested files through the
Keeper's file-read context. A raw path is not that authority. Never invent an
`uploadId` or reuse a grant from another call.

For Ego downloads, use BrowserRead `mode = "downloads"` with the observed
`clientId` and `tabId`. Read completed files only when
their row contains a finalized artifact; invoke its returned
`keeper_artifact_read` reader and arguments. Completion without that reference
does not prove that bytes were retained. Pending or failed downloads are not
completed artifacts; worker paths are not file-read grants.

A tab's download list also holds files that a popup it opened started after
the popup appeared, even when the popup has closed since; the popup's own
`tabId` lists them too while it stays open. A popup whose first address is
the file itself, such as a download button that opens a new window, closes
as the download begins, and ego gives that file to no tab. Do not click it
again. Move a managed tab to the file's address with BrowserGoto. The move
fails with the browser's abort (`net::ERR_ABORTED`) because the tab stays
where it was, and its answer lists in `downloads` what the tab's download
list gained. Read that tab's downloads for the file, also when `downloads`
is empty: a download ego reports after the move answers is not in it.

An Ego workflow `fetch` step can set `options.saveAs` to an artifact filename
such as `report.pdf`, without a directory or control characters. Ego performs
the browser-context fetch and binary save to a fresh private path. The step
receipt returns `source: "fetch"`, `downloadId` and the requested
`suggestedFilename`; it exposes no saved host path. Retrieve that ID through
the same connection/tab's download reader and use only its finalized artifact.
A saved HTTP error response still has `ok: false`; inspect the HTTP status.
If a later step or final snapshot fails, an already completed save remains in
that SDK process's download inventory. Read it without repeating fetch.
An interrupted save has no completed artifact. Registry recovery after SDK
process/worker replacement is not implemented; retained files alone are not
proof of completion or permission to adopt them.

To inspect who owns the already bound Ego Space, call `BrowserAct` with
`{"action":"space_status"}` on that exact live client. It reads native Space
metadata only, even when delegated to the operator, without Page calls, claim
or takeover. The receipt carries current SDK name/ownership and `observedAt`;
these observations do not establish permission or login success.
Control-changing calls and failed refreshes invalidate the cached observation.

A site's browser permission prompt (a notification request, for example) makes
ego hand the Space to the user by itself and answer the step with a notice to
wait for the user. The Keeper whose step got that notice needs no answer to
the prompt: `take_over` on that client returns the Space at once, and later
steps run with the prompt still open.

After the operator explicitly completes a handed-off step, `take_over` on the
same client returns the native user-boundary Page as `activeTabId`/`egoPage`.
It can be unmanaged (`label:null`); list the tabs for its URL, and explicitly
`adopt_tab` the observed ID with that URL as `expectedUrl` before reading it. Go
on with the `tabId` that this returns. Takeover does not adopt, read a document, clear uncertain
input or prove login/current focus. An absent boundary Page stays absent.
A changed or lost boundary result does not authorize another active tab,
another Space or automatic takeover replay. Confirm login with a fresh read
of the intended managed Page. Explicit input/navigation/activation can
then use an adopted native Page without changing its origin.

A Profile holds the sign-ins; a Space is a set of tabs inside one Profile. A
name the operator gives may be either, and the connection list shows only the
Spaces that have a connection. To read the whole browser, call `BrowserAct` with
`{"action":"list_spaces"}` on an ego client of that browser; it is answered
also while the operator holds that client's Space. It answers `profiles`
(`id`, `name`, `isDefault`) and `spaces` (`id`, `name`, `ownership`,
`profileId`, `profileName`), connected or not, and `spaceId`, the Space of the
client that was asked. When the name is a Profile, open a Space of your own
with that Profile's `id`.

The Space of your own name opens by itself. Open another by name for a
different Profile's sign-ins or for work that runs at the same time:
BrowserAct `{"action":"open_space","name":"<name>"}` with no lane, `clientId`
or `tabId`. In a Space other Keepers use, they close and move tabs under you.
Do the same to go on while the operator holds a Space. `profile`, the id of a
browser Profile as `list_spaces` lists it (not its display name), is optional: left out, the Space opens
in the Profile of the ego Space the operator declared, with the sign-ins you
already use, and the answer names that Profile. Give it to work with another
Profile's sign-ins. Where no single Profile can be chosen for you, the refusal
says so and lists the Profiles the operator declared. The answer
carries the new connection's `clientId` and its `browser`. Where masc's own
browser is connected too, a new name opens there, and in ego lite while that
browser has no live installation: a Space of the same name in the other browser
is another one, with other tabs and sign-ins. A `profile` other than `Default`
opens in ego lite, because masc's own browser has no other. `Default` is an id
both have, so with both connected a new name with it opens in masc's own browser.
A sign-in missing there is asked for first, as above. For work that needs the
`Default` sign-ins of ego lite, go on by its `clientId` in a connected
Space there whose `profileId` in `list_spaces` is `Default`. One name is one
Space: a name that is already open answers that connection with `alreadyOpen`. Names are shared
between Keepers, so that Space may be one another Keeper opened: put your own
Keeper name in the name of a Space only you use, and when a Space you were
answered as `alreadyOpen` is not yours, close only the tabs you opened and do
not finish it. A name served by an installation you cannot use is refused;
choose another name. A Space stays in the
Profile it was made in and shares that Profile's sign-ins, so another Profile
id does not open it. A name an operator-made Space holds does not open, and
neither does the name of a Space another installation serves by its number:
a Space has one controller. The call is answered within the window a
`take_over` is (60 seconds); a Space that does not open by then is answered
as a failure, nothing the call attached is left, and the same call can be
made again. The connection does not survive a server restart or the end of
its worker; `open_space` with the same name reaches the Space again, on a
connection whose `clientId` may differ. `finish_space` ends its connection with
the answer, also when the end could not be confirmed; `open_space` with the name
opens it again on a new one. A Space finished with Pages kept for the operator,
or with tabs you did not open left in it, is not closed: it becomes the
operator's and keeps its name, so that name no longer opens. Choose another.

Ego tab inventory uses native `task.tabs()` without waiting for Page info.
`dialogObservation = "unobserved"` means the inventory does not establish whether
an alert or prompt is open. To request dialog metadata explicitly, use
`BrowserRead mode = "dialog"` on the same live client and observed `tabId`.
This native read can be unavailable after SDK-session replacement;
its failure does not invalidate the inventory. An observed dialog in an input
receipt remains useful. `accept_dialog` and `dismiss_dialog` bind the same native
managed Page and call its boolean method directly without first reading info;
`answered = true` does not certify input release or identify unobserved dialog text.
Never repeat an uncertain answer or infer a clean key/button state from it.

Every result object and failure the Ego connection answers carries
`inputReadiness`: `command_settled`, or `release_uncertain` when the last command
that pressed a key, a button or a touch ended without showing its release (a dialog
cut it, or its answer was lost). It covers every click and double click, also at a
point or on the opener of an `upload`, drags, `press_key`, `type_text`, `tap_at`,
`swipe`, and workflows with a step that presses. Hovering, scrolling, `fill` and
`select_option` leave it as it was. The next input runs either way. After a
`release_uncertain` typing, the next press of the interrupted key on that Page
may arrive marked as a key repeat; the text it types is unchanged. The original
command's effect is unknown, so running it again can repeat it; reading the
page shows what happened. Answering a JavaScript dialog is a separate step. A
tab list that comes back as a plain array carries nothing, and neither does a
failure the server reports on its own (for example when it stopped waiting for
the connection).
A click, double click or drag whose target the SDK could not resolve fails with
`refusedBeforePress: {"kind": ...}` and keeps `inputReadiness` as it was: no
key or button is left down. A double click may have finished its first click
before the refusal. `permanent` means the target as written will not resolve;
`transient` means it may once the page settles.

When Ego reports `EGO_PAGE_UNRESPONSIVE` because navigation has not committed,
use `BrowserAct` `action = "stop_loading"` on the same observed live client and
managed `tabId`. This invokes native `page.cdp("Page.stopLoading")` without
first calling Page URL, info or snapshot; it therefore does not require the
blocked observation to succeed. The receipt acknowledges native command return
on the identified Page, not a loaded document or input release. Read that same
Page afresh before deciding what to do next. Do not replay lost recovery calls,
create another Space, clear unknown key/button state, or infer login success.
