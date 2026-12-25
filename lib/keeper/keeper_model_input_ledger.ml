(** Keeper_model_input_ledger — see the interface for the contract. *)

type working_state =
  { text : string
  ; read_end : int
  }

type carried_ends =
  | No_atom_carried
  | Carried_atoms of
      { front_digest : Agent_core_sha256.t
      ; end_digest : Agent_core_sha256.t
      }

type finished_turn =
  | Carried_whole
  | Left_as_markers

type request =
  { prefix_digest : string
  ; first_atom : int
  ; atom_count : int
  ; ends : carried_ends
  ; tail_bytes : int
  ; turn_context : bool
  ; turn_boundary : int option
  ; finished_turn : finished_turn
  ; demote_before : int
  ; working_state : working_state option
  }

type usage =
  { input_tokens : int
  ; cache_read_input_tokens : int option
  }

type block =
  { block_first_atom : int
  ; block_end_atom : int
  ; block_first_digest : Agent_core_sha256.t
  ; tokens : int option
  }

type turn_growth =
  { built_on : int option
        (** The count the current turn builds on, under this window: what
            its first request kept of the turn before it. That is the turn
            before's last count when the request carried it whole, and its
            first count when the request left its results as markers. [None]
            for the turn the window opened in. *)
  ; opened_at : int option
        (** The count of the current turn's first request under this window;
            [None] when it went uncounted or the window opened later in the
            turn. *)
  ; peak : int option
        (** The largest count among the current turn's requests; [None] once
            one of them went uncounted. *)
  ; largest : int option
        (** The largest [peak - built_on] of a turn that finished since the
            ledger started, under any of its windows. *)
  ; last_input : int option  (** The count of the last request. *)
  }

type t =
  { prefix_digest : string
  ; total_tokens : int option
  ; measured_end_atom : int option
  ; measured_demote_before : int option
  ; blocks : block list
  ; last : request
  ; last_usage : usage option
  ; growth : turn_growth
  }

type event =
  | Started
  | Appended of
      { new_atoms : int
      ; measured : bool
      }
  | Repeated
  | Front_moved of
      { evicted_atoms : int
      ; evicted_tokens : int option
      }
  | Front_cut_through_block of { evicted_atoms : int }
  | Front_widened
  | Prefix_changed
  | History_reset

type observation =
  { ledger : t
  ; event : event
  ; delta_tokens : int option
  ; tail_delta_bytes : int
  }

(* The carried range of a request as one block of unknown size, opened by the
   request's own front message. A request that carried no atom has no range
   and no block. *)
let base_blocks (request : request) =
  match request.ends with
  | No_atom_carried -> []
  | Carried_atoms { front_digest; end_digest = _ } ->
    [ { block_first_atom = request.first_atom
      ; block_end_atom = request.atom_count
      ; block_first_digest = front_digest
      ; tokens = None
      }
    ]
;;

(* A request that carries the turn context opens a turn, unless it ran under
   the turn boundary of the request before it. No turn ended between those
   two: a dispatch took up the open turn again and sent the context a second
   time. A boundary the dispatch could not name says nothing about the turn,
   so the request opens one. *)
let opens_turn_after (last : request) ~turn_context ~turn_boundary =
  turn_context
  &&
  match last.turn_boundary, turn_boundary with
  | Some before, Some now -> not (Int.equal before now)
  | Some _, None | None, (Some _ | None) -> true
;;

let opens_turn (t : t option) ~turn_context ~turn_boundary =
  match t with
  | None -> turn_context
  | Some t -> opens_turn_after t.last ~turn_context ~turn_boundary
;;

(* A window that opened at the request in hand: that request is the only one
   counted under it, and no turn has finished under it yet. [counted] is the
   provider's count for the request whether or not it is a sample. The turn
   has a first count under the window only when this request opens it. *)
let growth_from ~opens_turn (counted : usage option) =
  let input = Option.map (fun (u : usage) -> u.input_tokens) counted in
  { built_on = None
  ; opened_at = (if opens_turn then input else None)
  ; peak = input
  ; largest = None
  ; last_input = input
  }
;;

(* The turn the growth is in, from the count it builds on to its own largest
   request; unknown when either went uncounted. *)
let finished_growth (growth : turn_growth) =
  match growth.built_on, growth.peak with
  | Some built_on, Some peak -> Some (peak - built_on)
  | Some _, None | None, (Some _ | None) -> None
;;

(* What the next turn keeps of the turn in hand, as a count. A first request
   that carries the turn whole starts from its last request. One that leaves
   the turn's results as markers starts from where the turn itself started:
   what the turn added goes with its results. *)
let kept_of_turn (growth : turn_growth) = function
  | Carried_whole -> growth.last_input
  | Left_as_markers -> growth.opened_at
;;

let larger a b =
  match a, b with
  | Some a, Some b -> Some (Int.max a b)
  | (Some _ as known), None | None, (Some _ as known) -> known
  | None, None -> None
;;

(* The same window carries one more request. A request that opens the next
   turn builds on what it kept of the turn before it, and that turn's growth
   joins the largest. A turn with a request the provider did not count has no
   peak, so it adds nothing. *)
let grow (growth : turn_growth) ~opens_turn ~finished_turn (counted : usage option) =
  let input = Option.map (fun (u : usage) -> u.input_tokens) counted in
  if opens_turn
  then
    { built_on = kept_of_turn growth finished_turn
    ; opened_at = input
    ; peak = input
    ; largest = larger growth.largest (finished_growth growth)
    ; last_input = input
    }
  else
    { growth with
      peak =
        (match growth.peak, input with
         | Some peak, Some input -> Some (Int.max peak input)
         | Some _, None | None, (Some _ | None) -> None)
    ; last_input = input
    }
;;

(* A front that moved opens another window. Its counts start over with the
   request in hand: the last count before it was taken under the old window.
   How much one turn grows does not depend on where the window opens, so the
   largest growth stays. A move at a turn's first request adds the turn that
   ended under the old window to it. *)
let moved_growth (growth : turn_growth) ~opens_turn (counted : usage option) =
  let largest =
    if opens_turn then larger growth.largest (finished_growth growth) else growth.largest
  in
  { (growth_from ~opens_turn counted) with largest }
;;

let last_input_tokens t = t.growth.last_input

let next_turn_peak ~finished_turn t =
  match kept_of_turn t.growth finished_turn, larger t.growth.largest (finished_growth t.growth) with
  | Some kept, Some growth -> Some (kept + growth)
  | Some _, None | None, (Some _ | None) -> None
;;

(* A ledger that knows nothing but the request in hand. The whole carried
   range is one block of unknown size; the usage, when present, is the total
   the next difference will be taken against. *)
let start ?opens_turn (request : request) ~counted (usage : usage option) =
  let opens_turn = Option.value opens_turn ~default:request.turn_context in
  { prefix_digest = request.prefix_digest
  ; total_tokens = Option.map (fun (u : usage) -> u.input_tokens) usage
  ; measured_end_atom = Option.map (fun (_ : usage) -> request.atom_count) usage
  ; measured_demote_before = Option.map (fun (_ : usage) -> request.demote_before) usage
  ; blocks = base_blocks request
  ; last = request
  ; last_usage = counted
  ; growth = growth_from ~opens_turn counted
  }
;;

(* Remove every block below [first_atom]. The evicted tokens are known only
   when every removed block was measured. A front that falls inside a block
   is reported as [`Cut]: the part that left is unmeasured and so is the part
   that stayed, and nothing downstream can be attributed any more. *)
let trim_front blocks ~first_atom =
  let rec go acc evicted_tokens = function
    | [] -> `Trimmed (List.rev acc, evicted_tokens)
    | b :: rest when b.block_end_atom <= first_atom ->
      let evicted_tokens =
        match evicted_tokens, b.tokens with
        | Some sum, Some tokens -> Some (sum + tokens)
        | Some _, None | None, (Some _ | None) -> None
      in
      go acc evicted_tokens rest
    | b :: _ when b.block_first_atom < first_atom -> `Cut
    | b :: rest -> go (b :: acc) evicted_tokens rest
  in
  go [] (Some 0) blocks
;;

(* Assign [delta] to the blocks between [measured_end_atom] and the end of the
   carried range, merged into one, so a stretch of usage-less requests is
   measured as a single block when usage returns. *)
let assign_tail blocks ~from_atom ~delta =
  let before, after =
    List.partition (fun b -> b.block_end_atom <= from_atom) blocks
  in
  match after with
  | [] -> blocks
  | first :: rest ->
    let last = List.fold_left (fun _ b -> b) first rest in
    before
    @ [ { block_first_atom = first.block_first_atom
        ; block_end_atom = last.block_end_atom
        ; block_first_digest = first.block_first_digest
        ; tokens = Some delta
        }
      ]
;;

(* The demotion boundary moved between the sample the total describes and
   this one, so the atoms from [changed_from] on are carried in another form
   than they were measured in. Those blocks and the atoms appended since the
   sample become one block. The difference is exactly the appended atoms plus
   the change of the reformed ones, so adding back what the reformed blocks
   weighed leaves what they and the appended atoms weigh now. Unknown when a
   reformed block was never measured. *)
let merge_reformed blocks ~changed_from ~measured_end ~delta =
  let before, after = List.partition (fun b -> b.block_end_atom <= changed_from) blocks in
  match after with
  | [] -> blocks, false
  | first :: rest ->
    let last = List.fold_left (fun _ b -> b) first rest in
    (* Blocks past [measured_end] are the appended atoms [delta] measures. *)
    let reformed = List.filter (fun b -> b.block_first_atom < measured_end) after in
    let weighed =
      List.fold_left
        (fun sum b ->
           match sum, b.tokens with
           | Some total, Some tokens -> Some (total + tokens)
           | Some _, None | None, (Some _ | None) -> None)
        (Some 0)
        reformed
    in
    let tokens =
      match weighed with
      | Some old when old + delta >= 0 -> Some (old + delta)
      | Some _ | None -> None
    in
    ( before
      @ [ { block_first_atom = first.block_first_atom
          ; block_end_atom = last.block_end_atom
          ; block_first_digest = first.block_first_digest
          ; tokens
          }
        ]
    , Option.is_some tokens )
;;

(* Whether the history in hand still opens [atom] with the message the ledger
   recorded there. An index the history no longer has does not hold. *)
let position_holds ~digest_at ~atom recorded =
  match digest_at atom with
  | Some found -> Agent_core_sha256.equal found recorded
  | None -> false
;;

(* The atoms the ledger counted are the ones in this history only while the
   front and the last atom of the last request still open with the messages
   that request carried. A shorter history misses the last index; a purge
   before the front, or an unsaved attempt's atom replaced by another at the
   same index, changes a digest. Nothing here can prove the atoms between the
   two, so no rule keeps part of the blocks after either check fails. A
   request that carried no atom named no position, and nothing it counted
   can have moved. *)
let history_holds ~digest_at (last : request) =
  match last.ends with
  | No_atom_carried -> true
  | Carried_atoms { front_digest; end_digest } ->
    position_holds ~digest_at ~atom:last.first_atom front_digest
    && position_holds ~digest_at ~atom:(last.atom_count - 1) end_digest
;;

let observe_trimmed
      ~opens_turn
      (t : t)
      (request : request)
      ~counted
      (usage : usage option)
      ~evicted_atoms
      ~kept
      ~evicted_tokens
      ~(appended : block option)
  =
    let tail_delta_bytes = request.tail_bytes - t.last.tail_bytes in
    let new_atoms, blocks =
      match appended with
      | Some block -> block.block_end_atom - block.block_first_atom, kept @ [ block ]
      | None -> 0, kept
    in
    (* The previous total still describes the carried atoms only when the
       atoms that left it were measured. *)
    let previous_total =
      match t.total_tokens, evicted_tokens with
      | Some total, Some evicted -> Some (total - evicted)
      | Some _, None | None, (Some _ | None) -> None
    in
    let delta_tokens =
      match usage, previous_total with
      | Some u, Some total -> Some (u.input_tokens - total)
      | Some _, None | None, (Some _ | None) -> None
    in
    let reformed_from =
      match t.measured_demote_before with
      | Some before when before <> request.demote_before ->
        Some (min before request.demote_before)
      | Some _ | None -> None
    in
    (* A negative difference with no reformed atoms is reported but not
       written into a block. *)
    let blocks, measured =
      match delta_tokens, t.measured_end_atom, reformed_from with
      | Some delta, Some measured_end, Some changed_from ->
        merge_reformed blocks ~changed_from ~measured_end ~delta
      | Some delta, Some from_atom, None when new_atoms > 0 && delta >= 0 ->
        assign_tail blocks ~from_atom ~delta, true
      | Some _, Some _, None | Some _, None, (Some _ | None) | None, (Some _ | None), (Some _ | None)
        -> blocks, false
    in
    let total_tokens, measured_end_atom, measured_demote_before =
      match usage with
      | Some u -> Some u.input_tokens, Some request.atom_count, Some request.demote_before
      | None ->
        (match previous_total, t.measured_end_atom with
         | Some total, Some at -> Some total, Some at, t.measured_demote_before
         | Some _, None | None, (Some _ | None) -> None, None, None)
    in
    let ledger =
      { prefix_digest = t.prefix_digest
      ; total_tokens
      ; measured_end_atom
      ; measured_demote_before
      ; blocks
      ; last = request
      ; last_usage = counted
      ; growth =
          (let opens_turn =
             match opens_turn with
             | Some explicit -> explicit
             | None ->
               opens_turn_after t.last ~turn_context:request.turn_context
                 ~turn_boundary:request.turn_boundary
           in
           if evicted_atoms > 0
           then moved_growth t.growth ~opens_turn counted
           else grow t.growth ~opens_turn ~finished_turn:request.finished_turn counted)
      }
    in
    let event =
      if evicted_atoms > 0
      then Front_moved { evicted_atoms; evicted_tokens }
      else if new_atoms > 0
      then Appended { new_atoms; measured }
      else Repeated
    in
    { ledger; event; delta_tokens; tail_delta_bytes }
;;

(* The turn context's tokens belong to no atom, so a request that carried it
   is read like one without usage: its atoms wait for the next sample. Its
   count still says how large the request was, which the turn growth reads. *)
let sampled (request : request) (usage : usage option) =
  if request.turn_context then None else usage
;;

let restarted ?opens_turn ~previous_tail_bytes (request : request) (usage : usage option) event =
  { ledger = start ?opens_turn request ~counted:usage (sampled request usage)
  ; event
  ; delta_tokens = None
  ; tail_delta_bytes =
      (match previous_tail_bytes with
       | Some bytes -> request.tail_bytes - bytes
       | None -> 0)
  }
;;

let observe ?opens_turn ~digest_at (previous : t option) (request : request) (usage : usage option)
  : observation
  =
  let counted = usage in
  let usage = sampled request usage in
  let restart event =
    restarted
      ?opens_turn
      ~previous_tail_bytes:(Option.map (fun t -> t.last.tail_bytes) previous)
      request
      counted
      event
  in
  match previous with
  | None -> restart Started
  | Some t when request.prefix_digest <> t.prefix_digest -> restart Prefix_changed
  | Some t when not (history_holds ~digest_at t.last) -> restart History_reset
  | Some t when request.first_atom < t.last.first_atom -> restart Front_widened
  | Some t ->
    let evicted_atoms = request.first_atom - t.last.first_atom in
    (match trim_front t.blocks ~first_atom:request.first_atom with
     | `Cut -> restart (Front_cut_through_block { evicted_atoms })
     | `Trimmed (kept, evicted_tokens) ->
       (* Atoms carried for the first time. A front that moved past everything
          previously carried starts the new block at the front, not at the
          old end: the atoms in between were never on the wire. The block is
          named by the message that opens its first atom in this history; a
          history that has no atom there is not the one the request counted. *)
       let new_block_start = max t.last.atom_count request.first_atom in
       if request.atom_count <= new_block_start
       then
         observe_trimmed ~opens_turn t request ~counted usage ~evicted_atoms ~kept ~evicted_tokens
           ~appended:None
       else (
         match digest_at new_block_start with
         | None -> restart History_reset
         | Some block_first_digest ->
           observe_trimmed
             ~opens_turn
             t
             request
             ~counted
             usage
             ~evicted_atoms
             ~kept
             ~evicted_tokens
             ~appended:
               (Some
                  { block_first_atom = new_block_start
                  ; block_end_atom = request.atom_count
                  ; block_first_digest
                  ; tokens = None
                  })))
;;

let holds ~digest_at (t : t) = history_holds ~digest_at t.last

let known_tokens t =
  List.fold_left
    (fun sum b -> match b.tokens with Some n -> sum + n | None -> sum)
    0
    t.blocks
;;

let unmeasured_atoms t =
  List.fold_left
    (fun sum b ->
       match b.tokens with
       | Some _ -> sum
       | None -> sum + (b.block_end_atom - b.block_first_atom))
    0
    t.blocks
;;

let event_to_string = function
  | Started -> "started"
  | Appended { measured = true; _ } -> "appended_measured"
  | Appended { measured = false; _ } -> "appended_unmeasured"
  | Repeated -> "repeated"
  | Front_moved { evicted_tokens = Some _; _ } -> "front_moved_measured"
  | Front_moved { evicted_tokens = None; _ } -> "front_moved_unmeasured"
  | Front_cut_through_block _ -> "front_cut_through_block"
  | Front_widened -> "front_widened"
  | Prefix_changed -> "prefix_changed"
  | History_reset -> "history_reset"
;;

let int_opt = function
  | Some n -> `Int n
  | None -> `Null
;;

let to_json t =
  `Assoc
    [ "prefix_digest", `String t.prefix_digest
    ; "total_tokens", int_opt t.total_tokens
    ; "measured_end_atom", int_opt t.measured_end_atom
    ; "known_tokens", `Int (known_tokens t)
    ; "unmeasured_atoms", `Int (unmeasured_atoms t)
    ; "first_atom", `Int t.last.first_atom
    ; "atom_count", `Int t.last.atom_count
    ; "tail_bytes", `Int t.last.tail_bytes
    ; "turn_context", `Bool t.last.turn_context
    ; "turn_boundary", int_opt t.last.turn_boundary
    ; "demote_before", `Int t.last.demote_before
    ; "blocks", `Int (List.length t.blocks)
    ; ( "measured_blocks"
      , `Int (List.length (List.filter (fun b -> Option.is_some b.tokens) t.blocks)) )
    ; ( "cache_read_input_tokens"
      , int_opt (Option.bind t.last_usage (fun u -> u.cache_read_input_tokens)) )
    ; "last_input_tokens", int_opt t.growth.last_input
    ; "turn_opened_at", int_opt t.growth.opened_at
    ; "largest_turn_growth", int_opt (larger t.growth.largest (finished_growth t.growth))
    ]
;;

let observation_to_json o =
  `Assoc
    [ "event", `String (event_to_string o.event)
    ; "delta_tokens", int_opt o.delta_tokens
    ; "tail_delta_bytes", `Int o.tail_delta_bytes
    ; "ledger", to_json o.ledger
    ]
;;

let usage_of_counts ~input_tokens ~cache_read_input_tokens =
  if input_tokens > 0 then Some { input_tokens; cache_read_input_tokens } else None
;;

(* Length-prefixed parts, so a prompt that happens to end in a schema's text
   cannot digest like the prompt plus that schema. *)
let prefix_digest ~system_prompt ~tools =
  let part text = Printf.sprintf "%d:%s" (String.length text) text in
  let schemas =
    List.map
      (fun tool ->
         let json = Agent_core.Tool.schema_to_json tool in
         part (Schema_observation.encode
                 ~site:Prefix_digest_encode ~schema:tool.Agent_core.Tool.schema
                 (fun () -> Yojson.Safe.to_string json)))
      tools
  in
  Agent_core_sha256.(digest_string (String.concat "" (part system_prompt :: schemas)) |> to_hex)
;;

(* A ledger at rest names its positions by message number (RFC
   keeper-checkpoint-cost-follows-what-a-turn-touches §4 S3c2a). A position
   is an atom index only on the list it was counted on, and the next request
   may compose from another list: a longer history, or a tail whose first
   message is another one. The representation is [t]'s; only the table holds
   one, and only these two functions cross between the two readings. Counts
   (tokens, evicted and unmeasured atoms) do not depend on the list and stay
   as they are. *)
type stored = t

module Window = Runtime_model_input_tail_window

let all_some values =
  List.fold_right
    (fun value acc ->
       match value, acc with
       | Some value, Some rest -> Some (value :: rest)
       | None, (Some _ | None) | Some _, None -> None)
    values
    (Some [])
;;

(* Rewrites every position of [t] with [identity], [lower_bound] or
   [boundary]. Each field is named, so a position added to [request], [block]
   or [t] has to say which reading it takes. [boundary] answers [Some None]
   for a turn boundary that names none on the target, and [None] when the
   ledger cannot be rewritten. *)
let map_positions ~identity ~lower_bound ~boundary (t : t) =
  let ( let* ) = Option.bind in
  let request (r : request) =
    let* first_atom = identity r.first_atom in
    let* atom_count = identity r.atom_count in
    let* demote_before = lower_bound r.demote_before in
    let* turn_boundary =
      match r.turn_boundary with
      | None -> Some None
      | Some position -> boundary position
    in
    let* working_state =
      match r.working_state with
      | None -> Some None
      | Some { text; read_end } ->
        let* read_end = identity read_end in
        Some (Some { text; read_end })
    in
    Some
      { prefix_digest = r.prefix_digest
      ; first_atom
      ; atom_count
      ; ends = r.ends
      ; tail_bytes = r.tail_bytes
      ; turn_context = r.turn_context
      ; turn_boundary
      ; finished_turn = r.finished_turn
      ; demote_before
      ; working_state
      }
  in
  let block (b : block) =
    let* block_first_atom = identity b.block_first_atom in
    let* block_end_atom = identity b.block_end_atom in
    Some
      { block_first_atom
      ; block_end_atom
      ; block_first_digest = b.block_first_digest
      ; tokens = b.tokens
      }
  in
  let optional reading = function
    | None -> Some None
    | Some position -> Option.map Option.some (reading position)
  in
  let* last = request t.last in
  let* blocks = all_some (List.map block t.blocks) in
  let* measured_end_atom = optional identity t.measured_end_atom in
  let* measured_demote_before = optional lower_bound t.measured_demote_before in
  Some
    { prefix_digest = t.prefix_digest
    ; total_tokens = t.total_tokens
    ; measured_end_atom
    ; measured_demote_before
    ; blocks
    ; last
    ; last_usage = t.last_usage
    ; growth = t.growth
    }
;;

(* Every position of a ledger counted on the list [openings] reads is one of
   its atoms or its end, so each has a message number; [None] only for a
   position outside that list. A demotion boundary is the exception: the
   refused request's atom count can stand past the list a later request of
   the same attempt composed from, and a boundary past the end demotes every
   atom the list has, which the end's number says. *)
let to_stored ~openings (t : t) : stored option =
  let number = Window.message_of_position openings in
  let atom_count = Window.openings_atom_count openings in
  map_positions
    ~identity:number
    ~lower_bound:(fun atom -> number (Int.min atom atom_count))
    ~boundary:(fun atom -> Option.map Option.some (number atom))
    t
;;

(* A stored ledger on the list in hand. A position that names an atom (the
   front, the blocks, the measured end, the working state's read end) has to
   lie on the list, or the ledger is not about this list. A demotion boundary
   below the list's first message demotes every atom the list holds that it
   demoted before, which is the list's first position. A turn boundary off
   the list names no boundary of it, which is what [None] says. *)
let in_list ~openings (stored : stored) : t option =
  let position message = Window.position_of_message openings message in
  map_positions
    ~identity:(fun message ->
      match position message with
      | Window.Position atom -> Some atom
      | Window.Before_list | Window.Past_list -> None)
    ~lower_bound:(fun message ->
      match position message with
      | Window.Position atom -> Some atom
      | Window.Before_list -> Some 0
      | Window.Past_list -> None)
    ~boundary:(fun message ->
      match position message with
      | Window.Position atom -> Some (Some atom)
      | Window.Before_list | Window.Past_list -> Some None)
    stored
;;

(* The first message a stored ledger names an atom by. A list that starts
   past it does not hold the ledger; a list that starts earlier may. A
   demotion boundary and a turn boundary name no atom of the ledger's own,
   and [in_list] reads them on any list. *)
let first_named_message (stored : stored) =
  let first = ref stored.last.first_atom in
  let (_ : stored option) =
    map_positions
      ~identity:(fun message ->
        first := Int.min !first message;
        Some message)
      ~lower_bound:Option.some
      ~boundary:(fun message -> Some (Some message))
      stored
  in
  !first
;;

(* [observe] over a stored ledger, on the list the request was composed from.
   A stored ledger that names a position off that list restarts as a history
   that no longer holds it would. *)
let observe_on_list ?opens_turn ~openings (previous : stored option) (request : request) usage =
  let digest_at = Window.opening_digest openings in
  match previous with
  | None -> observe ?opens_turn ~digest_at None request usage
  | Some stored ->
    (match in_list ~openings stored with
     | Some t -> observe ?opens_turn ~digest_at (Some t) request usage
     | None ->
       restarted
         ?opens_turn
         ~previous_tail_bytes:(Some stored.last.tail_bytes)
         request
         usage
         History_reset)
;;

module Table = struct
  (* One ledger per history: the session names the checkpoint the atoms
     are positions in, so a recovery worker's turn on the same keeper and
     runtime, or a new session, never reads or writes another's front. The
     ledgers of one history stand next to each other. *)
  module Key = struct
    type t =
      { keeper_name : string
      ; session_id : string
      ; runtime_id : string
      }

    let compare left right =
      match String.compare left.keeper_name right.keeper_name with
      | 0 ->
        (match String.compare left.session_id right.session_id with
         | 0 -> String.compare left.runtime_id right.runtime_id
         | order -> order)
      | order -> order
    ;;
  end

  module M = Map.Make (Key)

  let max_entries = 512

  type entry =
    { ledger : stored
    ; last_accessed : int
    }

  type state =
    { mutable ledgers : entry M.t
    ; mutable clock : int
    ; mutex : Eio.Mutex.t
    }

  let global = { ledgers = M.empty; clock = 0; mutex = Eio.Mutex.create () }

  let evict_if_full ~incoming_key ledgers =
    if (not (M.mem incoming_key ledgers)) && M.cardinal ledgers >= max_entries
    then (
      match
        M.fold
          (fun k (e : entry) acc ->
             match acc with
             | None -> Some (k, e.last_accessed)
             | Some (_, min_seq) when e.last_accessed < min_seq ->
               Some (k, e.last_accessed)
             | Some _ -> acc)
          ledgers
          None
      with
      | Some (oldest_key, _) -> M.remove oldest_key ledgers
      | None -> ledgers)
    else ledgers
  ;;

  let observe_internal ~opens_turn ~keeper_name ~runtime_id ~session_id ~openings ~request ~usage =
    let key = { Key.keeper_name; session_id; runtime_id } in
    let rec commit_loop () =
      let prev =
        Eio.Mutex.use_ro global.mutex (fun () ->
          Option.map (fun (e : entry) -> e.ledger) (M.find_opt key global.ledgers))
      in
      (* Hash and convert outside [global.mutex] so an exception cannot
         poison the process-wide mutex under [~protect:true]. *)
      let observation = observe_on_list ?opens_turn ~openings prev request usage in
      let stored = to_stored ~openings observation.ledger in
      let committed =
        Eio.Mutex.use_rw ~protect:true global.mutex (fun () ->
          let current =
            Option.map (fun (e : entry) -> e.ledger) (M.find_opt key global.ledgers)
          in
          let unchanged =
            match prev, current with
            | None, None -> true
            | Some p, Some c -> p == c
            | None, Some _ | Some _, None -> false
          in
          if not unchanged
          then false
          else (
            global.clock <- global.clock + 1;
            (match stored with
             | Some ledger ->
               let ledgers = evict_if_full ~incoming_key:key global.ledgers in
               global.ledgers <- M.add key { ledger; last_accessed = global.clock } ledgers
             | None -> global.ledgers <- M.remove key global.ledgers);
            true))
      in
      if committed
      then (
        (match stored with
         | Some (_ : stored) -> ()
         | None ->
           Log.Keeper.warn
             ~keeper_name
             "model input ledger not kept runtime=%s: a position it names is not one of \
              the list its request was composed from ledger=%s"
             runtime_id
             (Yojson.Safe.to_string (to_json observation.ledger)));
        observation)
      else commit_loop ()
    in
    commit_loop ()
  ;;

  let observe ~keeper_name ~runtime_id ~session_id ~openings ~request ~usage =
    observe_internal ~opens_turn:None ~keeper_name ~runtime_id ~session_id ~openings ~request ~usage
  ;;

  let observe_with_opens_turn
        ~opens_turn
        ~keeper_name
        ~runtime_id
        ~session_id
        ~openings
        ~request
        ~usage
    =
    observe_internal
      ~opens_turn:(Some opens_turn)
      ~keeper_name
      ~runtime_id
      ~session_id
      ~openings
      ~request
      ~usage
  ;;

  let find_stored ~keeper_name ~runtime_id ~session_id =
    Eio.Mutex.use_ro global.mutex (fun () ->
      Option.map
        (fun (e : entry) -> e.ledger)
        (M.find_opt { Key.keeper_name; session_id; runtime_id } global.ledgers))
  ;;

  let names_from ~keeper_name ~session_id =
    let ledgers = Eio.Mutex.use_ro global.mutex (fun () -> global.ledgers) in
    M.to_seq_from { Key.keeper_name; session_id; runtime_id = "" } ledgers
    |> Seq.take_while (fun ((key : Key.t), (_ : entry)) ->
      String.equal key.keeper_name keeper_name && String.equal key.session_id session_id)
    |> Seq.fold_left
         (fun first ((_ : Key.t), (entry : entry)) ->
            let named = first_named_message entry.ledger in
            Some (Option.fold ~none:named ~some:(Int.min named) first))
         None
  ;;

  type on_list =
    | On_list of t
    | Names_before_list
    | Not_on_list

  let lookup_on ~keeper_name ~runtime_id ~session_id ~openings =
    match find_stored ~keeper_name ~runtime_id ~session_id with
    | None -> Not_on_list
    | Some stored ->
      (match in_list ~openings stored with
       | Some t -> On_list t
       | None ->
         if first_named_message stored < Window.openings_first_message openings
         then Names_before_list
         else Not_on_list)
  ;;

  let lookup ~keeper_name ~runtime_id ~session_id ~openings =
    match lookup_on ~keeper_name ~runtime_id ~session_id ~openings with
    | On_list t -> Some t
    | Names_before_list | Not_on_list -> None
  ;;

  type in_history =
    | Holds of t
    | Dropped_stale
    | Absent

  (* The conversion and the digests run outside the lock; the removal
     happens only if the ledger that failed is still the pair's, so a ledger
     another observation wrote in between is not the one dropped. *)
  let lookup_in_history ~keeper_name ~runtime_id ~session_id ~openings =
    match find_stored ~keeper_name ~runtime_id ~session_id with
    | None -> Absent
    | Some stored ->
      (match in_list ~openings stored with
       | Some t when holds ~digest_at:(Window.opening_digest openings) t -> Holds t
       | Some (_ : t) | None ->
         let key = { Key.keeper_name; session_id; runtime_id } in
         Eio.Mutex.use_rw ~protect:true global.mutex (fun () ->
           match M.find_opt key global.ledgers with
           | Some current when current.ledger == stored ->
             global.ledgers <- M.remove key global.ledgers
           | Some _ | None -> ());
         Dropped_stale)
  ;;

  module For_testing = struct
    let reset () =
      Eio.Mutex.use_rw ~protect:true global.mutex (fun () ->
        global.ledgers <- M.empty;
        global.clock <- 0)
    ;;
  end
end
