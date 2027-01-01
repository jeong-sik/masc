(** What providers say about their own usage windows, kept for operators.

    Claude Code's [rate_limit_event] and the Codex app-server's
    [account/rateLimits/updated] report, during a turn, how much of each
    usage window the account has used and when the window resets.  The
    Codex app-server also answers [account/rateLimits/read] without a turn,
    four HTTP providers answer a usage endpoint without a model call, the
    agy answers a print-mode [/usage] without a turn, and the
    Muse Code CLI answers [muse usage --json] without a turn
    ({!Runtime_provider_usage_read}).  This module decodes those reports at
    the wire and keeps the latest one per quota scope and window, with the
    time MASC heard it.

    Routing and retry consult {!Runtime_quota_window}. A complete report
    that establishes a refusal of the whole scope can rest it there through
    {!record}. A usage read after an HTTP 403, after a 429
    that states no wait, or after a provider's hard quota that states no
    reset, can separately rest its scope through {!Runtime_provider_usage_read.read_after_account_refusal}
    on {!Runtime_quota_window}. Codex reads preserve the refusal observation
    because the rejected bucket is not attributed: codex-cli 0.156.0's protocol schema says clients must not
    infer recovery from percentages or reset times, so no availability is
    derived from these numbers.  What the provider said is stored and shown
    as it was said.

    The table is process-local. The server stores accepted reports and
    restores recent observations through {!restore}. A scope with no report
    since this process started is {!Not_reported_since_start}, never an empty
    or zero window.  There is no TTL and no sweeper: a report whose
    [resets_at] has passed stays until a newer report replaces it. *)

module Positive_minutes : sig
  type t = Runtime_provider_usage_types.Positive_minutes.t

  val of_int : int -> t option
  val to_int : t -> int
  val equal : t -> t -> bool
  val compare : t -> t -> int
end

type window_kind = Runtime_provider_usage_types.window_kind =
  | Five_hour
  | Seven_day
  | Duration_minutes of Positive_minutes.t
      (** Codex stated a window length that has no name here. *)
  | Provider_label of string
      (** The provider named the window with a label that has no name here
          (a Claude [unifiedWindows] key), or Codex reported a slot
          ([primary]/[secondary]) without a length. *)

type utilization = Runtime_provider_usage_types.utilization =
  | Fraction of float  (** Claude Code: [0.67] is 67 %. Not clamped. *)
  | Percent of int  (** Codex [usedPercent]. Not clamped. *)
  | Usd of { used : float; limit : float option }
      (** USD-denominated credit use. [None] means no key cap was reported,
          so no percentage can be calculated. *)
  | Credit_balance of { currency : string; total : float option; remaining : float }
      (** A remaining Credit balance in the provider's currency. [total] is the
          face amount of the same bucket when stated; [None] supplies no meter. *)
  | Credit_unlimited
      (** The provider explicitly reports unlimited Credit. *)
  | Credit_overage of { in_use : bool }
      (** The provider explicitly enables pay-as-you-go overage / extra-usage
          credits beyond plan windows (Claude Code [overageStatus = "allowed"]
          or ["allowed_warning"]). [in_use] mirrors [isUsingOverage]. No dollar
          balance is fabricated. *)
  | Credit_retracted
      (** A sparse provider report explicitly revokes an earlier Credit balance. *)

type source = Runtime_provider_usage_types.source =
  | Claude_code_rate_limit_event
  | Codex_account_rate_limits_updated
  | Codex_account_rate_limits_read
  | Openrouter_key_read  (** OpenRouter [GET /api/v1/key]. *)
  | Openrouter_credits_read  (** OpenRouter [GET /api/v1/credits], observation only. *)
  | Zai_quota_limit_read  (** Z.AI [GET /api/monitor/usage/quota/limit]. *)
  | Kimi_coding_usages_read  (** Kimi [GET /coding/v1/usages]. *)
  | Ollama_balance_read  (** Ollama [GET https://ollama.com/api/balance]. *)
  | Deepseek_balance_read  (** DeepSeek [GET https://api.deepseek.com/user/balance]. *)
  | Antigravity_usage_read
      (** Antigravity [agy -p "/usage" --output-format json], no turn. *)
  | Muse_usage_read  (** Muse Code [muse usage --json], no turn. *)
  | Opencode_go_usage_read
      (** OpenCode Go [GET https://opencode.ai/inference/go/v1/usage]. *)
[@@deriving enumerate]

(** What a window limits, set by each decoder from the provider's own
    shape, never from a label. *)
type window_role = Runtime_provider_usage_types.window_role =
  | Gates_model_calls
      (** Spending it refuses model calls on the account: Claude and Codex
          windows, OpenRouter's API key credit limit, Z.AI's TOKENS_LIMIT, both Kimi
          counts, Ollama's session and weekly allowance while its purchased
          balance is zero, Antigravity's 5-hour and weekly buckets, and Muse
          Code's current and weekly windows. Antigravity's buckets belong to a
          model group each (Gemini; Claude and GPT), so there a spent bucket
          refuses only the calls of its own group: {!gate_coverage}. *)
  | Counts_other_use
      (** It counts something that does not independently refuse every model
          call: Z.AI's TIME_LIMIT, OpenRouter's free-model daily requests,
          uncapped usage totals, observation-only Credit balances, and
          Ollama's included allowance while purchased Credit pays past it. *)
  | Display_only_credit
      (** An auxiliary display-only credit balance (such as Kimi Coding's
          booster wallet) shown beside gating plan limits that neither gates
          model calls nor bypasses a spent gating plan window. *)
  | Unclassified_limit
      (** Whether spending it refuses model calls is not known: a Z.AI limit
          type this decoder does not know, and OpenCode Go's three meters,
          which stop at a limit only when the account's "Use balance" is off,
          a setting the answer does not state. *)
[@@deriving enumerate]

module Model_group : sig
  type t = Runtime_provider_usage_types.Model_group.t = private { index : int; count : int }

  val of_position : index:int -> count:int -> t option
end

type window = Runtime_provider_usage_types.window =
  { limit_id : string option
        (** Codex [limitId]; one account reports several limits.  Claude Code
            names none. *)
  ; model_group : Model_group.t option
      (** Position in this Antigravity report's [groups] array, shared
          by the group's buckets. Absent on other sources and old records.
          This is never a window key across reports. *)
  ; kind : window_kind
  ; role : window_role
  ; utilization : utilization
  ; resets_at : int option  (** Unix epoch seconds, as reported. *)
  }

type report = Runtime_provider_usage_types.report =
  { source : source
  ; windows : window list
  }

type decode_error =
  | Expected_object of { path : string }
  | Missing_field of { path : string }
  | Wrong_type of
      { path : string
      ; expected : string
      }
  | Unexpected_value of
      { path : string
      ; expected : string
      }
      (** The field has the right type and a value this decoder does not
          read, e.g. a limit of 0 or a time unit other than minutes. *)
  | Not_successful of
      { path : string
      ; message : string option
      }
      (** The response says it failed ([success] false), with its [msg]. *)
  | Not_stated of
      { path : string
      ; reason : string option
      }
      (** The answer holds null or nothing where the usage should be, with
          the [reason] it gives when it gives one. *)
  | Duplicate_window of
      { path : string
      ; limit_id : string option
      ; kind : window_kind
      }
      (** An HTTP usage report states two windows with the same
          [(limit_id, kind)], the key {!record} keeps one row under. *)

val decode_error_to_string : decode_error -> string
val source_to_string : source -> string

val source_of_string : string -> source option
(** The source {!source_to_string} wrote this word for; [None] for any other
    word. *)

val window_role_to_string : window_role -> string
(** The wire word for a role: ["gates_model_calls"], ["counts_other_use"],
    ["display_only_credit"] or ["unclassified_limit"]. *)

val decode_claude_rate_limit_event : Yojson.Safe.t -> (report, decode_error) result
(** A whole stream-json [rate_limit_event] message.  Plan windows come from
    [rate_limit_info.unifiedWindows].  Keys [five_hour] and [seven_day] are
    {!Five_hour} and {!Seven_day}; any other key is kept as {!Provider_label}.
    Optional [overageStatus] (["allowed"] / ["allowed_warning"]) emits a
    {!Counts_other_use} {!Credit_overage} row beside the plan windows;
    ["rejected"] or malformed overage emits a {!Credit_retracted} row
    (including standalone frames without [unifiedWindows]) to retract a
    previously held overage row without rejecting plan windows. *)

val decode_codex_rate_limits_updated : Yojson.Safe.t -> (report, decode_error) result
(** The [params] of an [account/rateLimits/updated] notification.  A null or
    absent [primary]/[secondary] means "no value in this update" and yields no
    window, so the window already recorded stands.  When present,
    [windowDurationMins] must be greater than 0: exactly 300 is {!Five_hour},
    exactly 10080 is {!Seven_day}, any other positive length is
    {!Duration_minutes}, and [<= 0] returns [Error (Unexpected_value _)]; no
    length keeps the slot name as {!Provider_label}. A [credits] object can
    also add a Credit row: unlimited
    is explicit, a finite [balance] is retained in credit units, and disabled
    or unavailable balances add no row. A [credits] object that is out of shape
    does not fail the decode: it counts as an unavailable balance and is
    logged, so the plan windows of the same snapshot stand. *)

type codex_read =
  { report : report
  ; usage_allowed : bool option
    (** [ordinaryUsageAllowed]: whether the backend lets the account use what
        its plan includes. [None] when the answer does not say, or lists one limit
        instead of all of them. Codex's schema tells clients not to infer it
        from percentages or reset times. *)
  }

val decode_codex_rate_limits_read : Yojson.Safe.t -> (codex_read, decode_error) result
(** The result of an [account/rateLimits/read] request, which the app-server
    answers without a thread or a turn. Every bucket of [rateLimitsByLimitId]
    is read, a bucket without its own [limitId] taking its key; when that map
    is absent or null, the single [rateLimits] is read. Windows and Credit
    are decoded as in {!decode_codex_rate_limits_updated}. *)

val decode_openrouter_key : Yojson.Safe.t -> (report, decode_error) result
(** OpenRouter [GET /api/v1/key].  A numeric [data.limit] above 0 gives one
    {!Provider_label} window "API key credit limit" with {!Usd} use
    [limit - limit_remaining] and its cap, with [limit_remaining] within
    [0..limit]. With a null [limit], a reported [usage] gives an uncapped
    "API key usage (all time)" window; absent usage gives no window. [limit_reset] is
    not read.  [data.free_model_daily_requests] gives "free model requests,
    daily" as [used / limit], with [used] within [0..limit].  Neither states
    a reset time. These windows report API key spending, not account credits
    or the account balance.

    Each HTTP decoder below refuses a report that states the same
    [(limit_id, kind)] twice ({!Duplicate_window}), and a value outside its
    stated range with {!Unexpected_value}. *)

val decode_openrouter_credits : Yojson.Safe.t -> (report, decode_error) result
(** OpenRouter [GET /api/v1/credits]. [data.total_credits] is the USD total and
    [total_credits - total_usage] the remaining Credit balance. Both amounts
    must be finite and nonnegative, with usage no greater than the total. *)

val decode_zai_quota_limit : Yojson.Safe.t -> (report, decode_error) result
(** Z.AI [GET /api/monitor/usage/quota/limit].  [success] must be [true].
    Each [data.limits[]] row is one window with [limit_id] its [type],
    {!Percent} its [percentage] (within [0..100]) and [resets_at] its
    [nextResetTime] in seconds.  [number] must be above 0.  [unit] 3 is
    hours, so [number] hours is mapped like a Codex
    length; any other unit keeps "<number> x unit <unit>", the row's
    [type] being its [limit_id] already. *)

val decode_kimi_coding_usages : Yojson.Safe.t -> (report, decode_error) result
(** Kimi [GET /coding/v1/usages].  Each [limits[]] row is one window whose
    [window.timeUnit] must be [TIME_UNIT_MINUTE] and [window.duration]
    above 0; its length maps like a Codex length.  [detail.used] and
    [detail.limit] are decimal strings read as integers, [used] within
    [0..limit].  The top-level [usage] is one more window labelled
    "usage (provider reset time)": it states no length, only its
    [resetTime].  [usages.*.used_ratio] is not read.
    A [booster_wallet] whose balance has [type = "BOOSTER"] also yields a
    Credit row. Optional [amount] and [amountLeft] are fixed-point values in
    units of 10^-6 cents; Kimi's proto3 JSON omits zero values, so absent
    [amount] with absent or zero [amountLeft] adds no row without warning, and
    absent [amountLeft] means zero. A credit row requires a three-letter
    currency code in [monthlyChargeLimit] or [monthlyUsed]. The codes must
    agree when both are given, ignoring ASCII case and surrounding whitespace.
    Empty and other balance types add no row. A wallet that is
    out of shape adds no row and is logged; the limits and the [usage] window
    are still decoded, because the wallet is shown and gates nothing. *)

val decode_ollama_balance : Yojson.Safe.t -> (report, decode_error) result
(** Ollama [GET https://ollama.com/api/balance]. [included] and [purchased]
    are required. A legacy plan's [included.session] is a {!Provider_label}
    "session" window and [included.weekly] a {!Seven_day} window, each a
    {!Fraction} of [1 - remaining_percent / 100] with [remaining_percent]
    within [0..100], and [resets_at] read as RFC 3339 when present.
    A credit plan instead states [included.balance_usd] within
    [0..allowance_usd] and [period.until] as RFC 3339, yielding an included
    Credit row. Every shape also yields purchased Credit from
    [purchased.balance_usd], without a total. Above zero purchased Credit
    pays calls past included windows, which are then {!Counts_other_use};
    at zero included windows are {!Gates_model_calls}. *)

val decode_deepseek_balance : Yojson.Safe.t -> (report, decode_error) result
(** DeepSeek [GET https://api.deepseek.com/user/balance]. Requires
    [is_available] and [balance_infos]. Each currency entry yields a
    {!Gates_model_calls} {!Credit_balance} window keyed by [limit_id = Some
    currency] with [total = None]; negative arrears or [is_available = false]
    clamp [remaining] to [0.0], and [is_available = false] with empty
    [balance_infos] emits a spent account-balance window. Duplicate currencies
    are refused with {!Duplicate_window}. *)

val decode_opencode_go_usage : Yojson.Safe.t -> (report, decode_error) result
(** OpenCode Go [GET https://opencode.ai/inference/go/v1/usage]. Requires
    [usage.rolling], [usage.weekly] and [usage.monthly]. Each meter is one
    window: [rolling] is {!Five_hour}, [weekly] is {!Seven_day}, and
    [monthly] is {!Provider_label} ["monthly"]. {!Percent} [percent], a whole
    number within [0..100], and [resetsAt] read as RFC 3339 are required;
    [status] is not read. Every window is {!Unclassified_limit}: with
    "Use balance" on, Go pays past its limits from the workspace balance
    instead of blocking requests, and the answer does not state that setting. *)

val decode_antigravity_usage : Yojson.Safe.t -> (report, decode_error) result
(** The whole JSON answer of [agy -p "/usage" --output-format json] (agy
    1.1.11 or later). [status] must be [SUCCESS]; [num_turns] must be 0, because an agy that sends "/usage" to
    the model as a prompt answers with a turn; [command.name] must be
    [usage]. Each [command.data.groups[].buckets[]] is one window: [id] is
    its [limit_id]; [window] ["5h"] is {!Five_hour} and ["weekly"]
    {!Seven_day}, any other value is refused; {!Fraction} is
    [1 - remaining_fraction], [remaining_fraction] within [0..1];
    [reset_time] (RFC 3339, optional) is [resets_at]. Every window is
    {!Gates_model_calls}: both limits refuse model calls when spent. A bucket
    with [disabled: true] does not currently apply and yields no window.
    Each applicable bucket carries its group's position and the number of
    groups in the report, even if another group has no applicable bucket. *)

val decode_muse_usage : Yojson.Safe.t -> (float * report, decode_error) result
(** The whole JSON answer of [muse usage --json] (muse 1.4.25 or later), with
    the moment the host took it: [allowance.asOfMs] in epoch seconds, which
    {!record} takes as [observed_at] so a reset is weighed against the host's
    own clock. [schemaVersion] must be 1. A null or absent [allowance] is
    {!Not_stated} with the answer's [reason], never a report without windows:
    an account refused as spent until 2026-12-28 answered
    ["server_sent_no_usage"] at every read of 2026-12-23 and 24 (muse 1.5.1 to
    1.5.5), so that reason does not say the account has allowance left, and
    the windows already held stand. [allowance.window] is the
    current window, kept as {!Provider_label} ["window"] because the answer
    states no length, and [allowance.weekly] is {!Seven_day}. Each is
    {!Percent} [usedPercent] (an integer of 0 or more; above 100 is valid
    over quota), [resets_at] [resetsAtMs] / 1000, no [limit_id], and
    {!Gates_model_calls}: the host refuses a turn when either is spent. *)

type recorded = Runtime_provider_usage_types.recorded =
  { window : window
  ; source : source
  ; observed_at : float
  }

type scope_state = Runtime_provider_usage_types.scope_state =
  | Not_reported_since_start
  | Reported_no_windows of { source : source; observed_at : float }
      (** A complete provider report states no applicable windows. *)
  | Reported of recorded * recorded list

val utilization_fields : utilization -> (string * Yojson.Safe.t) list
(** The JSON fields a utilization is written with: ["unit"] is ["fraction"],
    ["percent"], ["usd"], ["credit_balance"], ["credit_unlimited"],
    ["credit_overage"] or ["credit_retracted"]. Usage carries ["value"], and
    USD adds ["limit"]. Credit balances carry ["currency"], ["total"] and
    ["remaining"]; unlimited Credit carries only ["unit"]; credit overage
    carries ["in_use"]. The stored history rows write these fields. *)

val window_role_of_string : string -> window_role option
(** The role {!window_role_to_string} wrote this word for; [None] for any
    other word. *)

val recording_since : float
(** When this process's table was created (module initialisation, i.e.
    process start).  Every {!Not_reported_since_start} means "nothing heard
    since this time". *)

type report_shape = Runtime_provider_usage_types.report_shape =
  | Complete_snapshot
  | Sparse_update
val report_shape : source -> report_shape
(** Whether absent windows revoke earlier observations from this source.
    Durable readers use the same contract as the live table. *)

val reset_for_routing : int option -> int option
(** Keep a Unix second that can be represented as an RFC 3339 timestamp.
    An out-of-range value leaves the reset unknown. The raw report is
    preserved for operators. *)

val window_is_spent : window -> bool
(** The window's use reached its limit: a fraction at 1.0 or more, a
    percentage at 100 or more, USD at the key limit, or zero remaining Credit.
    A USD window with no limit is never spent. *)

val gates_model_calls : window -> bool
(** [true] when the window's role is {!Gates_model_calls}. *)

(** What the windows a scope holds say about calling it at a moment. *)
type scope_room =
  | No_gating_window  (** No held window gates model calls: nothing is said. *)
  | Groups_incomplete
      (** The windows leave out a model group: nothing is said, even when a
          listed group has room. *)
  | Room_left  (** The windows leave room for some call. *)
  | Spent_until of float
      (** Calls are refused, every spent window states a reset still ahead,
          and the float is when the refusal ends. *)
  | Spent_without_reset
      (** Calls are refused and at least one spent window states no reset that
          can be trusted: none, or one that had already passed when the
          window was seen spent. *)

(** Which limits must be spent to refuse calls across the whole scope. *)
type gate_coverage =
  | One_spent_window_refuses
      (** Every gating window limits the same calls, so one spent window
          refuses all of them until it resets: the scope is refused until the
          {e last} spent window resets. *)
  | Every_window_must_be_spent
      (** Independent balances (DeepSeek). The first one to have room lets
          calls through. *)
  | Every_model_group_must_be_spent
      (** Antigravity: one spent bucket blocks its group. Only a refusal in
          every group blocks the account. A group opens at its last reset,
          the account at the first group to open. Without any group metadata
          legacy reports keep the independent-window rule. Incomplete group
          coverage says nothing ({!Groups_incomplete}). *)

val gate_coverage : source -> gate_coverage option
(** [None] for a sparse source (Claude Code events, Codex), whose unstated
    windows and model attribution are unknown, and for OpenRouter's auxiliary
    account Credit report and OpenCode Go's meters, which are
    observation-only. Sparse-source refusals
    reach the quota table through the typed paths of
    {!Runtime_provider_usage_read} and the Keeper runtimes. *)

val scope_room : coverage:gate_coverage -> now:float -> recorded list -> scope_room
(** Read the windows of one complete report under [coverage]. A spent window
    whose stated reset has passed since it was seen has reset, and counts as
    having room. Windows whose role is not {!Gates_model_calls} are not read.

    [now] is the moment the answer is read against. {!record} passes the
    [observed_at] of the report it is recording, not the wall clock, so an
    older window held beside a newer report is judged at the newer report's
    time. A caller that reads a table later passes its own time. *)

val record : scope:Runtime_quota_window.scope -> observed_at:float -> report -> unit
(** HTTP and Antigravity reads are complete snapshots: windows omitted by a
    newer report from the same source are removed. Claude/Codex events and
    Codex reads allow absent windows, so they merge only stated values.
    An older or equal observation cannot replace a window or restore one
    removed by a newer complete report. Empty complete reports retain their
    observation time; empty sparse updates change nothing. A standalone
    Claude overage retraction with no held row prevents older and equal
    overage allowances in this process without exposing a report, registering
    a new scope in {!recorded_scopes}, or writing durable history.

    An accepted report from a source with a {!gate_coverage} also rests the
    scope in {!Runtime_quota_window} when {!scope_room} over that source's
    windows says calls are refused: [Spent_until] as a window ending at the
    reset, [Spent_without_reset] as an observation no success has cleared.
    This is how a provider that never reports a typed refusal (Antigravity
    answers a spent quota as turn text) still orders behind its siblings once
    its usage read says the quota is gone. A report recorded here ends no rest: it
    does not say when it was asked for ({!record_read}).

    No-op for a person's scope ({!is_person_scope}, RFC
    a-persons-keeper-runs-on-the-engine §6.5): person usage is never added to
    the operator quota window table or durable usage history. The operator's
    own scopes record whether or not the process serves several accounts. *)

val record_read :
  scope:Runtime_quota_window.scope -> asked_at:float -> observed_at:float -> report -> unit
(** {!record} for the answer to a read that was sent at [asked_at].
    [Room_left] then also takes back what was said of a usage window before
    the read was sent, a stated reset that is still ahead included: a provider
    can open a window early ({!Runtime_quota_window.note_read_room_left_at}).
    When [observed_at] is earlier than [asked_at], the answer repeats a
    reading the client had taken by then, and [observed_at] counts. *)

val record_codex_read :
  scope:Runtime_quota_window.scope -> asked_at:float -> observed_at:float -> codex_read -> unit
(** {!record_read} for Codex, whose windows never say that a scope has room.
    Room is an answer with [usage_allowed = Some true] that states no spent
    window. *)

val waits_for_room : scope:Runtime_quota_window.scope -> now:float -> bool
(** Whether [scope], or one of its Antigravity model groups, rests at [now]
    because a usage window is spent. Newer usage that shows room ends it. *)

val is_person_scope : Runtime_quota_window.scope -> bool
(** Whether [scope]'s quota belongs to a person: a person's API key, or a
    credential file or client home under the person account root. The
    operator usage table and history never record it. *)

val restore :
  scope:Runtime_quota_window.scope -> now:float -> (float * report) list -> unit
(** Put reports read back from the durable history into the table, oldest
    first, each at the time it was first observed. The same ownership filter
    as {!record} applies. The observation sink is
    not called. Afterwards each restored source that {!record} would rest a
    scope for is judged once at [now]: windows spent until a stated reset
    still ahead of [now] rest the scope until it. A spent window without a
    stated reset rests nothing here, since that rest is measured from the
    moment of observation. Sources {!record} never rests a scope for
    (Claude Code events, Codex) only get their windows back. The history does
    not hold calls that were answered, so a rest that only an answer had ended
    comes back, until the next read finds room or a call is answered. *)

val set_record_observer :
  (scope:Runtime_quota_window.scope -> observed_at:float -> report -> unit) -> unit
(** Install the server's durable observation sink. It receives accepted
    provider reports after the in-memory table lock has been released. A sink
    failure is logged and never changes the runtime's quota reading. *)

val record_observer_failure_at : unit -> float option
(** Time of the latest observation sink failure in this process. A later
    success cannot fill that gap. Consumers compare it with the requested
    window rather than marking unrelated windows incomplete. *)

val state : scope:Runtime_quota_window.scope -> scope_state
(** The windows held for [scope], ordered by limit then kind. If complete empty
    reports from different sources share the latest timestamp, no source
    precedence is promised. *)

val recorded_scopes : unit -> Runtime_quota_window.scope list
(** Every scope that reported, including complete reports without windows,
    so a projection can show one that is no longer configured. *)

(** The limits that a {!Provider_label} stands for and that the screens have
    words for. *)
type own_limit =
  | Five_hour_extra  (** Claude Code: what goes on past the five hours. *)
  | Seven_day_extra
  | Month  (** OpenCode Go. *)
  | Whole_plan  (** Kimi: the count of the plan, beside its shorter limits. *)
  | Current  (** Muse: a window whose length the answer does not state. *)
  | Key_credit  (** OpenRouter: the credit an API key may spend. *)
  | Key_spend  (** OpenRouter: what a key without a limit has spent so far. *)
  | Session  (** Ollama, a legacy plan. *)
  | Included_credit  (** Ollama: what a credit plan includes each period. *)
  | Purchased_credit  (** Ollama. *)
  | Balance  (** The money an account has left. *)
  | Extra_credit  (** Claude Code: credit that pays past the limits of the plan. *)
  | Free_requests  (** OpenRouter: requests a day to its free models. *)
  | Tool_calls  (** Z.AI: MCP and tool calls, which a model call does not spend. *)
[@@deriving enumerate]

val own_limit : limit_id:string option -> window_kind -> own_limit option
(** Which limit a window with a {!Provider_label} is. [None] for a window that
    states its length, and for a word of the provider that masc has no words
    for. *)
