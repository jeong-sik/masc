(* The extracted runtime standing laws answer as the dispatcher's own cell
   and class functions do (RFC quotas-says-who-works-what-is-usable-and-when-
   limits-free, D4, L1). Every sequence of up to three observations over a
   few times is folded by both, and the two cells and the classes they give
   at many read times are compared.

   The times are Unix-scale and every Retry-After here is a multiple of half
   a second, so [noted_at +. retry_after] is exact. The dispatcher drops a
   rate limit when [now -. noted_at >= retry_after] and the laws when [now]
   reaches the sum; with a sum that rounds, the two differ at that one
   instant, and this test does not compare it.

   [Runtime_candidate_backpressure_state] and the extracted transitions
   describe the latest observation. A materialized candidate also keeps
   overlapping provider waits. The projection test below compares the
   evidence it actually publishes with the extracted classification. *)
open Alcotest

module L = Runtime_standing_laws
module S = Runtime_candidate_backpressure_state
module Standing = Runtime_candidate_standing

let lt a b = Float.compare a b < 0

let base = 1_700_000_000.0

let since_base t = Printf.sprintf "%.1f" (t -. base)

type observation =
  | Rate of { at : float; retry_after : float option }
  | Failed of { at : float; failure : S.attempt_failure; keeper : string }
  | Answered of { started_at : float option; at : float }
  | Read of float

let observation_to_string = function
  | Rate { at; retry_after } ->
    Printf.sprintf "rate@%s(retry %s)" (since_base at)
      (Option.fold ~none:"none" ~some:(Printf.sprintf "%g") retry_after)
  | Failed { at; failure; keeper } ->
    Printf.sprintf "failed@%s(%s by %s)" (since_base at) (S.attempt_failure_to_wire_name failure) keeper
  | Answered { started_at; at } ->
    Printf.sprintf "answered@%s(started %s)" (since_base at)
      (Option.fold ~none:"?" ~some:since_base started_at)
  | Read now -> Printf.sprintf "read@%s" (since_base now)

let sequence_to_string os = String.concat "; " (List.map observation_to_string os)

let law_failure : S.attempt_failure -> L.attempt_failure = function
  | S.Server_error -> L.Server_error
  | S.Provider_capacity -> L.Provider_capacity
  | S.Network_transient -> L.Network_transient
  | S.Provider_timeout -> L.Provider_timeout

let same_failure (s : S.attempt_failure) (l : L.attempt_failure) =
  match s, l with
  | S.Server_error, L.Server_error
  | S.Provider_capacity, L.Provider_capacity
  | S.Network_transient, L.Network_transient
  | S.Provider_timeout, L.Provider_timeout -> true
  | S.Server_error, (L.Provider_capacity | L.Network_transient | L.Provider_timeout)
  | S.Provider_capacity, (L.Server_error | L.Network_transient | L.Provider_timeout)
  | S.Network_transient, (L.Server_error | L.Provider_capacity | L.Provider_timeout)
  | S.Provider_timeout, (L.Server_error | L.Provider_capacity | L.Network_transient) -> false

let same_demotion (s : Standing.demotion) (l : L.demotion) =
  match s, l with
  | Standing.Not_demoted, L.Not_demoted
  | Standing.Failed_without_rest, L.Failed_without_rest
  | Standing.Told_to_rest, L.Told_to_rest -> true
  | Standing.Not_demoted, (L.Failed_without_rest | L.Told_to_rest)
  | Standing.Failed_without_rest, (L.Not_demoted | L.Told_to_rest)
  | Standing.Told_to_rest, (L.Not_demoted | L.Failed_without_rest) -> false

let demotion_to_string : L.demotion -> string = function
  | L.Not_demoted -> "not_demoted"
  | L.Failed_without_rest -> "failed_without_rest"
  | L.Told_to_rest -> "told_to_rest"

(* The end the laws hold for a 429: the noted time plus the wait the
   dispatcher's cell keeps, which is the hint after
   [usable_retry_after]. A caller of the laws converts the hint the same
   way. *)
let retry_ends ~at retry_after =
  Option.map (( +. ) at) (Keeper_runtime_failure_route.usable_retry_after retry_after)

let ocaml_apply cell = function
  | Rate { at; retry_after } -> S.note_rate_limit ~noted_at:at ~retry_after cell
  | Failed { at; failure; keeper } ->
    S.note_failed_attempt ~noted_at:at ~failure
      ~recorded_by:(S.keeper_recorder ~keeper_name:keeper) cell
  | Answered { started_at = Some started_at; at = _ } ->
    S.clear_before_answered_attempt ~started_at cell
  | Answered { started_at = None; at = _ } -> cell
  | Read now -> S.observe ~now cell

let laws_apply cell = function
  | Rate { at; retry_after } -> L.note_rate_limit lt at (retry_ends ~at retry_after) cell
  | Failed { at; failure; keeper } ->
    L.note_failed_attempt lt at (law_failure failure) keeper cell
  | Answered { started_at; at } -> L.note_answered lt started_at at cell
  | Read now -> L.observe lt now cell

let same_cell (o : S.candidate_backpressure) (l : (float, string) L.cell) =
  let rate =
    match o.rate_limit, l.c_rate with
    | None, None -> true
    | Some (S.Unknown_scope_rate_limit { noted_at; retry_after }), Some r ->
      Float.equal noted_at r.rl_noted_at
      && Option.equal Float.equal (retry_ends ~at:noted_at retry_after) r.rl_retry_ends
    | Some _, None | None, Some _ -> false
  in
  let failed =
    match o.failed_attempt, l.c_failed with
    | None, None -> true
    | Some (S.Failed_attempt { noted_at; failure; recorded_by }), Some f ->
      Float.equal noted_at f.fa_noted_at
      && same_failure failure f.fa_failure
      && String.equal (S.recorder_keeper_name recorded_by) f.fa_recorded_by
    | Some _, None | None, Some _ -> false
  in
  rate && failed

(* The path rest a Keeper walk uses has this shape: the usable Retry-After,
   at least one second, or the floor. *)
let floor_sec = 3.0

let rest_sec ~retry_after =
  match retry_after with
  | Some seconds -> Float.max seconds 1.0
  | None -> floor_sec

let rate_rest_end (r : float L.rate_limit) =
  r.rl_noted_at
  +. rest_sec ~retry_after:(Option.map (fun ends -> ends -. r.rl_noted_at) r.rl_retry_ends)

(* The dispatcher reads a scope's rest as [Runtime_quota_window.is_exhausted],
   true while [now] is before its end. *)
let ocaml_class ~now ~walk ~scope_until cell =
  let observed = S.observe ~now cell in
  let observed = if S.is_empty observed then None else Some observed in
  let quota_exhausted =
    Option.fold ~none:false ~some:(fun until -> lt now until) scope_until
  in
  Standing.demotion_of_backpressure ~now ~walk ~rest_sec ~quota_exhausted observed

let laws_class ~now ~walk ~scope_until cell =
  let scope =
    Option.map
      (fun until -> { L.sr_until = until; sr_by = L.By_provider; sr_cause = L.Scope_window })
      scope_until
  in
  L.demotion_at lt String.equal rate_rest_end now walk scope cell

let times = List.map (( +. ) base) [ 0.0; 1.0; 2.0 ]

(* A scope rest that ends inside the read times, so reads before, at and
   after its end are compared. *)
let scope_untils = [ None; Some (base +. 2.5) ]

(* Usable hints, then hints [usable_retry_after] turns into no hint (zero,
   negative, NaN) or caps at a day. *)
let retry_afters = [ None; Some 0.5; Some 2.0; Some 0.0; Some (-1.0); Some Float.nan; Some 1e6 ]

let alphabet =
  List.concat_map (fun at ->
    List.map (fun retry_after -> Rate { at; retry_after }) retry_afters
    @ List.concat_map (fun failure ->
        List.map (fun keeper -> Failed { at; failure; keeper }) [ "a"; "b" ])
        [ S.Server_error; S.Provider_capacity; S.Network_transient; S.Provider_timeout ]
    @ List.map (fun started_at -> Answered { started_at; at })
        (None :: List.map Option.some times)
    @ [ Read at ])
    times

let rec sequences n =
  if n = 0 then [ [] ]
  else
    let shorter = sequences (n - 1) in
    [] :: List.concat_map (fun o -> List.map (fun rest -> o :: rest) shorter) alphabet
    |> List.sort_uniq compare

let read_times = List.init 13 (fun i -> base +. (float_of_int i /. 2.0))

let walks =
  [ "every mark demotes", Standing.Every_mark_demotes, L.Every_mark_demotes
  ; "fresh walk by a", Standing.Fresh_walk_by (S.keeper_recorder ~keeper_name:"a"),
    L.Fresh_walk_by "a"
  ; "fresh walk by b", Standing.Fresh_walk_by (S.keeper_recorder ~keeper_name:"b"),
    L.Fresh_walk_by "b"
  ]

let test_enumerations () =
  check int "4 attempt failures" 4 (List.length L.all_attempt_failures);
  check int "8 causes" 8 (List.length L.all_causes);
  check int "5 states" 5 (List.length L.all_states);
  check int "3 classes" 3 (List.length L.all_demotions);
  check int "2 until owners" 2 (List.length L.all_until_bys)

let test_cells_and_classes_agree () =
  let compared = ref 0 in
  List.iter (fun os ->
    let ocaml_cell = List.fold_left ocaml_apply S.empty os in
    let laws_cell = List.fold_left laws_apply L.empty_cell os in
    if not (same_cell ocaml_cell laws_cell) then
      failf "cells differ after [%s]" (sequence_to_string os);
    List.iter (fun now ->
      List.iter (fun (walk_name, ocaml_walk, laws_walk) ->
        List.iter (fun scope_until ->
          incr compared;
          let ocaml = ocaml_class ~now ~walk:ocaml_walk ~scope_until ocaml_cell in
          let laws = laws_class ~now ~walk:laws_walk ~scope_until laws_cell in
          if not (same_demotion ocaml laws) then
            failf "classes differ after [%s] at %s, %s, scope rest %s: laws say %s"
              (sequence_to_string os) (since_base now) walk_name
              (Option.fold ~none:"none" ~some:(fun until -> "until " ^ since_base until) scope_until)
              (demotion_to_string laws))
          scope_untils)
        walks)
      read_times)
    (sequences 3);
  check bool "the comparison ran" true (!compared > 10_000_000)

let test_overlapping_wait_classification () =
  let module B = Runtime_candidate_backpressure in
  let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "fixture") in
  let note at retry_after = B.note_rate_limit_at ~candidate ~noted_at:at ~retry_after in
  note 10. (Some 300.);
  note 11. (Some 2.);
  (* Classify each still-binding refusal with the extracted cell transition.
     The dispatcher and standing must both see the older wait at t=14. *)
  let held = laws_apply L.empty_cell (Rate { at = 10.; retry_after = Some 300. }) in
  List.iter (fun now ->
    let evidence, _ = B.standing_evidence ~now ~candidate in
    let expected = L.observe lt now held in
    check bool "projected provider evidence" true (same_cell evidence expected);
    List.iter (fun (name, walk, laws_walk) ->
      let actual = Standing.demotion_of_backpressure ~now ~walk ~rest_sec
          ~quota_exhausted:false (B.candidate_backpressure ~now ~candidate) in
      let wanted = laws_class ~now ~walk:laws_walk ~scope_until:None expected in
      check bool name true (same_demotion actual wanted))
      walks)
    [12.; 14.; 309.; 310.]
;;

let test_the_last_answer_is_kept () =
  let cell =
    List.fold_left laws_apply L.empty_cell
      [ Answered { started_at = Some 0.0; at = 1.0 }
      ; Answered { started_at = None; at = 2.0 }
      ]
  in
  match cell.L.c_success with
  | Some { L.an_started_at = None; an_at } -> check (float 0.0) "latest answer" 2.0 an_at
  | Some { L.an_started_at = Some _; an_at = _ } | None ->
    fail "the latest answer is the unstarted one"

let () =
  run "runtime_standing_laws"
    [ ( "laws"
      , [ test_case "enumerations" `Quick test_enumerations
        ; test_case "cells and classes agree with the dispatcher" `Quick
            test_cells_and_classes_agree
        ; test_case "overlapping waits expose the same standing and walk class" `Quick
            test_overlapping_wait_classification
        ; test_case "the last answer is kept" `Quick test_the_last_answer_is_kept
        ] )
    ]
