module Exact = Lane_addon_exact
module Laws = Patch_walk_laws
module Store_error = Patch_walk_store_error
open Result.Syntax

type asked = {
  config : Workspace.config;
  run_id : string;
  installation_id : string;
  request_id : string;
  output_id : string;
  request_digest : string;
  ring : int;
}

type unheard =
  | No_server_fiber
  | Server_stopping
  | Patches_unread
  | Pass_raised
  | No_walk_took
  | Walk_refused of { walk : Exact.patch_walk_ref; detail : string }

type ring_result =
  | Reached of Exact.patch_walk_ref * Exact.patch_walk_ref list
  | No_walk_listens
  | Unheard of unheard

type unusable =
  | Blocked of Laws.block_reason
  | Many_verdicts
  | Stopped of Laws.model_stop

type again =
  | Walk_error
  | Review_error
  | No_verdict
  | Answer_gone
  | Receipt_gone
  | Store_fault of Store_error.t

type walk_end =
  | Answer of string
  | Unusable of unusable
  | Too_large of Exact.input_refusal
  | Held of { until : float }
  | Refused
  | Again of again

type walk_reading =
  | Still_running
  | Unreadable_now of Store_error.t
  | Ended of walk_end

type port = {
  ring : asked -> on_done:(ring_result -> unit) -> (unit, unheard) result;
  read : asked -> Exact.patch_walk_ref -> walk_reading;
}

let port : port option Atomic.t = Atomic.make None
let install_port installed = Atomic.set port (Some installed)
let installed_port () = Atomic.get port

type rest =
  | Until_beat of { patch_walks : Exact.patch_walk_ref list }
  | Held_until of { until : float }
  | Walks_refused
  | Nothing_listens

type ring_wait =
  | Ringing
  | Awaited
  | Unreadable of { walk : Exact.patch_walk_ref; error : Store_error.t }
  | Not_heard of unheard
  | Resting of rest

let unheard_name = function
  | No_server_fiber -> "no_server_fiber"
  | Server_stopping -> "server_stopping"
  | Patches_unread -> "patches_unread"
  | Pass_raised -> "pass_raised"
  | No_walk_took -> "no_walk_took"
  | Walk_refused _ -> "walk_refused"

let unconfigured = Exact.Lane_unavailable Exact.Lane_unconfigured

let ring_wait_reason = function
  | Ringing -> "patch_walk_ringing"
  | Awaited -> "patch_walk_awaited"
  | Unreadable _ -> "patch_walk_unreadable"
  | Not_heard _ -> "patch_walk_unheard"
  | Resting (Until_beat { patch_walks }) -> Exact.not_final_reason (Exact.Patch_walk_unanswered { patch_walks })
  | Resting (Held_until _) -> "patch_walk_held"
  | Resting Walks_refused -> "patch_walk_refused"
  | Resting Nothing_listens -> Exact.not_final_reason unconfigured

let ring_wait_to_json wait =
  let because fields = `Assoc (("reason", `String (ring_wait_reason wait)) :: fields) in
  let of_walk ({ patch_id; walk_id } : Exact.patch_walk_ref) ~detail =
    [ "patch_walk", `Assoc [ "patch_id", `String patch_id; "walk_id", `String walk_id ]
    ; "detail", `String detail ] in
  match wait with
  | Ringing | Awaited | Resting Walks_refused -> because []
  | Unreadable { walk; error } -> because (of_walk walk ~detail:(Store_error.to_string error))
  | Not_heard unheard ->
      because
        (("cause", `String (unheard_name unheard))
         :: (match unheard with
             | Walk_refused { walk; detail } -> of_walk walk ~detail
             | No_server_fiber | Server_stopping | Patches_unread | Pass_raised
             | No_walk_took -> []))
  | Resting (Until_beat { patch_walks }) -> Exact.not_final_to_json (Exact.Patch_walk_unanswered { patch_walks })
  | Resting (Held_until { until }) -> because [ "until", `Float until ]
  | Resting Nothing_listens -> Exact.not_final_to_json unconfigured

(* Where the ring of one request stands. [generation] counts the patches saved
   before the ring was sent. A rest carries the generation of the ring that led
   to it, which may be older than the moment it began. *)
type stage =
  | Sent
  | Rang of ring_result
  | Rests of rest

type cell = { ring : int; generation : int; stage : stage }

(* [on_done] comes from a fiber of the server, on any domain. The lock guards
   only the reads and writes of the table: [port.ring] may run its fiber, and so
   [on_done], before it returns. *)
type t = { mutex : Stdlib.Mutex.t; cells : (string, cell) Hashtbl.t }

let create () = { mutex = Stdlib.Mutex.create (); cells = Hashtbl.create 4 }
let locked t f = Stdlib.Mutex.protect t.mutex (fun () -> f t.cells)
let any t = locked t (fun cells -> Hashtbl.length cells > 0)

let same_walk (a : Exact.patch_walk_ref) (b : Exact.patch_walk_ref) =
  String.equal a.patch_id b.patch_id && String.equal a.walk_id b.walk_id

let awaits t walk =
  let reached cell = match cell.stage with
    | Rang (Reached (first, others)) -> List.exists (same_walk walk) (first :: others)
    | Rang (No_walk_listens | Unheard _) | Sent | Rests _ -> false in
  locked t (fun cells -> Hashtbl.fold (fun _ cell found -> found || reached cell) cells false)

let release_for_beat t =
  locked t (fun cells ->
    Hashtbl.filter_map_inplace (fun _ cell ->
      match cell.stage with
      | Rang (Unheard _) | Rests (Until_beat _) -> None
      | Sent | Rang (Reached _ | No_walk_listens)
      | Rests (Held_until _ | Walks_refused | Nothing_listens) -> Some cell) cells)

let keep_only t request_ids =
  locked t (fun cells ->
    Hashtbl.filter_map_inplace (fun request_id cell ->
      if List.exists (String.equal request_id) request_ids then Some cell else None) cells)

let put t request_id cell = locked t (fun cells -> Hashtbl.replace cells request_id cell)
let forget t request_id = locked t (fun cells -> Hashtbl.remove cells request_id)

(* The cell of this ring. One of an earlier ring says nothing about it. *)
let find t request_id ~ring =
  locked t (fun cells ->
    match Hashtbl.find_opt cells request_id with
    | Some cell when Int.equal cell.ring ring -> Some cell
    | Some _ | None -> None)

(* A result belongs to the ring that was sent for it. The request may have ended
   meanwhile, or been rung again after a patch was saved. *)
let ring_done t request_id ~ring ~generation result =
  locked t (fun cells ->
    match Hashtbl.find_opt cells request_id with
    | Some { ring = kept; generation = sent; stage = Sent }
      when Int.equal kept ring && Int.equal sent generation ->
        Hashtbl.replace cells request_id { ring; generation; stage = Rang result }
    | Some { stage = Sent | Rang _ | Rests _; ring = _; generation = _ } | None -> ())

type ran =
  | Ran of Exact.attempt
  | Awaiting of ring_wait

let walk_name ({ patch_id; walk_id } : Exact.patch_walk_ref) = patch_id ^ "/" ^ walk_id

(* What a walk came to for this request. The detail of an answer that does not
   count is the validator's, as it is for a slot. *)
type came_to =
  | Usable of Exact.checked
  | Over of over
  | Later  (** Asked again, the walk may end differently. *)
  | Later_at of float
  | Later_when_changed
  | Running
  | Unread of Store_error.t

and over =
  | Over_size of Exact.input_refusal
  | Over_output_limit
  | Over_unusable of string

let came_to ~check ~now = function
  | Still_running -> Running
  | Unreadable_now error -> Unread error
  | Ended (Answer body) ->
      (match Yojson.Safe.from_string body with
       | exception Yojson.Json_error detail -> Over (Over_unusable ("the answer is not JSON: " ^ detail))
       | json ->
         match check json with
         | Ok output -> Usable output
         | Error detail -> Over (Over_unusable detail))
  | Ended (Unusable (Blocked reason)) ->
      Over (Over_unusable ("the review blocked the answer: " ^ Patch_walk_names.block_reason_name reason))
  | Ended (Unusable Many_verdicts) -> Over (Over_unusable "the review gave more than one verdict")
  | Ended (Unusable (Stopped Laws.Stop_output_limit)) -> Over Over_output_limit
  | Ended (Unusable (Stopped Laws.Stop_withheld)) -> Over (Over_unusable "the provider withheld the answer")
  | Ended (Unusable (Stopped Laws.Stop_repeating)) ->
      Over (Over_unusable "the provider cut the answer because it repeated itself")
  | Ended (Too_large refusal) -> Over (Over_size refusal)
  | Ended (Held { until }) -> if until <= now then Later else Later_at until
  | Ended Refused -> Later_when_changed
  | Ended (Again (Walk_error | Review_error | No_verdict | Answer_gone | Receipt_gone | Store_fault _)) -> Later

let over_detail = function
  | Over_size _ -> "the input was refused for its size"
  | Over_output_limit -> "the model reached its output limit"
  | Over_unusable detail -> detail

(* Every walk is over: what the request ends with. A size refusal comes first,
   because the package can then ask again with less. *)
let over_final overs =
  let detail =
    String.concat "; " (List.map (fun (walk, over) -> walk_name walk ^ ": " ^ over_detail over) overs) in
  match List.find_map (function
    | _, Over_size refusal -> Some refusal
    | _, (Over_output_limit | Over_unusable _) -> None) overs with
  | Some refusal -> Exact.Input_refused refusal
  | None ->
      if List.exists (function
        | _, Over_output_limit -> true
        | _, (Over_size _ | Over_unusable _) -> false) overs
      then Exact.Output_limit_reached { detail }
      else Exact.Invalid_output { detail }

let run t ~(port : port) ~routes_generation ~now ~heard ~asked (request : Exact.without_table) =
  let ring = request.ring in
  let asked = asked ~ring in
  let request_id = asked.request_id in
  let forget () = forget t request_id in
  let put cell = put t request_id cell in
  (* The generation is read before the ring reads the patches, so a patch saved
     in between makes the ring an old one and it is sent again. *)
  let send () =
    let* () = request.keep () in
    let generation = routes_generation () in
    put { ring; generation; stage = Sent };
    match port.ring asked ~on_done:(fun result ->
      ring_done t request_id ~ring ~generation result;
      heard ()) with
    | Ok () -> Ok (Awaiting Ringing)
    | Error unheard ->
        put { ring; generation; stage = Rang (Unheard unheard) };
        Ok (Awaiting (Not_heard unheard)) in
  let read cell walks =
    let now = now () in
    let read = List.map (fun walk -> walk, came_to ~check:request.check ~now (port.read asked walk)) walks in
    let first pick = List.find_map (fun (walk, came) -> pick walk came) read in
    let usable walk = function
      | Usable output -> Some (walk, output)
      | Over _ | Later | Later_at _ | Later_when_changed | Running | Unread _ -> None in
    let running _ = function
      | Running -> Some ()
      | Usable _ | Over _ | Later | Later_at _ | Later_when_changed | Unread _ -> None in
    let unread walk = function
      | Unread error -> Some (walk, error)
      | Usable _ | Over _ | Later | Later_at _ | Later_when_changed | Running -> None in
    let overs = List.filter_map (function
      | walk, Over over -> Some (walk, over)
      | _, (Usable _ | Later | Later_at _ | Later_when_changed | Running | Unread _) -> None) read in
    match first usable, first running, first unread with
    | Some (walk, output), _, _ ->
        let+ attempt =
          request.filled [walk]
            (Exact.Answered { output; answered_by = Exact.Patch_walk walk; usage = None }) in
        forget ();
        Ran attempt
    | None, Some (), _ -> Ok (Awaiting Awaited)
    | None, None, Some (walk, error) -> Ok (Awaiting (Unreadable { walk; error }))
    | None, None, None when List.compare_lengths overs read = 0 ->
        let+ attempt = request.filled walks (over_final overs) in
        forget ();
        Ran attempt
    | None, None, None ->
        let* attempt = request.unanswered walks in
        let asked_again = List.exists (function
          | _, Later -> true
          | _, (Usable _ | Over _ | Later_at _ | Later_when_changed | Running | Unread _) -> false) read in
        let earliest = List.fold_left (fun earliest -> function
          | _, Later_at until -> Some (Option.fold ~none:until ~some:(Float.min until) earliest)
          | _, (Usable _ | Over _ | Later | Later_when_changed | Running | Unread _) -> earliest) None read in
        let rest = match asked_again, earliest with
          | true, _ -> Until_beat { patch_walks = walks }
          | false, Some until -> Held_until { until }
          | false, None -> Walks_refused in
        put { ring = ring + 1; generation = cell.generation; stage = Rests rest };
        Ok (Ran attempt) in
  match find t request_id ~ring with
  | None -> send ()
  | Some { stage = Sent; _ } -> Ok (Awaiting Ringing)
  | Some ({ stage = Rang (Reached (walk, others)); _ } as cell) ->
      read cell (List.sort_uniq (fun (a : Exact.patch_walk_ref) (b : Exact.patch_walk_ref) ->
        match String.compare a.patch_id b.patch_id with
        | 0 -> String.compare a.walk_id b.walk_id
        | order -> order) (walk :: others))
  | Some { stage = Rang (No_walk_listens | Unheard _)
                 | Rests (Until_beat _ | Held_until _ | Walks_refused | Nothing_listens)
         ; generation; _ }
    when generation < routes_generation () -> send ()
  | Some { stage = Rang (Unheard unheard); _ } -> Ok (Awaiting (Not_heard unheard))
  | Some ({ stage = Rang No_walk_listens; _ } as cell) ->
      let+ attempt = request.leave () in
      (match attempt with
       | Exact.Final _ -> forget ()
       | Exact.Not_final _ -> put { cell with stage = Rests Nothing_listens });
      Ran attempt
  | Some { stage = Rests (Held_until { until }); _ } when until <= now () -> send ()
  | Some { stage = Rests ((Until_beat _ | Held_until _ | Walks_refused | Nothing_listens) as rest); _ } ->
      Ok (Awaiting (Resting rest))
