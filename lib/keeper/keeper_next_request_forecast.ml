(* Keeper_next_request_forecast — what the next Agent Core request would
   carry, computed from the same values a turn uses, without a turn.

   The arithmetic is the turn driver's (RFC keeper-context-window-in-tokens
   §13.4, §13.6): the range starts where
   [Keeper_carried_range.choose_range_start] says -- the Memory
   writer's read end, else the pair's front, else the turn start -- over the
   durable history with the wake line appended as the newest atom. The
   writer's view and the front are read live; R (tool schemas + keeper
   instructions) and the pinned blocks (memory recall, dynamic context, ...)
   are taken from the turn records of completed turns on the same runtime,
   because a turn measures them with the encoder the composition uses and
   nothing outside a turn assembles them without side effects (a preview
   would consume the operator note and advance nothing else it should).

   Two readings, two turns: a record describes the turn's latest request.
   The schemas and the instructions are the lane's and ride every round, so
   R comes from the newest record of a completed turn on the same runtime;
   an errored turn's record names the requested runtime ([settled_runtime_id]
   falls back to it) while its composition may be a failed attempt's on
   another lane, and [finish_reason] is [None] on exactly that path. The
   pinned blocks are the keeper's, the same content whichever lane runs, and
   a post-tool round drops every block
   [Prompt_block_id.injected_on_post_tool_round] refuses, so a first-round
   composition is recorded mostly by single-request turns: official-client
   turns (one request each) and turns that errored on their first request.
   Pinned therefore comes from the newest first-round composition on any
   lane, completed or not; a composition is real once it was measured, since
   the record carries none when no request reached the wire. Keepers walk
   three or four lanes, and on 2026-09-16 analyst's newest 200 records held
   no completed first round on its bound lane and 78 on claude_code.

   Beside the figures, the layout: the same parts in the order the request
   carries them, so an operator reads what travels first and what last
   rather than which producer is largest. *)

type measured_parts =
  { reserved_turn : int
  ; reserved_bytes : int
  ; instructions_bytes : int
  ; schemas_bytes : int
  ; pinned_turn : int
  ; pinned_runtime_id : string
  ; pinned_bytes : int
  ; pinned_blocks : (Prompt_block_id.t * int) list
  }

type parts_refusal =
  | No_composition_on_runtime of { records_read : int }
  | No_first_round_composition of { records_read : int; newest_turn : int }

let parts_refusal_to_string = function
  | No_composition_on_runtime { records_read } ->
    Printf.sprintf
      "no completed turn on this runtime carried a composition in the newest %d records"
      records_read
  | No_first_round_composition { records_read; newest_turn } ->
    Printf.sprintf
      "the newest %d turn records hold no first-round composition on any lane (newest \
       completed turn on this runtime #%d); only a first round carries the pinned blocks"
      records_read
      newest_turn
;;

type lane_refusal =
  | Not_materialized of { runtime_id : string }
  | Not_agent_core of { runtime_id : string }

let lane_refusal_to_string = function
  | Not_materialized { runtime_id } ->
    Printf.sprintf "runtime %s is not materialized" runtime_id
  | Not_agent_core { runtime_id } ->
    Printf.sprintf
      "%s is an official-client runtime: the spawned client owns its context and masc \
       carries no range for it"
      runtime_id
;;

type carried =
  { first_atom : int
  ; kept_atoms : int
  ; transmitted_bytes : int
  ; preamble_bytes : int option
  ; origin : Keeper_carried_front.origin
  ; counted_tokens : int option
  }

type slot =
  | System_prompt of { bytes : int }
  | Tools of { bytes : int }
  | Preamble of { bytes : int }
  | History of { atoms : int; of_atoms : int; bytes : int }
  | Wake_line of { bytes : int }
  | System_context of { bytes : int; blocks : (Prompt_block_id.t * int) list }

type place =
  { walks_at : int
  ; declared_at : int option
  ; rest : Keeper_walk_rest.path_rest
  }

type walk =
  { lane_id : string
  ; declared : string list
  }

type walk_refusal =
  | Route_missing of Keeper_meta_contract.missing_runtime_route
  | Assignment_refused of Keeper_walk_order.assignment_refusal

let walk_refusal_to_string = function
  | Route_missing missing -> Keeper_meta_contract.missing_runtime_route_to_string missing
  | Assignment_refused refusal -> Keeper_walk_order.assignment_refusal_to_string refusal
;;

type candidate =
  { runtime_id : string
  ; lane : (unit, lane_refusal) result
  ; parts : (measured_parts, parts_refusal) result
  ; history_atoms : int
  ; carried : carried option
  ; assembly : slot list option
  ; place : place
  }

let declared_at ~declared runtime_id =
  let rec go index = function
    | [] -> None
    | id :: rest -> if String.equal id runtime_id then Some index else go (index + 1) rest
  in
  go 0 declared
;;

type t =
  { keeper : string
  ; trace_id : string
  ; checkpoint_messages : int
  ; wake_line_bytes : int
  ; walk : (walk, walk_refusal) result
  ; candidates : candidate list
  }


let measure (message : Agent_core.Types.message) =
  String.length
    (Yojson.Safe.to_string (Keeper_context_core.message_to_json message))
;;

let range_start ~past_max_context ~held_window ~continuity ~front ~accepted ~turn_start
      ~this_turn_start ~digest_at =
  let { Keeper_carried_range.start; outlived_seed = _; moved_at_max_context = _ } =
    Keeper_carried_range.choose_range_start
      ~past_max_context
      ~held_window
      ~continuity
      ~front
      ~accepted
      ~history_digest_at:digest_at
      ~turn_boundary:turn_start
      ~this_turn_start
  in
  start
;;

(* Encodes every pinned and carried message to count its bytes. *)
let carry_from ~measure ~held_window ~counted_tokens ~atom_count ~first_message start messages =
  (* The ledger's count is read for a range its own front opened; any other
     start shows none, the front the size signal moved to among them. *)
  let counted_tokens =
    match start with
    | Keeper_carried_range.From_seed { source = Keeper_carried_front.Ledger; _ } ->
      counted_tokens
    | Keeper_carried_range.From_seed
        { source =
            ( Keeper_carried_front.Turn_record _
            | Keeper_carried_front.Turn_start_after_refusal
            | Keeper_carried_front.This_turn_start_after_refusal
            | Keeper_carried_front.Turn_start_at_max_context
            | Keeper_carried_front.Librarian_point_at_max_context )
        ; _
        }
    | Keeper_carried_range.From_covered _
    | Keeper_carried_range.Past_librarian_point _
    | Keeper_carried_range.From_turn_boundary _ -> None
  in
  let projection, transmitted_bytes =
    Keeper_carried_range.project_range_start
      ~first_message
      ~working_state:(Keeper_carried_range.carried_working_state ~held_window start)
      ~measure_message_bytes:measure
      ~atom_count
      start
      messages
  in
  (* The preamble is in the projected list only when the range opens on a
     message that cannot open a conversation; measured with the same encoder
     so it can be taken back out of [transmitted_bytes]. *)
  let preamble_bytes =
    List.find_map
      (fun message ->
        if Runtime_model_input_tail_window.is_synthetic_preamble message
        then Some (measure message)
        else None)
      projection.Runtime_model_input_tail_window.messages
  in
  { first_atom = projection.Runtime_model_input_tail_window.dropped_atoms
  ; kept_atoms =
      projection.Runtime_model_input_tail_window.atom_count
      - projection.Runtime_model_input_tail_window.dropped_atoms
  ; transmitted_bytes
  ; preamble_bytes
  ; origin = Keeper_carried_range.range_start_origin start
  ; counted_tokens
  }
;;

let carry ?past_max_context ?held_window ~measure ~continuity ~front ~accepted ~turn_start
      ~this_turn_start ~counted_tokens messages =
  let atom_count, digest_at = Runtime_model_input_tail_window.atom_opening_index messages in
  let start =
    range_start ~past_max_context ~held_window ~continuity ~front ~accepted ~turn_start
      ~this_turn_start ~digest_at
  in
  carry_from ~measure ~held_window ~counted_tokens ~atom_count ~first_message:0 start messages
;;

(* The request in travel order. The system prompt and the tool array are
   request fields beside the messages; among the messages the preamble comes
   first when the range prepended one, then the carried atoms oldest first,
   then the wake line as the newest atom, and last the "[system context]"
   message [Agent_turn.prepare_messages] appends so the conversation prefix
   stays byte-identical for provider caches. The wake line is the newest of
   the carried atoms and the range always carries it, so it is taken out of
   the history slot on both counts. *)
let assembly ~wake_bytes ~history_atoms (parts : measured_parts) (carried : carried) =
  let preamble, preamble_bytes =
    match carried.preamble_bytes with
    | Some bytes -> Some (Preamble { bytes }), bytes
    | None -> None, 0
  in
  [ Some (System_prompt { bytes = parts.instructions_bytes })
  ; Some (Tools { bytes = parts.schemas_bytes })
  ; preamble
  ; Some
      (History
         { atoms = carried.kept_atoms - 1
         ; of_atoms = history_atoms - 1
         ; bytes = carried.transmitted_bytes - preamble_bytes - wake_bytes
         })
  ; Some (Wake_line { bytes = wake_bytes })
  ; Some (System_context { bytes = parts.pinned_bytes; blocks = parts.pinned_blocks })
  ]
  |> List.filter_map Fun.id
;;

(* Whether the turn driver would compose a range for this runtime at all.
   An official-client runtime carries none: the spawned client owns its
   context. *)
let lane_for ~runtime_id (runtime : Runtime_instance.t option) =
  match Keeper_carried_front.composer_of_runtime runtime with
  | Keeper_carried_front.Not_materialized -> Error (Not_materialized { runtime_id })
  | Keeper_carried_front.Hands_over_its_own_list -> Error (Not_agent_core { runtime_id })
  | Keeper_carried_front.Composes_from_the_history -> Ok ()
;;

type composition =
  { fixed_bytes : int
  ; instructions_bytes : int
  ; schemas_bytes : int
  ; first_round_pinned_bytes : int option
  ; pinned_blocks : (Prompt_block_id.t * int) list
  }

(* Keeper instructions and the Goal observation ride in the system prompt; the
   remaining prompt blocks, Completion Authority, the constitution amendments
   and the Goals awaiting proof among them, are counted
   as pinned extra context. A turn record names a block by its id, not by the
   carrier it rode, so the three an Agent Core request carries in its issued
   System, the Goals awaiting proof, the complete current norms and the Skill
   list ([Keeper_run_prompt.assemble_request_context]), are counted with the
   pinned blocks too: the sum is the request's, the split between the two
   slots is not (#50908). Message kinds are the
   history the range decides about and belong to neither. A composition is a
   first round's when it carries a block the post-tool assembly drops; the
   predicate is the assembly's own, and so is the block order: the assembly
   stable-sorts by [Prompt_block_id.cache_rank]. *)
let read_composition (components : Turn_record.input_component list) =
  let instructions, schemas, blocks_reversed, first_round =
    List.fold_left
      (fun (instructions, schemas, blocks, first_round)
           (component : Turn_record.input_component) ->
        match component.Turn_record.component with
        | Turn_record.Tool_schemas ->
          instructions, schemas + component.bytes, blocks, first_round
        | Turn_record.Prompt_block
            (Prompt_block_id.Keeper_instructions | Prompt_block_id.Active_goals | Prompt_block_id.Direct_input_source) ->
          instructions + component.bytes, schemas, blocks, first_round
        | Turn_record.Prompt_block
            (( Prompt_block_id.Dynamic_context
             | Prompt_block_id.Completion_authority
             | Prompt_block_id.Goals_awaiting_proof
             | Prompt_block_id.Constitution_amendments
             | Prompt_block_id.Available_skills
             | Prompt_block_id.Temporal_summary
             | Prompt_block_id.Memory_os_recall
             | Prompt_block_id.Librarian_working_context
             | Prompt_block_id.Recalled_memory
             | Prompt_block_id.Recalled_memory_status
             | Prompt_block_id.Operator_note
             | Prompt_block_id.Arrived_stimuli
             | Prompt_block_id.Meter ) as id) ->
          ( instructions
          , schemas
          , (id, component.bytes) :: blocks
          , first_round || not (Prompt_block_id.injected_on_post_tool_round id) )
        | Turn_record.Message_user
        | Turn_record.Message_system
        | Turn_record.Message_assistant_text
        | Turn_record.Message_thinking
        | Turn_record.Message_redacted_thinking
        | Turn_record.Message_tool_use
        | Turn_record.Message_tool_result
        | Turn_record.Message_image
        | Turn_record.Message_document
        | Turn_record.Message_audio -> instructions, schemas, blocks, first_round)
      (0, 0, [], false)
      components
  in
  let pinned_blocks =
    List.stable_sort
      (fun (left, _) (right, _) ->
        Int.compare (Prompt_block_id.cache_rank left) (Prompt_block_id.cache_rank right))
      (List.rev blocks_reversed)
  in
  let pinned = List.fold_left (fun sum (_, bytes) -> sum + bytes) 0 pinned_blocks in
  { fixed_bytes = instructions + schemas
  ; instructions_bytes = instructions
  ; schemas_bytes = schemas
  ; first_round_pinned_bytes = (if first_round then Some pinned else None)
  ; pinned_blocks = (if first_round then pinned_blocks else [])
  }
;;

type record_reading =
  { turn : int
  ; runtime_id : string
  ; completed : bool
  ; composition : composition
  }

(* Oldest first; each step keeps the newer answer. *)
let select_parts ~runtime_id ~records_read (readings : record_reading list) =
  let newest_fixed, newest_pinned =
    List.fold_left
      (fun (newest_fixed, newest_pinned) reading ->
        ( (if reading.completed && String.equal reading.runtime_id runtime_id
           then Some (reading.turn, reading.composition)
           else newest_fixed)
        , match reading.composition.first_round_pinned_bytes with
          | Some pinned ->
            Some (reading.turn, reading.runtime_id, pinned, reading.composition.pinned_blocks)
          | None -> newest_pinned ))
      (None, None)
      readings
  in
  match newest_fixed, newest_pinned with
  | Some (reserved_turn, fixed), Some (pinned_turn, pinned_runtime_id, pinned_bytes, pinned_blocks)
    ->
    Ok
      { reserved_turn
      ; reserved_bytes = fixed.fixed_bytes
      ; instructions_bytes = fixed.instructions_bytes
      ; schemas_bytes = fixed.schemas_bytes
      ; pinned_turn
      ; pinned_runtime_id
      ; pinned_bytes
      ; pinned_blocks
      }
  | Some (newest_turn, _), None ->
    Error (No_first_round_composition { records_read; newest_turn })
  | None, _ -> Error (No_composition_on_runtime { records_read })
;;

let record_runtime (record : Turn_record.t) =
  match record.Turn_record.request_wire_observation with
  | Some observation -> observation.Turn_record.runtime_profile
  | None -> record.Turn_record.runtime_profile
;;

(* Recent compositions are diagnostic samples (lane-smith: one first-round
   record in thirteen on 2026-09-16). This limit does not bound the search
   for the carried front's last response observation. *)
let recent_records_read = 200

(* Every record with an exact composition is read; [select_parts] decides
   which lane and which completion each figure may come from. [finish_reason]
   is the stop reason the receipt recorded and is [None] on the error path,
   the path on which the record's runtime is the requested one rather than
   the one whose composition it holds (analyst turn #4031: named glm-coding,
   held claude_code's schemas). *)
(* The records that parse, and how many lines were read for them: a
   refusal names the count read, a line that does not parse included. *)
let records_of_store ~config ~keeper_name =
  let store = Keeper_types_support.keeper_turn_record_store config keeper_name in
  let lines = Dated_jsonl.read_recent store recent_records_read in
  ( List.filter_map
      (fun json ->
        match Turn_record.of_json json with
        | Error _ -> None
        | Ok record -> Some record)
      lines
  , List.length lines )
;;

let readings_of_records (records : Turn_record.t list) =
  List.filter_map
    (fun (record : Turn_record.t) ->
      match record.Turn_record.input_components with
      | None -> None
      | Some components ->
        Some
          { turn = record.Turn_record.absolute_turn
          ; runtime_id = record_runtime record
          ; completed = Option.is_some record.Turn_record.finish_reason
          ; composition = read_composition components
          })
    records
;;

(* The wake line as the range's encoder counts it, the same figure the
   assembly subtracts from the transmitted bytes. It is the wake prompt with
   the [Reply delivery] block that closes every scheduler-started turn's
   input, for a wake that carries no channel. The turn also appends answered
   Asks and names the channel its wake carries; neither is known before the
   turn. *)
let wake_line () =
  let text =
    String.concat "\n\n"
      [ Env_config_keeper.KeeperAutonomous.default_wake_prompt
      ; Keeper_wake_reply_delivery.render ~origin_channel:None
      ]
  in
  let message =
    { origin = Llm_provider.Types.Conversation;  Agent_core.Types.role = Agent_core.Types.User
    ; content = [ Agent_core.Types.Text text ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  message, measure message
;;

type range_reads =
  { messages : Agent_core.Types.message list
  ; atom_count : int
  ; digest_at : int -> string option
  ; openings : Runtime_model_input_tail_window.openings
  ; continuity : Keeper_turn_continuity.continuity
  ; continuity_note : Keeper_turn_continuity.continuity_note option
  ; turn_start : Keeper_carried_front.turn_start
  ; boundary_before_history : int option
  ; continues : Keeper_turn_log_store.continuation
  ; this_turn_start : int option
  ; seed_read : Keeper_carried_front.seed_read Lazy.t
  }

let read_range ~config ~keeper_name ~trace_id ~first_message history =
  let wake, (_ : int) = wake_line () in
  let messages = history @ [ wake ] in
  let openings = Runtime_model_input_tail_window.openings_from ~first_message messages in
  (* The turn log and the Memory read end count messages of the stored
     history, as the driver reads them before the wake line joins it. *)
  let history_openings = Runtime_model_input_tail_window.openings_from ~first_message history in
  let atom_count = Runtime_model_input_tail_window.openings_atom_count openings in
  let digest_at = Runtime_model_input_tail_window.opening_digest openings in
  (* The read end every candidate of the turn starts from, as the driver
     reads it once per turn. Its note is the turn's to log; a reader here
     only looks, and a tail entry reads it for a read end before the tail. *)
  let continuity, continuity_note =
    match Runtime_account_access.engine_keeper_admission keeper_name with
    | Runtime_account_access.Registered_operator_keeper ->
      Keeper_turn_continuity.read_keeper_continuity
        ~config ~keeper_name ~trace_id ~openings:history_openings
    | Runtime_account_access.Active_person_keeper _
    | Runtime_account_access.Owner_disabled _
    | Runtime_account_access.Unregistered_keeper
    | Runtime_account_access.Authz_uncertain ->
      Keeper_turn_continuity.No_read_end, None
  in
  let starts =
    Keeper_turn_continuity.turn_starts
      ~config ~keeper_name ~trace_id ~openings:history_openings
  in
  { messages
  ; atom_count
  ; digest_at
  ; openings
  ; continuity
  ; continuity_note
  ; (* Where a candidate with no front starts: the end of the last
       completed turn on this history, as the driver reads it. *)
    turn_start = starts.Keeper_turn_continuity.boundary
  ; boundary_before_history = starts.Keeper_turn_continuity.boundary_before_history
  ; continues = starts.Keeper_turn_continuity.continues
  ; (* The next turn is not open yet. It begins from the history as it is
       stored now, after its every atom, before the wake line. *)
    this_turn_start = Some (Runtime_model_input_tail_window.openings_atom_count history_openings)
  ; (* Stdlib lazy: private to the synchronous reader of these values, never
       shared across fibers. A ledger that holds needs no store scan unless a
       Librarian point weighs the accepted start; candidates share the one
       read when they need it. *)
    seed_read =
      lazy
        (Keeper_carried_front.read_seed
           ~config ~keeper_name ~trace_id ~scope:Keeper_carried_front.Seed_only ~openings)
  }
;;

type first_request =
  { start_atom : int
  ; carried : carried Lazy.t
  ; ledger_front : Keeper_carried_front.seed option
  }

(* The pair's ledger while this history holds its positions. *)
let holding reads = function
  | Some ledger when Keeper_model_input_ledger.holds ~digest_at:reads.digest_at ledger ->
    Some ledger
  | Some (_ : Keeper_model_input_ledger.t) | None -> None
;;

(* Whether the composition reads the seed: as the front when no ledger
   holds, and as the accepted start under a Librarian point. *)
let reads_seed reads ~holding =
  Option.is_none holding
  ||
  match reads.continuity with
  | Keeper_turn_continuity.Covered _ -> true
  | Keeper_turn_continuity.No_read_end -> false
;;

(* The front the driver reads when the turn has no Librarian point: the
   pair's ledger while this history holds its positions, else the seed the
   newest response-observed record on the trace gives every candidate alike.
   Only reads: a ledger that does not hold is passed over here and dropped by
   the turn driver's next composition. Where the range starts is then the
   driver's own choice ({!Keeper_carried_range.choose_range_start}).
   A Librarian point weighs the seed alone, never the ledger: the driver reads
   the accepted start from the turn record, and only for a Librarian point. *)
let compose ~runtime_id reads ~holding =
  let seed = lazy (Lazy.force reads.seed_read).Keeper_carried_front.seed in
  let ledger_front, front, counted_tokens, past_max_context, held_window =
    match holding with
    | Some ledger ->
      let front = Keeper_carried_front.of_ledger ledger in
      (* The next request carries the turn context. It is a turn's first
         unless the turn the ledger's last request ran in is still open without
         a rollover, as the driver reads it
         ({!Keeper_carried_range.opens_turn_for_request}). At a
         turn's first request the driver reads the size signal and the
         window it holds from the same ledger and the same input-budget
         declaration; in a turn still open it holds the window and reads no
         signal. *)
      let opens_turn =
        Keeper_carried_range.opens_turn_for_request
          ~continues:reads.continues
          ~first_composition_in_attempt:true
          ~turn_context:true
          ~turn_boundary:
            (Keeper_carried_range.turn_boundary_for_ledger reads.turn_start)
          (Some ledger)
      in
      let input_limit =
        Keeper_turn_input_limit.input_limit_of_runtime
          (Runtime.get_runtime_by_id runtime_id)
      in
      (* Whether the turn before goes as markers is the driver's choice, made
         from the Keeper's tools, which this read has none of. It is read as
         what this ledger's last request did. *)
      let finished_turn = ledger.Keeper_model_input_ledger.last.finished_turn in
      ( front
      , front
      , ledger.Keeper_model_input_ledger.total_tokens
      , (if opens_turn
         then
           Keeper_carried_range.past_max_context ~input_limit ~finished_turn
             ~continuity:(Some reads.continuity) ~history_digest_at:reads.digest_at
             ~turn_boundary:reads.turn_start (Some ledger)
         else None)
      , Keeper_carried_range.held_window ~opens_turn ~input_limit ~finished_turn
          ~history_digest_at:reads.digest_at (Some ledger) )
    | None -> None, Lazy.force seed, None, None, None
  in
  let accepted =
    match reads.continuity with
    | Keeper_turn_continuity.Covered _ -> Lazy.force seed
    | Keeper_turn_continuity.No_read_end -> None
  in
  let start =
    range_start ~past_max_context ~held_window ~continuity:(Some reads.continuity) ~front
      ~accepted ~turn_start:reads.turn_start ~this_turn_start:reads.this_turn_start
      ~digest_at:reads.digest_at
  in
  { start_atom =
      Keeper_carried_range.range_first_atom ~atom_count:reads.atom_count start
  ; (* Private to the synchronous reader of this value, as [seed_read] is. A
       turn that starts asks only where its range opens. *)
    carried =
      lazy
        (carry_from
           ~measure:(Keeper_context_core.message_measurer ())
           ~held_window
           ~counted_tokens
           ~atom_count:reads.atom_count
           ~first_message:(Runtime_model_input_tail_window.openings_first_message reads.openings)
           start
           reads.messages)
  ; ledger_front
  }
;;

let first_request ~keeper_name ~trace_id ~runtime_id reads =
  compose ~runtime_id reads
    ~holding:
      (holding reads
         (Keeper_model_input_ledger.Table.lookup
            ~keeper_name ~runtime_id ~session_id:trace_id ~openings:reads.openings))
;;

type whole_history_required =
  | Read_end_before_base of { closed_messages : int }
  | Turn_boundary_before_base of { closed_messages : int }
  | Ledger_before_base
  | Seed_before_base of { message : int }

let whole_history_required_to_string = function
  | Read_end_before_base { closed_messages } ->
    Printf.sprintf "the Memory writer read to %d closed messages, before the tail" closed_messages
  | Turn_boundary_before_base { closed_messages } ->
    Printf.sprintf "the turn log's last unit ends after %d closed messages, before the tail"
      closed_messages
  | Ledger_before_base -> "the runtime's last request names an atom before the tail"
  | Seed_before_base { message } ->
    Printf.sprintf "the recorded front names message %d, before the tail" message
;;

type tail_first_request =
  | First_request of first_request
  | Whole_history_required of whole_history_required

(* A read end the tail cannot place: the whole history reads it as a place
   ([Covered]) where the tail reads none. Every other note says the same of
   both. *)
let read_end_before_base reads =
  match reads.continuity_note with
  | Some
      (Keeper_turn_continuity.Read_end_unresolved
         (Keeper_covered_point.History_starts_after { closed_messages; first_message = _ })) ->
    Some (Read_end_before_base { closed_messages })
  | Some
      (Keeper_turn_continuity.Read_end_unresolved
         ( Keeper_covered_point.Other_trace _ | Keeper_covered_point.History_shorter _
         | Keeper_covered_point.Reset_unread _ | Keeper_covered_point.Turn_log_unread _ ))
  | Some
      ( Keeper_turn_continuity.No_view _
      | Keeper_turn_continuity.Nothing_read )
  | None -> None
;;

(* A recorded front the tail cannot place. A dropped seed whose message is
   before the tail is one the whole history may open. An empty-history front
   reads as the list's first atom, which is message 0 only on the whole
   history. A refused start is not read here ([Seed_only]). *)
let seed_before_base ~first_message (read : Keeper_carried_front.seed_read) =
  let kept_before =
    match read.seed with
    | Some { Keeper_carried_front.front = Model_input_front.Empty_history; _ } when first_message > 0
      -> Some (Seed_before_base { message = 0 })
    | Some
        { Keeper_carried_front.front =
            Model_input_front.(Empty_history | At_atom _ | After_history _)
        ; _
        }
    | None -> None
  in
  let dropped_before =
    List.find_map
      (function
        | Keeper_carried_front.Dropped_seed
            { front =
                Model_input_front.Stored.(
                  At_atom witness | From_first_atom witness | After_history witness)
            ; _
            }
          when witness.Model_input_front.Stored.message < first_message ->
          Some (Seed_before_base { message = witness.message })
        | Keeper_carried_front.Dropped_seed
            { front =
                Model_input_front.Stored.(
                  At_atom _ | From_first_atom _ | After_history _ | Empty_history | Floor
                  | Handoff_list)
            ; _
            }
        | Keeper_carried_front.Dropped_refused_start _ -> None)
      read.dropped
  in
  match kept_before with
  | Some _ -> kept_before
  | None -> dropped_before
;;

let first_request_after ~keeper_name ~trace_id ~runtime_id reads =
  let first_message = Runtime_model_input_tail_window.openings_first_message reads.openings in
  let ledger () =
    match
      Keeper_model_input_ledger.Table.lookup_on
        ~keeper_name ~runtime_id ~session_id:trace_id ~openings:reads.openings
    with
    | Keeper_model_input_ledger.Table.On_list ledger -> Ok (Some ledger)
    | Keeper_model_input_ledger.Table.Not_on_list -> Ok None
    | Keeper_model_input_ledger.Table.Names_before_list -> Error Ledger_before_base
  in
  let seed ~holding =
    if reads_seed reads ~holding
    then seed_before_base ~first_message (Lazy.force reads.seed_read)
    else None
  in
  match read_end_before_base reads, reads.boundary_before_history with
  | Some reason, (Some _ | None) -> Whole_history_required reason
  | None, Some closed_messages ->
    Whole_history_required (Turn_boundary_before_base { closed_messages })
  | None, None ->
    (match ledger () with
     | Error reason -> Whole_history_required reason
     | Ok ledger ->
       let holding = holding reads ledger in
       (match seed ~holding with
        | Some reason -> Whole_history_required reason
        | None -> First_request (compose ~runtime_id reads ~holding)))
;;

let candidate
      ~keeper_name
      ~trace_id
      ~reads
      ~history_atoms
      ~wake_bytes
      ~readings
      ~records_read
      ~place
      runtime_id
  =
  let runtime = Runtime.get_runtime_by_id runtime_id in
  let lane = lane_for ~runtime_id runtime in
  let parts = select_parts ~runtime_id ~records_read readings in
  let carried =
    match lane with
    | Error _ -> None
    | Ok () ->
      Some (Lazy.force (first_request ~keeper_name ~trace_id ~runtime_id reads).carried)
  in
  let assembly =
    match parts, carried with
    | Ok parts, Some carried -> Some (assembly ~wake_bytes ~history_atoms parts carried)
    | Error _, _ | Ok _, None -> None
  in
  { runtime_id
  ; lane
  ; parts
  ; history_atoms
  ; carried
  ; assembly
  ; place
  }
;;

let forecast ~config ~keeper_name =
  match Keeper_meta_store.read_meta config keeper_name with
  | Error message -> Error message
  | Ok None -> Error (Printf.sprintf "keeper %S not found" keeper_name)
  | Ok (Some meta) ->
    let trace_id = Keeper_id.Trace_id.to_string meta.Keeper_meta_contract.runtime.trace_id in
    let session_dir = Keeper_types_support.keeper_session_dir config trace_id in
    (* Read the actual history read-only. A load for a save would replace
       the proof the Keeper's turn keeps with one naming this forecast's
       copy of the messages, and the turn's next save would then plan in
       full. Boundary lines attest only their named positions, not an
       arbitrary carried front or the checkpoint's message bytes. *)
    (match
       Keeper_checkpoint_store.turn_history_of_load
         (Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:trace_id)
     with
     | Error error ->
       Error (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
     | Ok saved_history ->
       (* The turn the forecast predicts starts without saved history for a
          Keeper that has none yet and for one whose checkpoint an earlier
          version wrote; neither is a forecast it cannot make. *)
       let history =
         match saved_history with
         | Keeper_checkpoint_store.Saved_history checkpoint ->
           checkpoint.Agent_core.Checkpoint.messages
         | Keeper_checkpoint_store.No_saved_history
         | Keeper_checkpoint_store.Saved_history_superseded _ -> []
       in
       let (_ : Agent_core.Types.message), wake_line_bytes = wake_line () in
       (* The whole history was read, so its first message is message 0. *)
       let reads = read_range ~config ~keeper_name ~trace_id ~first_message:0 history in
       let history_atoms = reads.atom_count in
       let route = Keeper_meta_contract.runtime_route ~keeper_name:meta.name in
       (* NDT-OK: one wall-clock read at the boundary, compared with stored expiries. *)
       let now = Unix.gettimeofday () in
       let records, records_read = records_of_store ~config ~keeper_name in
       let readings = readings_of_records records in
       let walk, candidates =
         (* The walk this Keeper's next turn takes: a failed attempt it
            recorded itself does not move the head. *)
         let walk =
           Keeper_walk_owner.Fresh_walk_by
             (Runtime_candidate_backpressure.keeper_recorder ~keeper_name:meta.name)
         in
         match
           Result.bind
             (Result.map_error (fun missing -> Route_missing missing) route)
             (fun assignment_id ->
                Keeper_walk_order.assignment_walk_order ~now ~walk
                  ~spill:(Runtime.spill_of_keeper ~keeper_name:meta.name)
                  assignment_id
                |> Result.map_error (fun refusal -> Assignment_refused refusal))
         with
         | Error refusal -> Error refusal, []
         | Ok { Keeper_walk_order.lane_id; declared; order } ->
           ( Ok { lane_id; declared }
           , List.mapi
               (fun walks_at runtime_id ->
                  candidate
                    ~keeper_name
                    ~trace_id
                    ~reads
                    ~history_atoms
                    ~wake_bytes:wake_line_bytes
                    ~readings
                    ~records_read
                    ~place:
                      { walks_at
                      ; declared_at = declared_at ~declared runtime_id
                      ; rest = Keeper_walk_rest.path_rest ~now runtime_id
                      }
                    runtime_id)
               order )
       in
       Ok
         { keeper = keeper_name
         ; trace_id
         ; checkpoint_messages = List.length history
         ; wake_line_bytes
         ; walk
         ; candidates
         })
;;

;;

let blocks_to_json blocks =
  `List
    (List.map
       (fun (id, bytes) ->
         `Assoc [ "block", `String (Prompt_block_id.to_string id); "bytes", `Int bytes ])
       blocks)
;;

let slot_to_json = function
  | System_prompt { bytes } -> `Assoc [ "slot", `String "system_prompt"; "bytes", `Int bytes ]
  | Tools { bytes } -> `Assoc [ "slot", `String "tools"; "bytes", `Int bytes ]
  | Preamble { bytes } -> `Assoc [ "slot", `String "preamble"; "bytes", `Int bytes ]
  | History { atoms; of_atoms; bytes } ->
    `Assoc
      [ "slot", `String "history"
      ; "atoms", `Int atoms
      ; "of_atoms", `Int of_atoms
      ; "bytes", `Int bytes
      ]
  | Wake_line { bytes } -> `Assoc [ "slot", `String "wake_line"; "bytes", `Int bytes ]
  | System_context { bytes; blocks } ->
    `Assoc
      [ "slot", `String "system_context"; "bytes", `Int bytes; "blocks", blocks_to_json blocks ]
;;

let carried_to_json (carried : carried) =
  `Assoc
    [ "first_atom", `Int carried.first_atom
    ; "kept_atoms", `Int carried.kept_atoms
    ; "transmitted_bytes", `Int carried.transmitted_bytes
    ; "preamble_bytes", Json_encode.option (fun n -> `Int n) carried.preamble_bytes
    ; "origin", Keeper_carried_front.origin_to_json carried.origin
    ; "counted_tokens", Json_encode.option (fun n -> `Int n) carried.counted_tokens
    ]
;;

let place_to_json (place : place) =
  `Assoc
    [ "walks_at", `Int place.walks_at
    ; "declared_at", Json_encode.option (fun n -> `Int n) place.declared_at
    ; ( "rest"
      , match place.rest with
        | Keeper_walk_rest.Path_serving -> `Assoc [ "kind", `String "serving" ]
        | Keeper_walk_rest.Path_resting { release_at; release_basis } ->
          `Assoc
            [ "kind", `String "resting"
            ; "release_at", `Float release_at
            ; "release_basis", `String (Keeper_walk_rest.release_basis_to_wire release_basis)
            ] )
    ]
;;

let candidate_to_json (candidate : candidate) =
  `Assoc
    [ "runtime_id", `String candidate.runtime_id
    ; ( "lane"
      , match candidate.lane with
        | Ok () -> `Assoc [ "agent_core", `Bool true ]
        | Error refusal ->
          `Assoc [ "not_applicable", `String (lane_refusal_to_string refusal) ] )
    ; ( "parts"
      , match candidate.parts with
        | Ok (parts : measured_parts) ->
          `Assoc
            [ "reserved_measured_on_turn", `Int parts.reserved_turn
            ; "reserved_bytes", `Int parts.reserved_bytes
            ; "instructions_bytes", `Int parts.instructions_bytes
            ; "schemas_bytes", `Int parts.schemas_bytes
            ; "pinned_measured_on_turn", `Int parts.pinned_turn
            ; "pinned_measured_on_runtime", `String parts.pinned_runtime_id
            ; "pinned_bytes", `Int parts.pinned_bytes
            ; "pinned_blocks", blocks_to_json parts.pinned_blocks
            ]
        | Error refusal -> `Assoc [ "error", `String (parts_refusal_to_string refusal) ] )
    ; "history_atoms", `Int candidate.history_atoms
    ; "carried", Json_encode.option carried_to_json candidate.carried
    ; ( "assembly"
      , Json_encode.option (fun slots -> `List (List.map slot_to_json slots)) candidate.assembly )
    ; "place", place_to_json candidate.place
    ]
;;

let walk_to_json (walk : walk) =
  `Assoc
    [ "lane_id", `String walk.lane_id
    ; "declared", `List (List.map (fun id -> `String id) walk.declared)
    ]
;;

let to_json forecast =
  `Assoc
    [ "schema", `String "masc.keeper.next-request-forecast.v7"
    ; "keeper", `String forecast.keeper
    ; "trace_id", `String forecast.trace_id
    ; "checkpoint_messages", `Int forecast.checkpoint_messages
    ; "wake_line_bytes", `Int forecast.wake_line_bytes
    ; ( "walk"
      , match forecast.walk with
        | Ok walk -> walk_to_json walk
        | Error refusal -> `Assoc [ "refusal", `String (walk_refusal_to_string refusal) ] )
    ; "candidates", `List (List.map candidate_to_json forecast.candidates)
    ]
;;
