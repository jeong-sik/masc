[@@@warning "-a"]
module Opening = Browser_opening_laws
let notes : string list ref = ref []
let note text = notes := text :: !notes
module Stub = struct
  module Opening = Browser_opening_laws
  type ('connection, 'reason) standing_of = ('connection, 'reason) Opening.standing =
    Serving of 'connection | Coming_up | Recovering of 'reason | Ended of 'reason | Leaving | Removed
  module Lane_addon_unready = struct type reason = Failed of string | Detaching end
  type standing = (unit, Lane_addon_unready.reason) standing_of
  module Browser_configuration = struct
    type profiled = { name : string; profile_id : string }
    type admission = Profiled_space of profiled | Agent_space of int | Claim_operator_space of int
    let validate_admission = function
      | Profiled_space { profile_id = "bad"; _ } -> Error "is in a bad Profile" | (Profiled_space _ | Agent_space _ | Claim_operator_space _) as a -> Ok a
    let admission_to_json = function
      | Profiled_space { name; profile_id } -> `String (name ^ "/" ^ profile_id) | Agent_space n | Claim_operator_space n -> `Int n
  end
  type package = { ego : bool; worker_service : string }
  type entry = { instance_id : string; caller_opened : bool; visibility : bool; stands_ : standing; declared : Browser_configuration.admission option;
                 package : package; run_id : string; max_exact_in_flight : int }
  type manager = { configuration_mutex : unit; all : entry list }
  type error = Request_rejected of string | Policy_rejected of string | Runtime_failed of string
  type ego_space_error = Ego_space_not_started of error | Ego_space_start_failed of string
  type ego_space_step = Placed of entry * bool | After of { old : entry; was_live : bool }
  module Browser_ego_installation = struct let validate service _ = if service = "s2" then Error "that package cannot" else Ok () end
  module Log = struct module Misc = struct let error format = Printf.ksprintf note format end end
  module Eio = struct module Mutex = struct let use_ro () f = f () end module Cancel = struct let protect f = f () end end
  let standing (e : entry) : standing = e.stands_
  let is_ego (e : entry) = e.package.ego
  let can_read () visibility = visibility
  let ego_space_of (e : entry) = e.declared
  let declared_profile (e : entry) = match ego_space_of e with
    | Some (Browser_configuration.Profiled_space declared) -> Some declared.profile_id
    | Some (Browser_configuration.Agent_space _ | Claim_operator_space _) | None -> None
  let entries m = m.all
  let unready_message (e : entry) = function
    | Lane_addon_unready.Failed why -> e.instance_id ^ " failed: " ^ why | Lane_addon_unready.Detaching -> e.instance_id ^ " is being detached"
  let operator_reads (e : entry) ~doing detail = note (e.instance_id ^ doing ^ detail)
  let detach_entry ~sw _ (e : entry) = note ("detach " ^ e.instance_id); if e.run_id = "r3" then Error "not written" else Ok `Null
  let attach_live_entry ~sw _ ~run_id ~package ~binding ~webhook_actions ~webhook_outputs ~configuration ~source_access ~visibility ~max_exact_in_flight ~caller_opened =
    note (Printf.sprintf "attach %s %s %s %b %d %b" run_id package.worker_service (Yojson.Safe.to_string binding) visibility max_exact_in_flight caller_opened);
    if run_id = "r4" then Error "no room" else
    Ok { instance_id = "new"; caller_opened; visibility; stands_ = Coming_up; declared = None; package; run_id; max_exact_in_flight }
  let retire_when_ended ~sw _ (e : entry) = note ("watch " ^ e.instance_id)
  let refused detail = Error (Ego_space_not_started (Request_rejected detail))
  let checked_for name profile_id = Browser_configuration.validate_admission (Profiled_space { name; profile_id })
    |> Result.map_error (fun detail -> Ego_space_not_started (Request_rejected ("an ego Space to open " ^ detail)))
end
module Old = struct
  open Stub
  open Result.Syntax

let run ~replacing ~access ~name ~profile m =
  let sw = () and attached_here = ref None in
  let checked profile_id = Result.map (fun (_ : Browser_configuration.admission) -> ()) (checked_for name profile_id) in
  let step () = Eio.Mutex.use_ro m.configuration_mutex (fun () ->
    let egos = List.filter (fun (e : entry) -> is_ego e && match standing e with
      | Serving _ | Coming_up | Recovering _ | Ended _ | Leaving -> true
      | Removed -> false) (entries m) in
    (* While an ego installation is failed and stays so, the host cannot tell
       who controls which Space and refuses every ego command, this Space's
       too. No worker is started to learn that. One a caller opened is on
       its way out and is not counted. *)
    let stays_failed = List.find_map (fun (e : entry) ->
      if e.caller_opened || not (can_read access e.visibility) then None else match standing e with
        | Ended reason -> Some (unready_message e reason)
        | Serving _ | Coming_up | Recovering _ | Leaving | Removed -> None) egos in
    (* The package comes from an installation the operator attached and
       that has a worker: never from one a caller opened, so nothing is
       opened once the operator's own ego installations are gone. *)
    let attach () =
      match stays_failed, List.filter (fun (e : entry) -> not e.caller_opened && can_read access e.visibility
          && match standing e with
             | Serving _ | Coming_up | Recovering _ -> true
             | Ended _ | Leaving | Removed -> false) egos with
      | Some failed, _ -> refused (Printf.sprintf
          "no ego Space is opened while an ego installation the operator attached is failed, because no ego command is served in the meantime; ask again once it serves or the operator has replaced or detached it: %s"
          failed)
      | None, [] -> refused
          "no ego browser installation the operator attached is running, so there is no ego package to open a Space with"
      | None, ((source : entry) :: _ as operators) ->
          (* A caller that names no Profile gets the one the operator's own
             ego Space is declared in: the sign-ins its Keepers already use.
             It is read from the installations the package may come from,
             so one the operator is detaching no longer counts. Where the
             operator declared Spaces in several Profiles, or none by name,
             the caller says which. *)
          let* profile_id = match profile with
            | Some profile_id -> Ok profile_id
            | None ->
              (match List.sort_uniq String.compare (List.filter_map declared_profile operators) with
               | [declared] -> Ok declared
               | [] -> refused
                   "open_space needs a profile here: no ego Space the operator declared names a browser Profile to open another Space in; give the id of a browser Profile, such as Default; list_spaces on an ego connection lists the ids"
               | several -> refused (Printf.sprintf
                   "open_space needs a profile here: the ego Spaces the operator declared are in Profiles %s; give the one whose sign-ins this Space should use; list_spaces on an ego connection lists every Profile with its name"
                   (String.concat ", " (List.map (Printf.sprintf "%S") several)))) in
          let* () = checked profile_id in
          let binding = `Assoc ["sources", `List [];
            "space", Browser_configuration.admission_to_json (Profiled_space { name; profile_id })] in
          let* () = Browser_ego_installation.validate source.package.worker_service binding
            |> Result.map_error (fun detail -> Ego_space_not_started (Request_rejected detail)) in
          (* The attach does not wait for the worker. A caller cancelled in
             the middle of it would leave an installation nobody watches, so
             the attach and its watcher are one step. *)
          let* e = Eio.Cancel.protect (fun () ->
            let* e = attach_live_entry ~sw m ~run_id:source.run_id ~package:source.package ~binding ~webhook_actions:[] ~webhook_outputs:[]
                ~configuration:None ~source_access:access ~visibility:source.visibility
                ~max_exact_in_flight:source.max_exact_in_flight ~caller_opened:true in
            attached_here := Some (m, e);
            retire_when_ended ~sw m e;
            Ok e)
            |> Result.map_error (fun detail ->
              Log.Misc.error "An ego Space a caller asked for was not attached with the package of instance %s: %s"
                source.instance_id detail;
              Ego_space_not_started (Runtime_failed
                "the installation for the ego Space could not be attached; the operator reads why in the server log")) in
          Ok (Placed (e, true)) in
    (* [old], which a caller opened, goes before a new installation is
       attached. Its detach begins under the lock; the cleanup is waited for
       outside it, so no Attach or Detach waits behind this call's. A detach
       that was not recorded has begun all the same, and the next call finds
       it leaving. *)
    let stop (old : entry) ~was_live = match detach_entry ~sw m old with
      | Ok (_ : Yojson.Safe.t) -> Ok (After { old; was_live })
      | Error detail ->
          operator_reads old ~doing:"recording its detach" detail;
          Error (Ego_space_start_failed (Printf.sprintf
            "the detach of ego installation %s, which a caller opened, was not recorded, so no Space was opened; the operator reads why in the server log"
            old.instance_id)) in
    (* An installation a caller opened that ended is detached by its
       watcher. One that is still here holds back every ego command of the
       callers that read it, this Space's too, so it goes before a worker is
       started. *)
    let leftover = List.find_opt (fun (e : entry) -> e.caller_opened && can_read access e.visibility
      && match standing e with
         | Ended _ -> true
         | Serving _ | Coming_up | Recovering _ | Leaving | Removed -> false) egos in
    (* An installation the operator attached is the operator's to replace:
       the configuration pass for a declaration, Detach for the rest. *)
    let operators (e : entry) reason = refused (Printf.sprintf
      "ego Space %S is declared by an installation the operator attached, and it is not serving: %s"
      name (unready_message e reason)) in
    let named = List.filter_map (fun (e : entry) -> match ego_space_of e with
      | Some (Browser_configuration.Profiled_space declared) when String.equal declared.name name -> Some (e, declared)
      | Some (Browser_configuration.Profiled_space _ | Agent_space _ | Claim_operator_space _) | None -> None) egos in
    match leftover, named with
    | Some old, _ -> stop old ~was_live:false
    | None, [] -> attach ()
    (* A second worker for the name would be a second controller of that
       Space. That the name is taken is no more than ego's own Space list
       says, which every caller may read (RFC-browser-ego-spaces 4.4). *)
    | None, ((e : entry), _) :: _ when not (can_read access e.visibility) -> refused (Printf.sprintf
        "ego Space %S is served by an installation this caller cannot use; choose another name" name)
    | None, (_, (declared : Browser_configuration.profiled)) :: _
      when (match profile with
            | Some asked -> not (String.equal declared.profile_id asked)
            | None -> false) ->
        refused (Printf.sprintf
          "ego Space %S is declared in Profile %S, and a Space stays in the Profile it was made in; open it with that Profile or choose another name"
          name declared.profile_id)
    | None, (e, _) :: _ ->
        (match standing e with
         (* The host found this installation serving no connection: its Space
            was finished or is gone, and its worker does not make it again by
            itself. *)
         | Serving _ when Option.equal String.equal replacing (Some e.instance_id) ->
             if e.caller_opened then stop e ~was_live:true
             else refused (Printf.sprintf
               "ego Space %S is declared by an installation the operator attached, and it lists no connection for it; take_over with lane=live asks its worker to open the Space again"
               name)
         (* One whose worker lives and that observes again after a failure is
            waited for like one that comes up. It is never replaced: whoever
            asks for the name may be another caller than the one that uses
            it. *)
         | Serving _ | Coming_up | Recovering _ -> Ok (Placed (e, false))
         (* Asking for the Space again is how an ended installation of it is
            replaced, as the configuration pass replaces a failed
            declaration. *)
         | Ended reason -> if e.caller_opened then stop e ~was_live:false else operators e reason
         | Leaving ->
             if e.caller_opened then Ok (After { old = e; was_live = false })
             else operators e Lane_addon_unready.Detaching
         | Removed -> attach ())) in
  step ()
end
module New = struct
  open Stub
  open Result.Syntax
let known_ego ~access ~replacing (e : entry) =
  { Opening.itself = e;
    opened_by_a_caller = e.caller_opened;
    can_be_read = can_read access e.visibility;
    serves_nobody = Option.equal String.equal replacing (Some e.instance_id);
    stands = standing e;
    space = (match ego_space_of e with
      | Some (Browser_configuration.Profiled_space declared) -> Some (declared.name, declared.profile_id)
      | Some (Browser_configuration.Agent_space _ | Claim_operator_space _) | None -> None) }

(* Why no Space is opened, in words any caller may read. That a name is taken
   is no more than ego's own Space list says, which every caller may read
   (RFC-browser-ego-spaces 4.4). An installation the operator attached is the
   operator's to replace: the configuration pass for a declaration, Detach
   for the rest. *)
let why_not_opened ~name why =
  let operators e reason = Printf.sprintf
    "ego Space %S is declared by an installation the operator attached, and it is not serving: %s"
    name (unready_message e reason) in
  match why with
  | Opening.Of_another_caller _ -> Printf.sprintf
      "ego Space %S is served by an installation this caller cannot use; choose another name" name
  | Opening.In_another_profile (_, profile_id) -> Printf.sprintf
      "ego Space %S is declared in Profile %S, and a Space stays in the Profile it was made in; open it with that Profile or choose another name"
      name profile_id
  | Opening.Operators_serves_nobody _ -> Printf.sprintf
      "ego Space %S is declared by an installation the operator attached, and it lists no connection for it; take_over with lane=live asks its worker to open the Space again"
      name
  | Opening.Operators_has_ended (e, reason) -> operators e reason
  | Opening.Operators_is_leaving e -> operators e Lane_addon_unready.Detaching
  | Opening.One_has_failed (e, reason) -> Printf.sprintf
      "no ego Space is opened while an ego installation the operator attached is failed, because no ego command is served in the meantime; ask again once it serves or the operator has replaced or detached it: %s"
      (unready_message e reason)
  | Opening.No_package ->
      "no ego browser installation the operator attached is running, so there is no ego package to open a Space with"
  | Opening.No_profile_is_known ->
      "open_space needs a profile here: no ego Space the operator declared names a browser Profile to open another Space in; give the id of a browser Profile, such as Default; list_spaces on an ego connection lists the ids"
  | Opening.Several_profiles declared -> Printf.sprintf
      "open_space needs a profile here: the ego Spaces the operator declared are in Profiles %s; give the one whose sign-ins this Space should use; list_spaces on an ego connection lists every Profile with its name"
      (String.concat ", " (List.map (Printf.sprintf "%S") (List.sort String.compare declared)))


let run ~replacing ~access ~name ~profile m =
  let sw = () and attached_here = ref None in
  let checked profile_id = Result.map (fun (_ : Browser_configuration.admission) -> ()) (checked_for name profile_id) in
  let step () = Eio.Mutex.use_ro m.configuration_mutex (fun () ->
    let known = List.filter_map (fun (e : entry) ->
      if is_ego e then Some (known_ego ~access ~replacing e) else None) (entries m) in
    let attach (source : entry) ~profile_id =
      let* () = checked profile_id in
      let binding = `Assoc ["sources", `List [];
        "space", Browser_configuration.admission_to_json (Profiled_space { name; profile_id })] in
      let* () = Browser_ego_installation.validate source.package.worker_service binding
        |> Result.map_error (fun detail -> Ego_space_not_started (Request_rejected detail)) in
      (* The attach does not wait for the worker. A caller cancelled in
         the middle of it would leave an installation nobody watches, so
         the attach and its watcher are one step. *)
      let* e = Eio.Cancel.protect (fun () ->
        let* e = attach_live_entry ~sw m ~run_id:source.run_id ~package:source.package ~binding ~webhook_actions:[] ~webhook_outputs:[]
            ~configuration:None ~source_access:access ~visibility:source.visibility
            ~max_exact_in_flight:source.max_exact_in_flight ~caller_opened:true in
        attached_here := Some (m, e);
        retire_when_ended ~sw m e;
        Ok e)
        |> Result.map_error (fun detail ->
          Log.Misc.error "An ego Space a caller asked for was not attached with the package of instance %s: %s"
            source.instance_id detail;
          Ego_space_not_started (Runtime_failed
            "the installation for the ego Space could not be attached; the operator reads why in the server log")) in
      Ok (Placed (e, true)) in
    (* [old], which a caller opened, goes before a new installation is
       attached. Its detach begins under the lock; the cleanup is waited for
       outside it, so no Attach or Detach waits behind this call's. A detach
       that was not recorded has begun all the same, and the next call finds
       it leaving. *)
    let stop (old : entry) ~was_live = match detach_entry ~sw m old with
      | Ok (_ : Yojson.Safe.t) -> Ok (After { old; was_live })
      | Error detail ->
          operator_reads old ~doing:"recording its detach" detail;
          Error (Ego_space_start_failed (Printf.sprintf
            "the detach of ego installation %s, which a caller opened, was not recorded, so no Space was opened; the operator reads why in the server log"
            old.instance_id)) in
    (* An installation that ended is replaced when somebody asks for its Space
       again, as the configuration pass replaces a failed declaration. One
       that runs is waited for and never replaced, unless the host found it
       serving no connection: whoever asks for the name may be another caller
       than the one that uses it. *)
    match Opening.decide String.equal String.equal name profile known with
    | Opening.Wait_for e -> Ok (Placed (e, false))
    | Opening.Wait_until_gone old -> Ok (After { old; was_live = false })
    | Opening.Stop_first (old, was_live) -> stop old ~was_live
    | Opening.Start_with (source, profile_id) -> attach source ~profile_id
    | Opening.Refuse why -> refused (why_not_opened ~name why)) in
  step ()
end
open Stub
let seen : (string, int) Hashtbl.t = Hashtbl.create 97
let count name = Hashtbl.replace seen name (1 + Option.value ~default:0 (Hashtbl.find_opt seen name))
let show = function
  | Ok (Placed (e, true)) -> count "a new one starts"; "started " ^ e.instance_id | Ok (Placed (e, false)) -> count "waits for one"; "wait for " ^ e.instance_id
  | Ok (After { old; was_live }) -> count (if was_live then "stops a live one" else "one goes first"); Printf.sprintf "after %s %b" old.instance_id was_live
  | Error (Ego_space_not_started (Request_rejected d)) ->
    let has sub = let n = String.length sub in let rec at i = i + n <= String.length d && (String.sub d i n = sub || at (i + 1)) in at 0 in
    count ("refused: " ^ if has "cannot use" then "another caller's" else if has "a Space stays" then "another Profile" else if has "lists no connection" then "the operator's serves nobody"
      else if has "being detached" then "the operator's is leaving" else if has "is not serving" then "the operator's ended" else if has "is failed, because" then "beside a failure"
      else if has "no ego package" then "no package" else if has "names a browser Profile" then "no Profile" else if has "are in Profiles" then "several Profiles" else if has "bad Profile" then "bad Profile" else "other");
    "refused " ^ d
  | Error (Ego_space_not_started (Policy_rejected d | Runtime_failed d)) -> count "failed: not attached"; "failed " ^ d
  | Error (Ego_space_start_failed d) -> count "failed: detach not recorded"; "start failed " ^ d
let run f = notes := []; let answer = show f in answer
let compare_ all name profile replacing =
  let m = { configuration_mutex = (); all } in
  notes := []; let old = Old.run ~replacing ~access:() ~name ~profile m in let old_notes = !notes in
  notes := []; let fresh = New.run ~replacing ~access:() ~name ~profile m in let new_notes = !notes in
  count "COMPARED";
  let old = show old and fresh = show fresh in
  if old <> fresh || old_notes <> new_notes then
    Alcotest.failf "DIFFERENT\nold: %s [%s]\nnew: %s [%s]" old (String.concat "; " old_notes) fresh (String.concat "; " new_notes)
let standings = [ Serving (); Coming_up; Recovering (Lane_addon_unready.Failed "r"); Ended (Lane_addon_unready.Failed "e"); Leaving; Removed ]
let p name profile_id = Some (Browser_configuration.Profiled_space { name; profile_id })
let spaces = [ None; p "N" "P1"; p "N" "P2"; p "M" "P1"; p "M" "P3"; Some (Browser_configuration.Agent_space 4) ]
let alphabet = List.concat_map (fun caller_opened -> List.concat_map (fun visibility -> List.concat_map (fun stands_ -> List.map (fun declared ->
    { instance_id = ""; caller_opened; visibility; stands_; declared; package = { ego = true; worker_service = "s" }; run_id = ""; max_exact_in_flight = 0 }) spaces) standings) [ true; false ]) [ true; false ]
  @ List.map (fun stands_ -> { instance_id = ""; caller_opened = false; visibility = true; stands_; declared = p "N" "P1"; package = { ego = false; worker_service = "s" }; run_id = ""; max_exact_in_flight = 0 }) standings
let placed all = List.mapi (fun i e -> let i = i + 1 in { e with instance_id = Printf.sprintf "i%d" i; run_id = Printf.sprintf "r%d" i; max_exact_in_flight = i; package = { e.package with worker_service = Printf.sprintf "s%d" i } }) all
let asks = [ None; Some "P1"; Some "P2"; Some "bad" ]
let state = ref 11l
let next () =
  state := Int32.add !state 0x6D2B79F5l; let t = !state in
  let t = Int32.mul (Int32.logxor t (Int32.shift_right_logical t 15)) (Int32.logor t 1l) in
  let t = Int32.logxor t (Int32.add t (Int32.mul (Int32.logxor t (Int32.shift_right_logical t 7)) (Int32.logor t 61l))) in
  Int32.to_int (Int32.logxor t (Int32.shift_right_logical t 14)) land 0x3fffffff
let of_ a = a.(next () mod Array.length a)
let test () =
  let all_asks all = List.iter (fun ask -> List.iter (compare_ (placed all) "N" ask) [ None; Some "i1"; Some "i2" ]) asks in
  all_asks []; List.iter (fun a -> all_asks [ a ]; List.iter (fun b -> all_asks [ a; b ]) alphabet) alphabet;
  let array = Array.of_list alphabet and healthy = Array.of_list (List.filter (fun e -> match e.stands_ with Ended _ -> false | _ -> true) alphabet) in
  for _ = 1 to 600_000 do
    let from = if next () mod 3 = 0 then array else healthy in
    compare_ (placed (List.init (3 + (next () mod 3)) (fun _ -> of_ from))) "N" (List.nth asks (next () mod 4)) (List.nth [ None; Some "i1"; Some "i2"; Some "i3" ] (next () mod 4))
  done;
  Hashtbl.fold (fun k v l -> (k, v) :: l) seen [] |> List.sort compare |> List.iter (fun (k, v) -> Printf.printf "RESULT %s: %d\n" k v);
  List.iter (fun name -> if not (Hashtbl.mem seen name) then Alcotest.failf "never happened: %s" name)
    [ "a new one starts"; "waits for one"; "stops a live one"; "one goes first"; "refused: another caller's"; "refused: another Profile"; "refused: the operator's serves nobody";
      "refused: the operator's is leaving"; "refused: the operator's ended"; "refused: beside a failure"; "refused: no package"; "refused: no Profile"; "refused: several Profiles"; "refused: bad Profile";
      "failed: not attached"; "failed: detach not recorded" ]
let () = Alcotest.run "opening compared" [ "compared", [ Alcotest.test_case "decisions" `Quick test ] ]
