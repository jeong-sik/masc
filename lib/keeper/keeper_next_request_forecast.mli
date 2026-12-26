(** Keeper_next_request_forecast — what the next Agent Core request would
    carry, computed from the same values a turn uses, without a turn.

    RFC keeper-context-window-in-tokens §13.4 and §13.6, run forward: the
    range starts where {!Keeper_carried_range.choose_range_start}
    says, over the durable checkpoint with the autonomous wake line appended
    as the newest atom. The Librarian point is the Memory writer's read end
    the turn driver reads ({!Keeper_turn_continuity.read_keeper_continuity}); the
    front beside it is the pair's ledger while the history holds it
    (process-local, absent after a restart until the first response
    observation), else the range the newest response-observed turn record on
    the trace measured, whichever runtime ran it. That record's range is also
    the accepted start a Librarian point yields to when it lies past it
    (RFC librarian-lifecycle §4.10), as the driver reads it. [counted_tokens] is the
    ledger's last measured total. Nothing here dispatches, advances a cursor,
    consumes a note, writes a front, or writes the turn's log lines.

    As last measured, from turn
    records: [R] (tool schemas + keeper instructions) from the newest
    composition of a completed turn on the same runtime, because the tool
    surface is the lane's and an errored turn's record names the requested
    runtime rather than the one whose composition it holds; the pinned
    blocks (memory recall, dynamic context, ...) from the newest composition
    on any lane that is a first round's, because those blocks are the
    keeper's and a first round is recorded mostly by single-request turns:
    official-client turns, and turns that errored on their first request. A
    record describes the turn's latest request; a post-tool round drops
    every block {!Prompt_block_id.injected_on_post_tool_round} refuses, so
    only a record carrying such a block says what the next first round
    pins. {!measured_parts} carries the turn, and for the pinned figure the
    lane, each came from.

    Beside the figures, {!candidate.assembly} lays the same parts out in
    the order the request carries them. *)

type measured_parts =
  { reserved_turn : int  (** The completed turn [reserved_bytes] was read from. *)
  ; reserved_bytes : int  (** Tool schemas + keeper instructions. *)
  ; instructions_bytes : int  (** The system prompt's share of [reserved_bytes]. *)
  ; schemas_bytes : int  (** The tool array's share of [reserved_bytes]. *)
  ; pinned_turn : int  (** The first-round turn [pinned_bytes] was read from. *)
  ; pinned_runtime_id : string  (** The lane that turn ran on, as its record names it. *)
  ; pinned_bytes : int  (** Every other prompt block, never cut. *)
  ; pinned_blocks : (Prompt_block_id.t * int) list
        (** The blocks behind [pinned_bytes], in the order the assembly
            concatenates them ({!Prompt_block_id.cache_rank}). *)
  }

type parts_refusal =
  | No_composition_on_runtime of { records_read : int }
      (** No completed turn on this runtime carried an exact composition. *)
  | No_first_round_composition of { records_read : int; newest_turn : int }
      (** Compositions were read, none of them a first round's on any lane;
          [newest_turn] is the newest completed turn on this runtime. *)

val parts_refusal_to_string : parts_refusal -> string

type lane_refusal =
  | Not_materialized of { runtime_id : string }
  | Not_agent_core of { runtime_id : string }
      (** An official-client runtime: the spawned client owns its context
          and masc carries no range for it. *)

val lane_refusal_to_string : lane_refusal -> string

type carried =
  { first_atom : int  (** The oldest atom the request carries. *)
  ; kept_atoms : int
  ; transmitted_bytes : int
        (** Pinned messages, the carried atoms and the preamble, as the
            composition's encoder counts them; excludes [reserved_bytes] and
            [pinned_bytes] of the prompt. *)
  ; preamble_bytes : int option
        (** The synthetic ["[context window]"] message the range prepends
            when the oldest carried atom is not a user message, as the same
            encoder counts it; [None] when none rides. Part of
            [transmitted_bytes]. *)
  ; origin : Keeper_carried_front.origin
  ; counted_tokens : int option
        (** The ledger's measured total for its last sample, a request
            without the turn context, when known. *)
  }

(** One piece of the request in the position it travels. The order is the
    turn's: the system prompt and the tool array ride beside the messages;
    the messages are the preamble when the range prepended one, the carried
    history oldest first, the wake line, and last the ["[system context]"]
    message that {!Agent_core.Agent_turn.prepare_messages} appends so the
    conversation prefix stays byte-identical for provider caches. *)
type slot =
  | System_prompt of { bytes : int }
  | Tools of { bytes : int }
  | Preamble of { bytes : int }
  | History of { atoms : int; of_atoms : int; bytes : int }
      (** [atoms] carried of [of_atoms] in the checkpoint, the wake line
          not counted on either side; [bytes] is what the range transmits
          less the preamble and the wake line. *)
  | Wake_line of { bytes : int }
  | System_context of { bytes : int; blocks : (Prompt_block_id.t * int) list }
      (** [blocks] in the order the assembly concatenates them. *)

(** Where a candidate stands in the walk the next fresh cycle takes: the
    lane as declared, then quota and backpressure demotion
    ({!Keeper_walk_order.assignment_walk_order}). Two things the walk does
    are not forecast: a head replaced for an input modality it cannot take,
    and a turn that failed and deferred its input, whose next
    cycle walks the remaining candidates instead; that hint lives in the
    heartbeat loop. *)
type place =
  { walks_at : int  (** 0 walks first. *)
  ; declared_at : int option
        (** The candidate's index in [walk.declared]; [None] when the walk
            carries an id [declared] does not hold. *)
  ; rest : Keeper_walk_rest.path_rest
        (** Whether the path rests now (RFC-provider-path-rest §3.3). *)
  }

type walk =
  { lane_id : string
  ; declared : string list
        (** The lane as declared, head first, then, for an operator Keeper,
            the spare candidates its walk may call. *)
  }

(** Why the driver would dispatch nothing: the Keeper has no route, or no order
    has the name of its assignment and no runtime the id. *)
type walk_refusal =
  | Route_missing of Keeper_meta_contract.missing_runtime_route
  | Assignment_refused of Keeper_walk_order.assignment_refusal

val walk_refusal_to_string : walk_refusal -> string

type candidate =
  { runtime_id : string
  ; lane : (unit, lane_refusal) result
  ; parts : (measured_parts, parts_refusal) result
  ; history_atoms : int  (** Atoms in the checkpoint plus the wake line. *)
  ; carried : carried option  (** [None] when [lane] is refused. *)
  ; assembly : slot list option
        (** The request in travel order; [None] whenever [carried] or
            [parts] is. *)
  ; place : place
  }

type t =
  { keeper : string
  ; trace_id : string
  ; checkpoint_messages : int
        (** Messages in the saved checkpoint, excluding the wake line. *)
  ; wake_line_bytes : int
        (** The wake line as the composition's encoder counts it, the
            figure the assembly subtracts from the transmitted bytes. *)
  ; walk : (walk, walk_refusal) result
  ; candidates : candidate list
        (** Every candidate of the keeper's lane, in the order the next
            fresh cycle walks them; each with its own ledger front,
            and the seed the trace gives them alike when the pair has no
            ledger. Empty when [walk] is refused. *)
  }

val forecast : config:Workspace.config -> keeper_name:string -> (t, string) result
(** [Error] when the keeper is unknown or its checkpoint cannot be read. A
    checkpoint of a version this build supersedes is the fresh state the next
    turn starts from: the forecast carries no saved history.

    The checkpoint is read read-only: the forecast keeps no proof, so it
    never displaces the one the Keeper's turn keeps for its next save.
    Range projection measures the actual checkpoint's messages and uses the
    turn driver's continuity and position checks. *)

val to_json : t -> Yojson.Safe.t

val declared_at : declared:string list -> string -> int option
(** The index of a runtime id in a lane's declaration, [None] when absent. *)

val carry
  :  ?past_max_context:Keeper_carried_range.past_max_context
  -> ?held_window:Keeper_carried_range.held_window
  -> measure:(Agent_core.Types.message -> int)
  -> continuity:Keeper_turn_continuity.continuity option
  -> front:Keeper_carried_front.seed option
  -> accepted:Keeper_carried_front.seed option
  -> turn_start:Keeper_carried_front.turn_start
  -> this_turn_start:int option
  -> counted_tokens:int option
  -> Agent_core.Types.message list
  -> carried
(** The pure arithmetic: {!Keeper_carried_range.choose_range_start}
    over these values, projected by
    {!Keeper_carried_range.project_range_start}. The messages are
    a whole history: their first is message 0. [counted_tokens]
    rides along only when the range opens on a ledger [front].
    [past_max_context] is the size signal the driver reads at a turn's first
    request ({!Keeper_carried_range.past_max_context}); omitted,
    no window moves for size. [held_window] is the window
    the driver holds at that request
    ({!Keeper_carried_range.held_window}); omitted, nothing is
    held. *)

(** What the turn driver reads before a turn's first request, over a history
    with the autonomous wake line appended as its newest atom. The same for
    every candidate of the turn. *)
type range_reads =
  { messages : Agent_core.Types.message list  (** The history and the wake line. *)
  ; atom_count : int
        (** Count from the same {!Runtime_model_input_tail_window.atom_opening_index}
            as [digest_at], shared by every candidate of this observation. *)
  ; digest_at : int -> string option
        (** Opening-digest lookup for [messages]. *)
  ; openings : Runtime_model_input_tail_window.openings
        (** The openings [atom_count] and [digest_at] come from. *)
  ; continuity : Keeper_turn_continuity.continuity
        (** {!Keeper_turn_continuity.read_keeper_continuity}. *)
  ; continuity_note : Keeper_turn_continuity.continuity_note option
        (** Why [continuity] has no read end; not logged. *)
  ; turn_start : Keeper_carried_front.turn_start
  ; boundary_before_history : int option
        (** {!Keeper_turn_continuity.turn_starts.boundary_before_history}. *)
  ; continues : Keeper_turn_log_store.continuation
        (** {!Keeper_turn_continuity.turn_starts.continues}: whether
            the last unit on this trace ended with a rolled-over turn. *)
  ; this_turn_start : int option
        (** Where the next turn begins: after every atom of the history
            before the wake line. *)
  ; seed_read : Keeper_carried_front.seed_read Lazy.t
        (** {!Keeper_carried_front.read_seed}, read when first forced. *)
  }

val read_range :
  config:Workspace.config ->
  keeper_name:string ->
  trace_id:string ->
  first_message:int ->
  Agent_core.Types.message list ->
  range_reads
(** The reads over the trace's saved history, whose first message is message
    number [first_message]: 0 for a whole history, a checkpoint tail's base
    for a tail. The seed is not read yet. *)

type first_request =
  { start_atom : int
        (** [first_atom] of [carried], known without measuring a message. *)
  ; carried : carried Lazy.t
        (** Forcing it encodes every message of the range to count its bytes. *)
  ; ledger_front : Keeper_carried_front.seed option
        (** The front of the last request on this (keeper, runtime, trace)
            while the history still holds that ledger; [None] when there is
            no ledger, it does not hold, or its last request carried no atom. *)
  }

val first_request :
  keeper_name:string -> trace_id:string -> runtime_id:string -> range_reads -> first_request
(** The range the next request on [runtime_id] carries, as the driver
    composes it: the front is the pair's ledger while it holds, else the
    seed; the accepted start is the seed and is read only for a Librarian
    point. {!forecast} and the turn's System basis
    ({!Keeper_turn_system}) both call it over a whole history. Over a tail
    it answers as the tail alone would, which can differ from the whole
    history's answer; {!first_request_after} says when. *)

(** Why a tail cannot answer {!first_request} as the whole history would:
    a position the range reads names a message before the tail's first. *)
type whole_history_required =
  | Read_end_before_base of { closed_messages : int }
      (** The Memory writer read to [closed_messages] closed messages. The
          whole history carries its working state from there; the tail has
          no read end. *)
  | Turn_boundary_before_base of { closed_messages : int }
      (** The turn log's last unit on this trace ends after
          [closed_messages] closed messages (0: no unit has ended). The
          whole history starts a range with no front there; the tail opens
          on the newest atom alone. *)
  | Ledger_before_base
      (** The runtime's ledger names an atom before the tail
          ({!Keeper_model_input_ledger.Table.Names_before_list}). The whole
          history may hold it and start from its front; the tail starts from
          the seed. *)
  | Seed_before_base of { message : int }
      (** The newest response-observed front names message [message], which
          the range reads as its front or its accepted start. An
          empty-history front names message 0. *)

val whole_history_required_to_string : whole_history_required -> string

type tail_first_request =
  | First_request of first_request
      (** What {!first_request} gives over the whole history, its atoms
          counted from the tail's first. *)
  | Whole_history_required of whole_history_required

val first_request_after :
  keeper_name:string -> trace_id:string -> runtime_id:string -> range_reads -> tail_first_request
(** {!first_request} over reads of a tail ({!read_range} with its base as
    [first_message]), or why the whole history is needed for it. The read
    end and the turn boundary are checked first, then the ledger, then the
    seed when the range reads it: when no ledger holds, or under a read end.
    Over a whole history it is always {!First_request}. *)


type composition =
  { fixed_bytes : int  (** Tool schemas + keeper instructions. *)
  ; instructions_bytes : int
  ; schemas_bytes : int
  ; first_round_pinned_bytes : int option
        (** Every other prompt block, or [None] when the composition carries
            no block that only a first round injects: the post-tool shape. *)
  ; pinned_blocks : (Prompt_block_id.t * int) list
        (** Those blocks in assembly order; empty for the post-tool shape. *)
  }

val read_composition : Turn_record.input_component list -> composition

type record_reading =
  { turn : int
  ; runtime_id : string  (** As the record names it. *)
  ; completed : bool  (** The record carries a stop reason. *)
  ; composition : composition
  }

val select_parts
  :  runtime_id:string
  -> records_read:int
  -> record_reading list
  -> (measured_parts, parts_refusal) result
(** Oldest first. [reserved] from the newest completed reading on
    [runtime_id]; [pinned] from the newest first-round reading on any lane,
    completed or not. *)

val assembly : wake_bytes:int -> history_atoms:int -> measured_parts -> carried -> slot list
(** The pure layout, for tests: the slots in travel order for one carried
    range. [history_atoms] counts the wake line, as {!candidate.history_atoms}
    does, and the range always carries it as its newest atom. *)
