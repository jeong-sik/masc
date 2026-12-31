(** Debounced server-side global search state for the TUI [Ctrl+K] palette.

    Invariants:
    - Opening the palette with an empty query schedules zero fetches.
    - Prefix shortcuts ([:file ], [~memo ], [#], [:wiki ], [:work ]/[:task ]/[:goal ])
      narrow the GraphQL query scope; bare prefixes with no search term never
      trigger a fetch.
    - Monotonic [generation] + [(scope, query)] matching discards out-of-order
      or post-close/post-epoch replies silently.
    - [pinned_entry_id] pins the user's highlighted palette entry across async
      reply arrivals and query edits until that entry disappears. *)

open Masc_tui_core
open Masc_tui_protocol

type parsed_input =
  | Input_empty
  | Input_local_only
  | Input_awaiting_term of Wire_global_search.scope_filter
  | Input_search of {
      scope : Wire_global_search.scope_filter;
      query : string;
    }

val parse_input : string -> parsed_input
(** Parse raw palette input into local-only, bare prefix, or server-search
    scope + query. *)

val debounce_ms : int
(** Debounce interval in milliseconds between typing and issuing
    [Get_global_search]. *)

val default_limit_per_bucket : int
(** Default [limitPerBucket] argument requested by the TUI palette. *)

type pending_search = {
  pending_scope : Wire_global_search.scope_filter;
  pending_query : string;
  due_at : Clock.Mono.t;
}

type in_flight_search = {
  in_flight_generation : int;
  in_flight_scope : Wire_global_search.scope_filter;
  in_flight_query : string;
}

type settled_outcome =
  | Settled_ok of Wire_global_search.global_search_result
  | Settled_error of {
      message : Say.t;
      retryable : bool;
    }

type settled_search = {
  settled_generation : int;
  settled_scope : Wire_global_search.scope_filter;
  settled_query : string;
  outcome : settled_outcome;
}

type t = {
  generation : int;
  active_target : (Wire_global_search.scope_filter * string) option;
  pending : pending_search option;
  in_flight : in_flight_search option;
  settled : settled_search option;
  pinned_entry_id : string option;
}

val empty : t

val reset : t -> t
(** Clear pending, in-flight, settled, and pinned state while advancing
    [generation] so late replies from an earlier palette session or epoch are
    dropped. *)

val debounce_deadline : t -> Clock.Mono.t option
(** Next monotonic wakeup deadline for the app tick scheduler, or [None] when
    idle (preserving 0 Hz idle CPU). *)

val pin_entry_id : string option -> t -> t

val on_query_changed :
  now:Clock.Mono.t -> allowed:bool -> raw_query:string -> t -> t
(** Update pending debounce state after a palette query edit. Schedules zero
    work when [raw_query] is empty, local-only (['/']), a bare scope prefix, or
    when [allowed = false]. *)

val take_due_search :
  now:Clock.Mono.t ->
  allowed:bool ->
  t ->
  t * (Wire_global_search.scope_filter * string * int) option
(** When a debounced search is due at [now], promote it to [in_flight] and
    return [(scope, query, generation)] to dispatch via [Cmd.Get_global_search]. *)

val start_immediate :
  scope:Wire_global_search.scope_filter ->
  query:string ->
  t ->
  t * (Wire_global_search.scope_filter * string * int)
(** Immediately promote [(scope, query)] to [in_flight] at the next monotonic
    [generation] (used when an open palette recovers from an epoch bump or
    completes an auth check). *)

val mark_in_flight :
  generation:int ->
  scope:Wire_global_search.scope_filter ->
  query:string ->
  t ->
  t

val apply_reply :
  generation:int ->
  scope:Wire_global_search.scope_filter ->
  query:string ->
  settled_outcome ->
  t ->
  t * bool
(** Apply a reply only when [generation], [scope], and [query] match the active
    request. Returns [(next_state, true)] when applied, [(st, false)] when
    discarded as stale. *)

val is_waiting : t -> bool
(** [true] while a debounced search is pending or an HTTP search is in flight. *)

val active_settled : t -> settled_search option
(** The settled search outcome matching the current active target and
    [generation], or [None]. *)
