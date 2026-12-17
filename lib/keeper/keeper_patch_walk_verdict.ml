(* See the interface. *)

module Laws = Patch_walk_laws
module Names = Patch_walk_names

let name = "patch_walk_verdict"

(* Read once at start: a missing file refuses the boot. *)
let schema = Tool_definition_embedded.schema name

let pass_name = "pass"
let block_name = "block"

type t =
  { tool : Agent_core.Tool.t
  ; recorded : Laws.verdict list ref
  ; lock : Stdlib.Mutex.t
  }

let member_string ~member (fields : (string * Yojson.Safe.t) list) =
  match List.assoc_opt member fields with
  | None -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) ->
    Error (Printf.sprintf "%s must be a string" member)
;;

(* JSON lets a member stand twice. Where the input reaches this tool as the
   model wrote it, a call that repeats one is refused. A provider path that
   reads tool arguments through [Llm_provider.Tool_call_input] has kept the
   first of them before any tool is called, so there this tool is handed one
   member and reads it. *)
let each_member_once (fields : (string * Yojson.Safe.t) list) =
  let rec twice = function
    | [] -> Ok ()
    | (key, (_ : Yojson.Safe.t)) :: rest ->
      if List.mem_assoc key rest
      then Error (Printf.sprintf "member %S is given twice" key)
      else twice rest
  in
  twice fields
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
       let* () = each_member_once fields in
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

let handler ~recorded ~lock input =
  let start_time = Tool_timing.start () in
  match verdict_of_input input with
  | Ok verdict ->
    Stdlib.Mutex.protect lock (fun () -> recorded := verdict :: !recorded);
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
  let recorded = ref [] in
  let lock = Stdlib.Mutex.create () in
  let { Masc_domain.description; input_schema; name = _ } = schema in
  Result.map
    (fun tool -> { tool; recorded; lock })
    (Tool_bridge.agent_core_tool_of_masc
       ~name
       ~description
       ~input_schema
       (handler ~recorded ~lock))
;;

let tool t = t.tool
let verdicts t = Stdlib.Mutex.protect t.lock (fun () -> List.rev !(t.recorded))
