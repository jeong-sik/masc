module Provider_admission = Llm_provider.Provider_admission

type kind =
  | Http
  | Cli

type seats =
  | Seats_of of Provider_admission.seat_source
  | Refused_before_seat

type ('value, 'failure, 'stop) visit_end =
  | Answer of 'value
  | Advance of 'failure
  | Stop of 'stop

type ('slot, 'failure) passed =
  | Held of
      { slot : 'slot
      ; until : float
      }
  | Seats_full of 'slot
  | Failed of
      { slot : 'slot
      ; failure : 'failure
      }

type standing =
  | Every_slot_resting
  | Not_every_slot_resting

type ('slot, 'value, 'failure, 'stop) walk_result =
  | Answered of
      { slot : 'slot
      ; value : 'value
      ; passed : ('slot, 'failure) passed list
      }
  | Exhausted of
      { passed : ('slot, 'failure) passed list
      ; standing : standing
      }
  | Stopped of
      { slot : 'slot
      ; stop : 'stop
      ; passed : ('slot, 'failure) passed list
      }

(* A slot with its place in the list given, which tells two slots apart
   whatever the lane's slot values are. *)
type 'slot placed =
  { place : int
  ; slot : 'slot
  }

let same_place a b = Int.equal a.place b.place

(* The slots with seats ahead of the first slot refused before its seat,
   in order. *)
type 'slot front =
  | Reaches_refused of
      { seated : ('slot placed * Provider_admission.seat_source) list
      ; refused : 'slot placed
      }
  | Every_one_seated of ('slot placed * Provider_admission.seat_source) list

let front ~seats slots =
  let rec scan seated = function
    | [] -> Every_one_seated (List.rev seated)
    | placed :: more ->
      (match seats placed.slot with
       | Seats_of source -> scan ((placed, source) :: seated) more
       | Refused_before_seat -> Reaches_refused { seated = List.rev seated; refused = placed })
  in
  scan [] slots
;;

let[@tail_mod_cons] rec ahead_of called = function
  | [] -> []
  | (placed, (_ : Provider_admission.seat_source)) :: more ->
    if same_place placed called then [] else placed :: ahead_of called more
;;

(* The slot this step calls, the slots passed ahead of it as full, and the
   seat it holds. *)
type 'slot choice =
  { called : 'slot placed
  ; full : 'slot placed list
  ; seat : Provider_admission.seat option
  }

let choose ~seats first rest =
  match seats first.slot with
  | Refused_before_seat -> { called = first; full = []; seat = None }
  | Seats_of first_source ->
    (match front ~seats rest with
     | Reaches_refused { seated; refused } ->
       let seated = (first, first_source) :: seated in
       (match Provider_admission.try_first_seat seated with
        | Some (called, seat) -> { called; full = ahead_of called seated; seat = Some seat }
        (* The refused slot sends nothing, so it is visited now. It passes
           no busy slot ahead of it: they were asked nothing, stay in the
           walk, and a later step waits for their seats. *)
        | None -> { called = refused; full = []; seat = None })
     | Every_one_seated more ->
       let called, seat = Provider_admission.take_first_seat (first, first_source) more in
       { called; full = ahead_of called ((first, first_source) :: more); seat = Some seat })
;;

(* Both the split and the search for a seat preserve declaration order.
   Consume the two ordered subsequences once, by position. In particular,
   when a refusal is visited before any seat opens, [full] is empty and
   every earlier busy slot survives. Reuse the suffix after the last pass. *)
let after_failure remaining choice held =
  let[@tail_mod_cons] rec remove full held = function
    | [] -> []
    | placed :: rest as slots ->
      match full, held with
      | [], [] when placed.place > choice.called.place -> slots
      | first :: more, _ when same_place placed first -> remove more held rest
      | _, (first, _) :: more when same_place placed first -> remove full more rest
      | _ when same_place placed choice.called -> remove full held rest
      | _ -> placed :: remove full held rest
  in
  remove choice.full held remaining
;;

(* A full slot was not asked anything. Its account was busy, which says
   nothing about the request, so it counts as a held slot does. *)
let standing ~rests passed =
  let rests_on_standing = function
    | Held { slot = _; until = _ } | Seats_full _ -> true
    | Failed { slot = _; failure } -> rests failure
  in
  if Runtime_standing_laws.Exact.all_resting rests_on_standing passed
  then Every_slot_resting
  else Not_every_slot_resting
;;

(* [before] runs while the called slot's seat is held, so a raise there
   returns the seat as a raise in the visit does. *)
let visit_called ~visit ~on_advance ~last_failure ~before choice =
  let run () =
    before ();
    match last_failure with
    | None -> Ok (visit choice.called.slot choice.seat)
    | Some failed ->
      Result.map
        (fun () -> visit choice.called.slot choice.seat)
        (on_advance ~failed ~next:choice.called.slot)
  in
  match choice.seat with
  | None -> run ()
  | Some seat -> Fun.protect ~finally:(fun () -> Provider_admission.release_seat seat) run
;;

let walk
      ~now
      ~quota_scope_of
      ~candidate_backpressure_of
      ~seats
      ~visit
      ~on_advance
      ~on_pass
      ~rests
      slots
  =
  (* [passed] is kept newest first. [on_pass] hears each entry in the order
     of [passed]: a held or failed slot through [pass], the full slots of a
     step just before its visit. *)
  let pass passed entry =
    on_pass entry;
    entry :: passed
  in
  let rec step ~remaining ~last_failure ~passed =
    let { Runtime_candidate_standing.ready; resting; held } =
      Runtime_candidate_standing.split_exact
        ~now:(now ())
        ~quota_scope_of:(fun placed -> quota_scope_of placed.slot)
        ~candidate_backpressure_of:(fun placed -> candidate_backpressure_of placed.slot)
        remaining
    in
    let passed =
      List.fold_left
        (fun passed (placed, until) -> pass passed (Held { slot = placed.slot; until }))
        passed
        held
    in
    (* A resting slot is chosen from only when no slot that is not resting
       remains. Its account may refuse every request at once, which keeps
       its seat free, so choosing by free seat alone would call it ahead of
       a busy slot nothing rests. *)
    match ready, resting with
    | [], [] -> Exhausted { passed = List.rev passed; standing = standing ~rests passed }
    | first :: rest, (_ : _ placed list) | [], first :: rest ->
      let choice = choose ~seats first rest in
      let full = List.map (fun placed -> Seats_full placed.slot) choice.full in
      let passed = List.rev_append full passed in
      let slot = choice.called.slot in
      (match
         visit_called
           ~visit
           ~on_advance
           ~last_failure
           ~before:(fun () -> List.iter on_pass full)
           choice
       with
       | Error stop | Ok (Stop stop) -> Stopped { slot; stop; passed = List.rev passed }
       | Ok (Answer value) -> Answered { slot; value; passed = List.rev passed }
       | Ok (Advance failure) ->
         let passed = pass passed (Failed { slot; failure }) in
         let remaining = after_failure remaining choice held in
         step ~remaining ~last_failure:(Some failure) ~passed)
  in
  step
    ~remaining:(List.mapi (fun place slot -> { place; slot }) slots)
    ~last_failure:None
    ~passed:[]
;;
