module Objects = Agent_core.Checkpoint_objects

module Laws = Keeper_turn_log_laws

let width (turn : Objects.turn) = turn.messages

(* [Objects.message_count] is the one definition of how many messages a head
   holds. The open ones are the only part a mark leaves out. *)
let closed_messages (history : Objects.history) =
  Objects.message_count history - List.length history.open_messages
;;

type covered =
  { first : int
  ; last : int
  ; turns : Objects.turn list
  ; before : (Objects.digest * Objects.chain option) option
  }

let of_head (history : Objects.history) =
  (* The decoded head has already passed the cumulative bound in
     Checkpoint_objects.history_of_json. Prepending does not move its end. *)
  let last = closed_messages history in
  match history.segment with
  | Some segment ->
    { first = segment.segment_messages
    ; last
    ; turns = history.turns
    ; before = Some (segment.segment, Some segment.segment_chain)
    }
  | None -> { first = 0; last; turns = history.turns; before = None }
;;

let first covered = covered.first

type 'error segment_error =
  | Nothing_before
  | Not_read of 'error
  | Segment_chain_mismatch
  | Invalid_segment_count
  | Does_not_fit of
      { first : int
      ; segment_messages : int
      ; has_previous : bool
      }

(* The head pins the terminal chain of its last segment. Older links
   name a predecessor by digest only. *)
let ends_at turns = function
  | None -> true
  | Some (chain : Objects.chain) ->
    (match List.rev turns with
     | (last : Objects.turn) :: _ -> String.equal (last.chain :> string) (chain :> string)
     | [] -> false)
;;

let with_segment_before ~load covered =
  match covered.before with
  | None -> Error Nothing_before
  | Some (name, chain) ->
    (match load name with
     | Error error -> Error (Not_read error)
     | Ok (segment : Objects.segment) ->
       (* The segment decoder checks individual counts. Their sum must
          also fit before subtracting it from the covered prefix. *)
       let has_previous = Option.is_some segment.previous in
       match Laws.count width Int.max_int 0 segment.segment_turns with
       | None -> Error Invalid_segment_count
       | Some segment_messages ->
         (match Laws.predecessor covered.first segment_messages has_previous with
          | None -> Error (Does_not_fit { first = covered.first; segment_messages; has_previous })
          | Some _ when not (ends_at segment.segment_turns chain) -> Error Segment_chain_mismatch
          | Some first ->
            Ok
              { first
              ; last = covered.last
              ; turns = segment.segment_turns @ covered.turns
              ; before = Option.map (fun digest -> digest, None) segment.previous
              }))
;;

type range_error =
  | Starts_before_covered of
      { from : int
      ; first : int
      }
  | Ends_after_covered of
      { through : int
      ; last : int
      }
  | Backwards of
      { from : int
      ; through : int
      }

let slices covered ~from ~through =
  let last = covered.last in
  if from > through
  then Error (Backwards { from; through })
  else if from < covered.first
  then Error (Starts_before_covered { from; first = covered.first })
  else if through > last
  then Error (Ends_after_covered { through; last })
  else (
    let piece (turn : Objects.turn) skip take : Keeper_turn_log.slice =
      { bundle = turn.bundle; skip; take }
    in
    Ok (Laws.slices width piece covered.turns (from - covered.first) (through - covered.first)))
;;
