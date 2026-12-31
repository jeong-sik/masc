(** One ego lite task space served as a live browser connection
    (RFC-browser-live-ego). Each command runs one fixed script with
    [ego-browser nodejs]: the task space, its pages and their labels last
    from one run to the next, a script's variables do not, and the download
    waits a script starts last as long as the ego process. The connection gives
    each page it sees a tab number, by the page's label. It reads only the
    pages the space manages; an unmanaged tab the operator opened there is
    listed and refused before any read, unless explicitly adopted. *)

(** Why a run gave no output to read. [Exited]: it ended with a non-zero
    code, or the process left before it answered, with any code; [output] is
    the end of what it wrote. [Signaled]: a signal ended
    it. [Timed_out]: it did not end within the runner's window and was
    stopped, so whatever it started in the browser may still be going on.
    [Output_exceeded]: it wrote more than {!output_limit_bytes} and was
    stopped. [Unobserved]: it started, and reading its output or its end
    failed. [Unstarted]: it never ran. *)
type run_failure =
  | Exited of { code : int; output : string }
  | Signaled of int
  | Timed_out
  | Output_exceeded
  | Unobserved of string
  | Unstarted of string

(** The most a runner keeps of one run's output: the one answer line of the
    largest page answer this peer accepts, and the frame around it. *)
val output_limit_bytes : int

val run_failure_message : run_failure -> string

(** Runs one script and answers within [window_s] seconds, stopping the run
    when it would not, with everything it wrote, stdout and stderr together,
    once it exited with code 0. The peer gives each command the window the
    server waits for its answer, less the time to deliver the answer. The
    script reads [runStopsAt], the epoch millisecond at which the run is
    stopped (null for a run without a window), so a step can end its own
    waits first and still answer. *)
type runner = window_s:float -> string -> (string, run_failure) result

(** Which declared Space a read looks for: a name, compared exactly, or a
    number. *)
type space_target = By_name of string | By_id of int

(** A read-only check of a declared Space. Explicit current user ownership
    establishes a conflict; an unreadable listing does not establish either
    presence or absence. *)
type 'why look = 'why Browser_space_laws.look =
  | None_listed
  | Only_an_agents
  | User_owned_matches of int list
  | Listing_unavailable of 'why
type ownership_observation = string look

(** Lists ego's task spaces without opening one, because opening a Space the
    operator owns by its number ends the whole [nodejs] process
    (measured 2026-12-07, ego 0.6.4.31), and opening by name can create it. *)
val observe_space : run:runner -> by:space_target -> ownership_observation

(** Reclaims a Space whose task ended while the operator held it. Only
    claimTaskSpace does this; takeOverTaskSpace on such a Space ends the
    whole nodejs process instead of throwing. The caller asks only after the
    operator said to continue. [Ok] is the claimed Space id and name, once ego
    answered that the agent holds that Space. [Error] says why there is no such
    answer and what may be told of the claim: [Not_known] whenever it may have
    run, also when its answer was lost. *)
val claim_space : run:runner -> space_id:int -> (int * string, Browser_outcome_laws.told * string) result

(** Which count of Spaces the browser's numbers belong to: a text that stays
    the same while a Space number means the same Space, and is another one once
    the browser counts from 1 again. For ego lite that is while its process
    runs; for masc's browser, while its folder is kept, over restarts too. *)
val numbering : run:runner -> browser:Browser_lane.browser -> (string, string) result

(** The number of a connection to a Space: the same one for the same Space of
    the same count, whichever process connects and however often. It is not a
    secret and grants nothing. *)
val connection_id :
  browser:Browser_lane.browser -> numbering:string -> Browser_lane.ego_space -> Browser_lane.client_id

(** The prefix of the one line each script writes its answer on. *)
val result_marker : string

(** How long a run that reads waits, opening and ending the space included. *)
val read_window_s : float

type t

(** Where an agent page's downloads are saved: [root], a folder under the
    worker's own download folder that no one else writes. [publish path]
    hands one completed file to the worker's download broker and answers the
    marker its row carries as [artifact]. *)
type downloads = { root : string; publish : string -> (Yojson.Safe.t, string) result }

(** Opens the Space [admission] declares: [Profiled_space] by its name in its
    Profile, creating it there when ego has none, and [Agent_space] and
    [Claim_operator_space] by their number (the latter after the claim, when
    the agent owns it). For a [Profiled_space] ego's listing is read first,
    because ego refuses a Profile for a Space that exists: a Space of the
    name that is listed is opened by the number it is listed with, so that
    one closed since the listing was read is not made again in ego's default
    Profile; one that lives in another Profile than the declared one, or
    that the operator owns, is refused before it is opened; and only a name
    ego does not list is made, in the declared Profile. When that listing
    cannot be read nothing is opened. A missing ID is never retried
    by name or replaced with another Space. A name requires the SDK
    response's exact name before a Peer is constructed, and the Profile ego
    lists for the opened Space must be the declared one; an SDK taskId alias
    or numeric-string fallback is not name authority. Existing IDs retain the SDK's observed name. This
    check follows the SDK factory and does not undo work that factory already
    performed. Holds the Space from then on by the number ego gave it. A Space
    the operator owns is refused here; the caller reads {!observe_space}
    first, because opening one by its number ends the [nodejs] process.
    [version] is ego lite's version. Screenshots are written under
    [capture_directory], which this process owns, and removed once read.
    Reads are bounded by the existing Keeper Vision image limit. Captures use
    the SDK-owned execution wait; native option captures retain their own
    page image scope instead of a viewport pointer frame.
    [now] is the time in seconds; a command that runs twice gives its
    second run what is left of its window. Downloads that agent pages start
    are saved and published through [downloads]. [run_native] uses the same
    serial SDK process, without a cumulative reply window: SDK operations own
    their waits and explicit cancellation still stops the process. *)
val open_space
  :  run:runner
  -> run_native:(string -> (string, run_failure) result)
  -> now:(unit -> float)
  -> admission:Browser_configuration.admission
  -> browser:Browser_lane.browser -> version:string
  -> capture_directory:string
  -> downloads:downloads
  -> (t, string) result
(** Input readiness starts as [command_settled] for the validated native Space
    and lives with this connection. The number of a Page is the one in the
    label ego gave it ([p3] is 3), so it names the same Page on every
    connection to the Space. A tab without such a label has a number of this
    connection only, above every label's. Stored tab numbers are
    original-command history, never current Page authority. *)


val space_id : t -> int
(** Space ID and name observed when this connection opened. The ID binds this
    peer for its lifetime. The name is an attachment-time observation, not a
    current ownership, visibility or login claim. *)
val space : t -> Browser_lane.ego_space
val space_observation : t -> Browser_ego_space_observation.t option
(** Last SDK metadata read, dated at receipt. Control-changing commands and
    failed refreshes invalidate it; reading this cache never calls the SDK. *)
val space_presence : t -> Browser_ego_space_observation.presence
(** What the last native inventory that could be read said of the original
    numeric Space: [space_status] and [list_spaces] read one, and so does a
    step that could not open the Space or whose process left. One that could
    not be read changes nothing here; its reason is in the command's answer. It
    is separate from transport connectivity and ownership metadata. *)
val fate : t -> Browser_outcome_laws.fate
(** What becomes of this connection now that {!dispatch} has answered: the
    proved rule, from how far the end of the task got and from who the last
    inventory says has the Space. No I/O. Only while it [Goes_on] can a Page
    be reached here; for any other fate the caller ends the connection and
    says why. An owner that the inventory names takes nothing over and grants
    nothing. {!dispatch} also refuses, by the same proved rules, Page work and a
    second end once the end was sent. The worker has ended the connection by
    then, so none of its callers gets those refusals. *)
val input_status : t -> Browser_ego_input.status
(** Where the last input-holding command stands; an observation, never admission. *)

(** Answers one live verb the way the BiDi peer answers it. [hand_off] returns
    [action], [spaceId] and [spaceName], captured from the same TaskSpace before
    handing it to the operator. This identifies the space for a human request;
    it does not prove that its window is visible or that login succeeded.
    After handing off, ask the operator what is needed and await their explicit
    completion before [take_over]. Native takeover retains the same Space and
    returns [activeTabId]/[egoPage] for the Page active at its user boundary,
    including an unmanaged Page. This is not current focus, adoption, input
    authority or login proof. An absent boundary Page stays absent. SDK waits
    are not wrapped in a host reply clock; a lost result is never replayed.
    [wait_for_control] forwards its positive finite SDK interval and timeout
    unchanged; an omitted option retains the SDK default. Its caller wait is
    executor-owned and adds no host reply-window limit. This availability
    observation neither takes over a user-held Space nor clears uncertain input.
    The peer does not create an Ask or verify an
    operator answer itself. Reads fail
    before any effect. [goto], [back], [forward], [reload] and
    [page.interact] act on native managed Pages in the agent-controlled Space,
    including explicitly adopted Pages. Unmanaged tabs require explicit
    adoption; their observed origin is never changed. [back] and [forward]
    move one entry in the tab's own
    history and are refused before acting when there is none.
    [close_tab] remains agent-origin only; unknown-origin Pages return to the
    operator through [release_tab] without closing their browser tabs.
    [upload] gives the worker's copies of a Keeper's files to ego's native
    file-input resolver. Its [chosen] receipt describes the staged files handed
    to the SDK, not a subsequent observation of the page's file list; this connection holds those copies until its
    space has ended, since the page reads them later.
    [accept_dialog] and [dismiss_dialog] require the SDK boolean [true] and
    return [answered=true]. Native [false] refuses the action before an effect;
    a missing or malformed answer remains [Outcome_unknown] and never permits
    replay. Tab inventory uses native [task.tabs] without Page observation;
    [dialogObservation=unobserved] never asserts that no dialog is open.
    Explicit no-frame [page.context] [mode=dialog] reads native [Page.info]
    once, independently of inventory and dialog answers. That SDK read can
    fail after session replacement; it is never a prerequisite to answering.
    Answers bind a fresh canonical managed Page and call the native boolean
    method without [Page.info]. While a dialog is open, reads, moves and input on that page
    are refused before any effect. A pointer or key input that opens a
    dialog answers with it; a DOM input the dialog stopped is a
    [Partial_failure] with the dialog. A refusal the script makes before
    acting is [Before_effect], a load that failed
    after it started is a [Partial_failure] with where the tab is now, and a
    run that was stopped or failed where the script cannot say is
    [Outcome_unknown]. Popup workflows bind the full original canonical Page
    identity from a fresh native inventory before execution. A fixed internal
    expected identity is checked before SDK effects and against the returned
    source before input settlement; callers cannot supply that authority.
    [page.downloads] lists the downloads and native Fetch
    saves an agent page started in this SDK process: each step that acts on such
    a page starts watching it, and a row says pending, completed or
    interrupted as {!Browser_downloads} does, a completed file once
    published. Rows distinguish [native_download] events from [fetch] save
    receipts. Pending native downloads retain their SDK handles privately in
    this same process for explicit [download.cancel] workflow steps. Handles
    are discarded once the save settles; neither Fetch rows nor foreign Page
    rows grant cancellation authority. A returned cancellation call does not
    prove interruption: completion may win the race.
    A workflow Fetch [saveAs] is an artifact filename; the SDK writes
    a fresh worker-owned path and the receipt carries its download ID instead
    of that path. For Fetch rows [suggestedFilename] is the requested filename,
    not a name suggested by the server. Completed saves remain readable after
    a later step stops, while this SDK process survives. Worker/session loss
    does not provide durable registry reconciliation. Selector and snapshot input use ego's native locator and Page methods,
    including automatic scrolling and iframe/shadow traversal. Selector strings
    follow ego's documented syntax. Scene references, document scrolling and
    direct link following retain the shared page adapter because ego has no
    MASC document/node identity or direct-link primitive. Coordinates and keys
    use ego's mouse and keyboard APIs. Native selectOption follows ego's
    programmatic selection semantics, including disabled options. ego shows each mouse step's label beside
    its cursor: MASC, [actor] (or "agent"), and the interaction, as the BiDi
    connection's overlay does. Native input checks the observed URL before calling ego; this is not an
    atomic navigation guard. Ego owns its locator/actionability waits; a method
    failure is uncertain, including a missing or stale target. Re-read a snapshot after page changes or input and on a native
    stale/unknown ref refusal. Every command that presses a key, a button or a
    touch ([Browser_native_input_contract]) holds input until the SDK's answer
    proves release: selector, snapshot-target and coordinate clicks and
    double-clicks, selector drags without waypoints using [dragAndDrop], a
    pressed key, the click that opens a file chooser, and a tap or a swipe, whose
    answer is the browser's to the event that ends the touch. A failure adds
    no synthetic mouse-up; a dialog or missing release proof preserves the same
    release-uncertain state. These receipt-backed methods settle from a declared
    object receipt without a dialog. Raw [type_text] and workflow
    [keyboard.type] retain the SDK's void return and carry separately verified
    native-window completion. The same command, generation and canonical
    source/current Page bind that evidence before Input settlement;
    it does not attest physical input freshness or application acceptance.
    The fixed producer stops before later workflow actions when its interval
    is unconfirmed, and the Host independently checks it. Native event captures
    remain private; public results contain only a safe [nativeCompletion].
    Typing consumes this SDK process's Page event buffer for that check.
    A proven unentered holding call restores the previous input readiness
    without asserting that observation setup had no effects. A workflow judges its complete entered holding prefix.
    Coordinate, waypoint and scene-node raw drags are refused before input;
    selector-to-selector native [dragAndDrop] remains receipt-backed.
    An input whose release the SDK did not declare is reported as
    [release_uncertain]; it does not refuse later input.
    A click, double click or selector drag whose SDK error declares that its
    target was not resolved ([Browser_ego_release.Refused_before_press]) holds
    nothing: the input keeps its readiness and the failure, still of uncertain
    effect, carries [refusedBeforePress] with the SDK's [kind].
    Every result that is a JSON object, and every partial-failure receipt that
    is one, carries [inputReadiness]: [command_settled] or [release_uncertain]. The tab list is a JSON array when every tab was read,
    and then carries nothing.
    Frames are read
    through the snapshot. Snapshot-target click, fill, hover and double-click
    use ego's native element resolver, including iframe refs; expectedUrl still
    identifies the top-level page.
    [adopt_tab] explicitly gives an observed unmanaged tab to the native Page
    lifecycle, when the tab is at [expectedUrl]: after a reconnection the
    number of an unmanaged tab can be another tab's.
    [release_tab] unmanages an unknown-origin Page without closing its tab.
    Both require this agent-controlled Space and preserve origin. The tab has
    the number of its label while it is managed, so both change it, and the
    receipt has the new one. Reads and explicit Page effects support an adopted Page through
    the same native SDK authority. Adoption does not grant Space takeover or
    change input readiness.
    Lost lifecycle receipts require inventory reconciliation, never replay.
    [page.act] [stop_loading] recovers the exact cached managed Page through
    native Page.stopLoading, without Page observation or URL preflight. It
    preserves uncertain input and never reports document readiness or release.
    Normal Space ownership and command serialization still apply. *)
val dispatch
  :  ?command_id:string
  -> ?actor:string
  -> t
  -> verb:Browser_live_peer.verb
  -> Yojson.Safe.t
  -> (Yojson.Safe.t, Browser_live_peer.failure) result

val with_session_state
  :  t
  -> sdk_process_started_at:float option
  -> (Yojson.Safe.t, Browser_live_peer.failure) result
  -> (Yojson.Safe.t, Browser_live_peer.failure) result
(** What leaves the peer. Every object result and every failure receipt
    carries [inputReadiness] and [sdkProcessStartedAt]: when the SDK process
    that ran the command connected, or [null] when none runs any more. A CDP
    setting lives as long as that process, so a later answer with another
    time says the setting is gone. A [Before_effect] or [Outcome_unknown]
    failure becomes the [Observed_failure] with the same effect phase so its
    receipt can carry both. [dispatch] keeps its own failure classification. *)

(** Explicit completion with [keep: []], sharing dispatch's exactly-once state.
    Ego protects unknown-origin Pages and unmanaged tabs. Only a validated
    native [closedSpace=true] receipt permits file cleanup. An end that may have
    reached ego is not sent again and former Page work is refused. Never call on
    transport retirement, startup failure, cancellation or error. *)
val finish : t -> (unit, string) result

(** No I/O. [Ok ()] only after validated native Space closure and successful
    upload cleanup. A retained, delegated, active or uncertain Space returns
    [Error], so transport teardown cannot delete browser-backed files. *)
val retirement_settlement : t -> (unit, string) result
