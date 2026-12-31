(** Patchbay_first_class — first-class MASC module addresses,
    strict jack grammar, operator-authority predicate, and deterministic Tarjan
    SCC turnless-cycle validation across single or multiple enabled patches.

    This module depends on neither the runtime nor storage. *)

type slug = private string
(** Validated lowercase hyphen-separated identifier matching
    [[a-z0-9]+(-[a-z0-9]+)*] with length [1..64]. *)

val validate_slug : string -> (slug, string) result
val slug_to_string : slug -> string
val equal_slug : slug -> slug -> bool
val compare_slug : slug -> slug -> int

type goal_scope =
  | All_goals
  | Specific_goal of string

type board_scope =
  | All_boards
  | Sub_board of slug

type module_addr =
  | Mod_keeper of string
  | Mod_group of slug
  | Mod_goal of goal_scope
  | Mod_tasks
  | Mod_verifier
  | Mod_panel of slug
      (** A panel whose seats and cables belong to the declaring patch. *)
  | Mod_board of board_scope
  | Mod_schedule of string
      (** The exact schedule ID. Only the address encodes dots, spaces and
          control characters, as [schedule:.] followed by a percent-encoded
          UTF-8 component with dots escaped too. Plain IDs stay literal. *)
  | Mod_addon of { run_id : string; installation_id : string }
      (** The two IDs as the declaration has them. The address writes an ID that
          holds a dot, a blank or a slash the way a schedule's is written. *)
  | Mod_tool of string
  | Mod_utility of slug
  | Mod_walk of slug
      (** A walk the patch declares in [[walks]]. Like a utility, the address
          resolves only in the patch that declares it. *)

val module_addr_to_string : module_addr -> string
val parse_module_addr : string -> (module_addr, string) result
(** Address components are stored verbatim. In a jack, the final direction
    marker precedes its dot-free port. Goal IDs follow {!Goal_id_rule} and
    Keeper names may contain dots, including the direction markers. *)

val tagged_component : string -> string
(** An id as an address writes it when the id holds a character the address
    is put together with: a ['.'], then the percent-encoded bytes. The text
    holds no other ['.'], no ['/'] and no [':'], and two ids never share
    one. *)

val validate_keeper_name : string -> (string, string) result
(** The rule a patch holds a Keeper's name to at the ends of its cables, in its
    approval rules, in its walks and where a person types one: the one a Keeper
    is made by ({!Keeper_id.Keeper_name.of_string}). A name no Keeper can have
    would guard nobody in an approval rule, and an event for it could never be
    delivered.

    {!parse_module_addr} reads such a name, and the address is then no
    Keeper's. It may stand in a line that was written before, and in a patch
    that is refused for it, which must be read to know whose cables it holds. *)

val equal_module_addr : module_addr -> module_addr -> bool

val schedule_id_of_module_addr : module_addr -> string option
(** The schedule id of a [Mod_schedule] address; [None] for every other module. *)

val compare_module_addr : module_addr -> module_addr -> int

val is_output_only_addr : module_addr -> bool

type utility_kind =
  | Util_gate
  | Util_panel_seat
  | Util_switch of string list

type out_port =
  | Out_all
  | Out_turn_closed
  | Out_connector_message
      (** A connector user's message in this Keeper's chat queue. The host
          follows its cable to {!In_connector_turn} once for each message; no
          event is routed for it. *)
  | Out_owner_mention
      (** A post in a channel that calls the person this Keeper's app is
          registered to. The Keeper observes it: its writer gets no turn. The
          host follows the cable to the same Keeper's {!In_keeper_inbox} for
          each post, and the cable's filter names the channels (RFC
          a-cable-brings-the-posts-that-call-the-owner). *)
  | Out_connector_answer of { review : slug option }
      (** The answer to the originating conversation. The host
          follows its cable to {!In_connector_reply}, through the [review] walk
          when the cable names one. Only this source has a
          place for a reviewer. *)
  | Out_tool_input of { judge : slug option }
      (** A tool call of this Keeper that reached the Gate, before it runs. The
          host follows its cable to {!In_tool_run} through the [judge], for the
          kinds of call that the cable's filter names. The wiring laws refuse a
          cable without a judge (RFC
          a-patch-chooses-what-sits-in-an-agent-core-hook §2.3). Only this
          source has a place for a judge. *)
  | Out_approval_requested
  | Out_approval_approved
  | Out_approval_rejected
  | Out_task_submitted
  | Out_task_created
  | Out_task_claimed
  | Out_task_started
  | Out_task_done
  | Out_task_cancelled
  | Out_verdict_approved
  | Out_verdict_rejected
  | Out_verdict_stopped
  | Out_group_all_idle
  | Out_goal_phase_changed
  | Out_goal_executing
  | Out_goal_verifying
  | Out_goal_awaiting_confirmation
  | Out_goal_completed
  | Out_goal_blocked
  | Out_goal_paused
  | Out_goal_dropped
  | Out_goal_measured
  | Out_goal_criterion_reviewed
  | Out_panel_settled
  | Out_panel_degraded
  | Out_board_post_published
  | Out_board_comment_published
  | Out_board_upvoted
  | Out_schedule_tick
  | Out_addon_output of string
  | Out_addon_exact of string
      (** [out.exact:<output>]: the add-on asks for an answer to an exact output
          it declares. {!Out_all} does not hear it. *)
  | Out_addon_action_completed of string
  | Out_tool_called
  | Out_tool_succeeded
  | Out_tool_failed
  | Out_utility_fire
  | Out_switch_branch of string
  | Out_walk_answered
  | Out_walk_blocked
  | Out_walk_failed
  | Out_check_passed
      (** A group check run ended (RFC
          a-production-template-brings-qualified-desks-and-typed-checks D3).
          Rings at the group that defines the check and at the Keeper that
          started the run. *)
  | Out_check_failed
      (** It failed, and fixing the work may mend it: no failure that counts
          came before it, its steps shrank since the last one, or they could
          not be compared. *)
  | Out_check_stopped
      (** Fixing the work again will not mend it: the command said so, or the
          steps it fails at did not shrink. *)
  | Out_check_invalid
      (** There is no verdict: the command ended without one, or ran past its
          limit. *)

val out_port_to_string : out_port -> string
val equal_out_port : out_port -> out_port -> bool

type payload_ref_kind =
  | Task_ref
  | Goal_ref
  | Verification_ref
  | Addon_output_ref
  | Exact_request_ref
      (** A retained exact-output request of an add-on: [revision_digest] is the
          request's digest ([Lane_addon_exact.digest]). *)
  | Board_post_ref
  | Panel_run_ref
  | Schedule_occurrence_ref
  | Walk_result_ref
      (** A walk's stored answer: [id] is the walk receipt's id
          ([Patch_walk_key.receipt_id]) and [revision_digest] the digest of
          the answer file. *)
  | Check_ref
      (** A group check run that ended: [id] is the run's id in the record of
          check runs and [revision_digest] the digest of what was run and how
          it ended ([Keeper_check_run_record.ending_digest]). *)

val all_payload_ref_kinds : payload_ref_kind list
val payload_ref_kind_to_string : payload_ref_kind -> string
val payload_ref_kind_of_string : string -> payload_ref_kind option
val equal_payload_ref_kind : payload_ref_kind -> payload_ref_kind -> bool
val produced_ref_kinds : out_port -> payload_ref_kind list

type payload_ref = {
  kind : payload_ref_kind;
  id : string;
  revision_digest : string;
}
(** What a cable carries: a pointer to one revision of a stored record, never
    its text. *)

val equal_payload_ref : payload_ref -> payload_ref -> bool

type ref_requirement =
  | Req_any
  | Req_all_of of payload_ref_kind list
  | Req_at_least_one_of of payload_ref_kind list

type in_port =
  | In_keeper_inbox
  | In_group_dispatch_one
  | In_group_route_owner
  | In_group_broadcast
  | In_group_quorum of int
  | In_panel_deliberate
  | In_addon_refresh
  | In_addon_act of string
  | In_utility_trigger
  | In_walk_run
  | In_connector_turn
      (** A connector message that reaches it is the input of this Keeper's
          connector turn. *)
  | In_connector_reply
      (** An answer that reaches it goes to the originating conversation. *)
  | In_tool_run
      (** A tool call that reaches it runs (RFC
          a-patch-chooses-what-sits-in-an-agent-core-hook §2.3). *)

val in_port_to_string : in_port -> string
val equal_in_port : in_port -> in_port -> bool
val compare_in_port : in_port -> in_port -> int

(** Whose patch may end a cable in a port. *)
type port_authority =
  | Any_patch
  | Vouching_patch
      (** One that vouches for the Keeper's turns: an operator's patch, or a
          patch that belongs to the Keeper's owner. *)
  | Operator_patch

val port_authority : in_port -> port_authority

val requires_operator_authority_in_port : in_port -> bool
(** The port takes an {!Operator_patch} and no other. *)

val requires_operator_authority_out_port : out_port -> bool
(** [out.owner_mention] or [out.tool_input]: a cable from it is an operator's to
    declare. *)

val requires_channel_filter : out_port -> bool
(** Posts that call the owner are taken from explicitly chosen channels. *)

val followed_by_host : out_port -> bool
(** The host follows these cables on the same Keeper. No event is
    dispatched through the engine and no feedback behaviour is chosen. *)

val required_refs_of_in_port : in_port -> ref_requirement

(** When the receiving Keeper is woken for a cable delivery. *)
type wake_mode =
  | Wake_steer
  | Wake_now
  | Wake_at_tick
  | Wake_carry

val all_of_wake_mode : wake_mode list
val wake_mode_to_string : wake_mode -> string
val wake_mode_names : string list
(** Exact TOML spellings of [all_of_wake_mode], for tool inputs and diagnostics. *)

val wake_mode_of_string : string -> wake_mode option
val equal_wake_mode : wake_mode -> wake_mode -> bool

type out_jack = {
  owner : module_addr;
  port : out_port;
}

type in_jack = {
  target : module_addr;
  port : in_port;
}

val addon_installation_id : module_addr -> string option
val allows_steer : out_jack -> in_jack -> bool
(** Only a direct, named add-on output to a Keeper inbox may signal the active turn. *)

val out_jack_to_string : out_jack -> string
val parse_out_jack : string -> (out_jack, string) result
val in_jack_to_string : in_jack -> string
val parse_in_jack : string -> (in_jack, string) result

val addon_output_port : string -> out_port option
(** A package output before it has an installation address. An invalid
    identifier or a name reserved for another kind of port yields [None]. *)

val addon_exact_port : string -> out_port option
(** The port an exact output's requests leave from. An invalid identifier yields
    [None]. *)

val addon_action_ports : string -> (in_port * out_port) option
(** The request and completion ports of a valid action name. Which of them
    a package offers depends on its action tool and webhook bindings. *)

type jack_error =
  | Empty_identifier of { context : string }
  | Invalid_identifier of { context : string; value : string; reason : string }
  | Incompatible_module_port of { module_addr : string; detail : string }
  | Invalid_quorum of { required : int }
  | Undeclared_utility of { utility_id : string }
  | Undeclared_switch_branch of { utility_id : string; branch : string }
  | Undeclared_walk of { walk_id : string }
  | Disjoint_payload_refs of {
      out_jack : string;
      in_jack : string;
      detail : string;
    }

val jack_error_to_string : jack_error -> string

val validate_out_jack :
  ?utilities:(slug * utility_kind) list ->
  ?walks:slug list ->
  out_jack ->
  (unit, jack_error list) result
(** [walks] lists the walks the patch declares; it defaults to none, so a
    walk jack is refused with [Undeclared_walk] unless its walk is listed.
    A walk jack on a port the walk does not expose is refused as well. *)

val validate_in_jack :
  ?utilities:(slug * utility_kind) list ->
  ?walks:slug list ->
  in_jack ->
  (unit, jack_error list) result
(** [walks] as in {!validate_out_jack}. *)

val requires_keeper_inbox : out_jack -> bool
(** Both schedule outputs require a direct Keeper inbox. The running schedule
    supplies the recipient name when it emits an occurrence. *)

(** A source whose cable the host follows itself, along one path of one Keeper: a
    jack of a connector path or the input of a tool call. *)
type path_source =
  | Connector_message_source  (** [out.connector_message]: a channel message arrived. *)
  | Connector_answer_source of slug option
      (** [out.connector_answer], with the reviewer its cable names. *)
  | Tool_input_source of slug option
      (** [out.tool_input], with the judge its cable names. *)

val path_source_of_port : out_port -> path_source option
(** [None] for every other source. *)

val port_as_written : out_port -> out_port
(** [port] as {!out_jack_to_string} writes it. The reviewer of an
    [out.connector_answer] cable and the judge of an [out.tool_input] cable are
    written on the cable, not in the jack, so they are dropped. *)

val connector_review : out_jack -> slug option
(** The reviewer an [out.connector_answer] cable names. [None] for an answer cable
    without one and for every other source. *)

val tool_judge : out_jack -> slug option
(** The judge an [out.tool_input] cable names. [None] for one without a judge
    and for every other source. *)

val exact_output_of_port : out_port -> string option
(** The output whose requests leave from [out.exact:<output>]. [None] for every
    other port: one that may carry a pointer to a request sends no request. *)

val is_connector_source : out_port -> bool
(** [out.connector_message] or [out.connector_answer]: a jack of a connector path. *)

val is_tool_source : out_port -> bool
(** [out.tool_input]. *)

val is_connector_target : in_port -> bool
(** [in.connector_turn] or [in.connector_reply]: a jack of a connector path. *)

val with_connector_review : out_jack -> slug -> (out_jack, string) result
(** [source] with the reviewer a cable's [review] line names. Only
    [out.connector_answer] can name one. Any other source, or one that
    already names a reviewer, is an error. *)

val with_tool_judge : out_jack -> slug -> (out_jack, string) result
(** [source] with the judge a cable's [judge] line names. Only [out.tool_input]
    has a place for one; any other source, or one that already names a judge, is
    an error. *)

val validate_cable_payload_refs :
  out_jack -> in_jack -> (unit, jack_error) result

type cycle_error =
  | Combinational_utility_cycle of {
      patch_ids : string list;
      path : string list;
    }
  | Turnless_async_cycle of {
      patch_ids : string list;
      path : string list;
    }

val cycle_error_to_string : cycle_error -> string

type patch_edges = {
  patch_id : string;
  edges : (module_addr * module_addr) list;
}

val validate_turnless_cycles : patch_edges list -> (unit, cycle_error list) result
(** Deterministic Tarjan SCC turnless-cycle check across one or more enabled
    patches. Edges incident to modules that run a Keeper turn ([Mod_keeper],
    [Mod_group]) break cycles. [Mod_utility], [Mod_walk] and [Mod_panel] nodes
    are scoped by [(patch_id, slug)]. Add-ons are shared across patches.
    Each error names in [patch_ids] the patches whose
    cables close the cycle; a utility belongs to one patch, so a combinational
    cycle names one. A cycle through a walk is a turnless async cycle. *)
