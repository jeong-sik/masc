(** See [verification_evidence_reads.mli]. *)

module VAT = Verification_authority_tools
module Execution = Verifier_review_execution

type kind = Record | Live | Other

type read = { kind : kind; tool : string; input : Yojson.Safe.t; succeeded : bool }

type t =
  | Reads of { reads : read list; unjournaled : int }
  | Unavailable of string

(* What each tool of the review surface reads. The match is exhaustive on the
   surface's tool type, so a tool added there is classified here or does not
   compile. The name table lists the same tools by hand: a tool missing from
   the table is still listed, as [Other], and must be added to the table for
   its calls to count as record or live. *)
let surface_kind = function
  | VAT.Board_source | VAT.Fusion_source | VAT.Task_source | VAT.Artifact_source -> Record
  | VAT.Read_file | VAT.Search_files | VAT.Web_fetch -> Live
;;

let surface_tools =
  [ VAT.Board_source; VAT.Fusion_source; VAT.Task_source; VAT.Artifact_source
  ; VAT.Read_file; VAT.Search_files; VAT.Web_fetch ]
;;

let kinds_by_name = List.map (fun tool -> VAT.tool_name tool, surface_kind tool) surface_tools

let kind_of_tool name =
  match List.assoc_opt name kinds_by_name with Some kind -> kind | None -> Other
;;

let reads_of_calls ~journaled ~unjournaled =
  let keep (call : Agent_core.Agent.Execution_projection.settled_tool_invocation) =
    not (String.equal call.tool_name Task.Anti_rationalization.report_tool_name) in
  Reads
    { unjournaled
    ; reads =
        List.filter_map
          (fun (call : Agent_core.Agent.Execution_projection.settled_tool_invocation) ->
             if keep call then
               Some { kind = kind_of_tool call.tool_name; tool = call.tool_name
                    ; input = Verification_run_registry.preview_input call.input
                    ; succeeded = Execution.succeeded call }
             else None)
          (List.concat journaled) }
;;

let of_attempt ~base_path ~original progress =
  match Execution.settled_calls ~base_path ~original progress with
  | Error detail -> Unavailable detail
  | Ok { Execution.journaled; unjournaled } -> reads_of_calls ~journaled ~unjournaled
;;

let kind_to_yojson = function
  | Record -> `String "record"
  | Live -> `String "live"
  | Other -> `String "other"
;;

let to_yojson = function
  | Unavailable detail -> `Assoc ["unavailable", `String detail]
  | Reads { reads; unjournaled } ->
    let count kind = List.length (List.filter (fun (read : read) -> read.kind = kind) reads) in
    `Assoc
      [ "reads",
        `List
          (List.map
             (fun (read : read) ->
                `Assoc [ "kind", kind_to_yojson read.kind
                       ; "tool", `String read.tool
                       ; "input", read.input
                       ; "succeeded", `Bool read.succeeded ])
             reads)
      ; "record", `Int (count Record)
      ; "live", `Int (count Live)
      ; "other", `Int (count Other)
      ; "unjournaled", `Int unjournaled ]
;;
