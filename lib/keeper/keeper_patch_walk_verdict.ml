(* See the interface. *)

module Laws = Patch_walk_laws
module Names = Patch_walk_names

let name = "patch_walk_verdict"

(* Read once at start: a missing file refuses the boot. *)
let schema = Tool_definition_embedded.schema name

let pass_name = "pass"
let block_name = "block"

(* [verdicts] is newest first. [cut] once a run failed with a verdict already
   recorded, and it stays. *)
type record =
  { verdicts : Laws.verdict list
  ; cut : bool
  }

type t =
  { tool : Agent_core.Tool.t
  ; record : record ref
  ; lock : Stdlib.Mutex.t
  }

type reading =
  | Recorded of Laws.verdict list
  | Cut_after_a_verdict

let member_string ~member (fields : (string * Yojson.Safe.t) list) =
  match List.assoc_opt member fields with
  | None -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) ->
    Error (Printf.sprintf "%s must be a string" member)
;;

let verdict_of_input (input : Yojson.Safe.t) =
  let ( let* ) = Result.bind in
  match input with
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "the input must be a JSON object"
  | `Assoc fields ->
    (match List.filter (fun (key, _) -> not (List.mem key [ "verdict"; "reason" ])) fields with
     | (unknown, _) :: _ -> Error (Printf.sprintf "unknown member %S" unknown)
     | [] ->
       let* verdict = member_string ~member:"verdict" fields in
       let* reason = member_string ~member:"reason" fields in
       (match verdict, reason with
        | None, (Some _ | None) -> Error "verdict is required"
        | Some verdict, None ->
          if String.equal verdict pass_name
          then Ok Laws.Pass
          else if String.equal verdict block_name
          then Error "reason is required with block"
          else Error (Printf.sprintf "unknown verdict %S" verdict)
        | Some verdict, Some reason ->
          if String.equal verdict block_name
          then (
            match Names.block_reason_of_name reason with
            | Some reason -> Ok (Laws.Block reason)
            | None -> Error (Printf.sprintf "unknown reason %S" reason))
          else if String.equal verdict pass_name
          then Error "reason is not given with pass"
          else Error (Printf.sprintf "unknown verdict %S" verdict)))
;;

let handler ~record ~lock input =
  let start_time = Tool_timing.start () in
  match verdict_of_input input with
  | Ok verdict ->
    Stdlib.Mutex.protect lock (fun () ->
      record := { !record with verdicts = verdict :: !record.verdicts });
    Tool_result.make_ok
      ~tool_name:name
      ~start_time
      ~data:(`Assoc [ "recorded", `Bool true ])
      ()
  | Error detail ->
    Tool_result.make_err
      ~tool_name:name
      ~class_:Tool_result.Policy_rejection
      ~start_time
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Printf.sprintf
         "No verdict was recorded: %s. Call with {\"verdict\":\"pass\"} or \
          {\"verdict\":\"block\",\"reason\":<one of the listed reasons>}."
         detail)
;;

let make () =
  let record = ref { verdicts = []; cut = false } in
  let lock = Stdlib.Mutex.create () in
  let { Masc_domain.description; input_schema; name = _ } = schema in
  Result.map
    (fun tool -> { tool; record; lock })
    (Tool_bridge.agent_core_tool_of_masc
       ~name
       ~description
       ~input_schema
       (handler ~record ~lock))
;;

let tool t = t.tool

let run_failed t =
  Stdlib.Mutex.protect t.lock (fun () ->
    match !(t.record).verdicts with
    | [] -> ()
    | _ :: _ -> t.record := { !(t.record) with cut = true })
;;

let read t =
  Stdlib.Mutex.protect t.lock (fun () ->
    let { verdicts; cut } = !(t.record) in
    if cut then Cut_after_a_verdict else Recorded (List.rev verdicts))
;;
