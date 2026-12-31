(** Assemble a [masc keeper-create] invocation into the declaration
    [POST /api/v1/keepers/<name>/up] carries, and read what came back.

    Pure on both ends. The command itself is the transport, the credential and
    the exit code; none of those is here, so the flag surface can be asserted
    without a server. *)

type flags =
  { name : string
  ; instructions : string
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile option
  ; sandbox_image : string option
  ; network_mode : Keeper_types_profile_sandbox.network_mode option
  ; microvm_backend : Masc.Keeper_microvm_backend.t option
  ; remote_endpoint : string option
  ; mention_targets : string list
  ; board_interests : string list
  ; skills : string list option
  ; max_context_override : int option
  ; activation_mode : Masc.Keeper_activation_mode.t option
  }
(** One invocation's flags, before any of them is judged.

    [name] and [instructions] are plain strings because cmdliner cannot mark
    a flag required on a term that also accepts [--edit]; the emptiness of
    each is decided in {!declaration_of_flags} instead. The profile, mode,
    backend and activation spellings are decoded once by
    {!flags_of_strings}; [None] there is the flag absent (or blank), which
    {!declaration_of_flags} refuses where the declaration needs the value.

    [skills] separates the two selections a repeatable flag cannot: [None] is
    [--skill] never passed, which leaves the keeper's selection unchanged, and
    [Some []] is [--no-skills], which selects none. *)

val flags_of_strings :
  name:string ->
  instructions:string ->
  sandbox_profile:string ->
  sandbox_image:string option ->
  network_mode:string option ->
  microvm_backend:string option ->
  remote_endpoint:string option ->
  mention_targets:string list ->
  board_interests:string list ->
  skills:string list option ->
  max_context_override:int option ->
  activation_mode:string option ->
  (flags, string) result
(** Decode the plain flag spellings into typed {!flags} through the owners'
    parsers. A blank profile/mode/backend/activation spelling is [None]
    (absent); an unrecognised non-blank spelling is an [Error] refusal
    naming what would have been taken. *)

val network_mode_behaviours : (string * string) list
(** Each network mode's spelling and what a keeper in it can reach, one
    sentence per mode in the typed owner's order, for the refusal messages
    and the manpage. Built from
    {!Keeper_types_profile_sandbox.all_network_modes} by a match exhaustive on
    the variant, so a mode the owner gains has no sentence until one is
    written, and the compiler says so. *)

val target_origin : host:string -> port:int -> (string, string) result
(** Validate [--host] and [--port] before opening any socket. Accepts only a
    loopback HTTP origin ([127.0.0.1], [localhost], or [::1]) with no userinfo,
    path, query, or fragment because Operator Keeper creation requires an
    active Admin session and local-operator credentials are never sent off
    loopback. A server bound to [0.0.0.0] is dialed on
    {!Host_address.loopback_peer}, as [masc restart] dials it; [::] is refused,
    since an IPv6 wildcard leaves 127.0.0.1 at its port to whichever process
    binds it. Refusals end with ["Nothing was created."]. *)

val workspace_default_requested : flags -> bool
(** Omitting all sandbox options requests the server's configured workspace
    pool. Send that declaration with create-only admission. *)

val declaration_of_flags : flags -> (Yojson.Safe.t, string) result
(** The [keeper_up] declaration these flags describe, or the one sentence the
    operator has to act on.

    Except for a workspace pool request, refuses a missing [network_mode].
    On a create that field decides whether
    the guest reaches the network at all and the server's default is [none],
    so an omission here is how a keeper whose work is web search is made
    unable to do it. The spelling is not judged: a value this command does not
    recognise is the parser's rejection to give, and a second copy of the
    mapping is how the tool descriptor and
    [Masc.Keeper_turn_up_args.known_turn_up_args] drifted apart. The same
    holds for [sandbox_profile], which is refused only when it is blank.

    Every key it emits is in [Masc.Keeper_turn_up_args.known_turn_up_args]. A
    key outside that set is rejected by the server as an unknown argument, so
    the two are asserted against each other in the test suite rather than kept
    in step by hand. *)

val form_stem : string
(** [--edit] opens {!Masc.Keeper_turn_up_args.creation_stem}. The operator
    chooses a name, a sandbox profile and a network mode, and supplies a role
    for a new Keeper. *)

val form_input_refusal : stdin_is_tty:bool -> editor:string option -> string option
(** Why [--edit] cannot run, or [None] when it can.

    Two reasons, both settled before a child process is spawned or a socket is
    opened: no terminal (a pipe, a CI step, a subagent) and no [$EDITOR] or
    [$VISUAL]. Each message names the flags that carry the same declaration
    without an editor, so the answer to a refusal is in the refusal. *)

val declaration_of_form : string -> (Yojson.Safe.t * string, string) result
(** The edited form's declaration and the [name] it declares, which is needed
    separately because it addresses the route.

    Rejects text that is not a JSON object, an object with no non-blank
    [name] string, and an object with no non-blank [network_mode] string. The
    two required keys are the two the flag path requires, so [--edit] cannot
    reach a state the flags refuse: the form judged only [name], and deleting
    the stem's empty [network_mode] line sent the key absent and took the
    profile default of [none] — the incident this command exists to stop.

    A blank [sandbox_profile] is rejected as well. An absent one is not: it
    keeps the profile an existing Keeper has saved.

    The [network_mode] {e spelling} is not judged here, only its presence.
    Nothing else is judged either: this is not a second copy of
    [Masc.Keeper_turn_up_args.parse]. *)

type request = private
  { keeper_name : string
  ; body : string
  ; create_only : bool
  }

val request_of_declaration :
  create_only:bool -> Yojson.Safe.t * string -> (request, string) result
(** Combine the flag with the edited or flag-built declaration before
    contacting the server. A form may also select [create_only] itself.
    Conflicting or repeated controls are refused before sending. *)

type outcome =
  | Created of
      { name : string
      ; sandbox_profile : string
      ; network_mode : string
      }
  | Reconfigured of { name : string }
  | Name_taken
  | Revision_conflict
  | Unauthorized of string
  | Refused of string
  | Unreachable of string

val outcome_of_response : request -> status:int -> body:string -> outcome
(** Check a successful [/up] response against the request. Creation reports
    [detail.name] and the isolation pair. An update identifies the Keeper
    in [detail.meta.name] and reports [runtime_sync]. Only a creation is
    successful for a create-only request. A missing, ambiguous or mismatched
    receipt returns [Refused].

    [Name_taken] requires the create-only request's name, a matching up
    refusal and {!Masc.Keeper_turn_up.name_conflict_code}. A revision conflict is identified by
    {!Masc.Keeper_turn_up_update.config_revision_conflict_code}. HTTP 401 and
    403 yield [Unauthorized]. The transport produces [Unreachable]. *)

val render : request -> outcome -> string * int
(** A non-zero exit code routes the message to stderr. A refusal or lost
    response can follow a committed write, so retry guidance reflects
    whether the request permits an update. *)
