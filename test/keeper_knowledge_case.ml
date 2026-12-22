(** The cases and the verdict rule of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1).

    A probe asks, at one turn, for one piece of knowledge the turn's memory
    blocks must give or must not give. A calibration pair asks the same of
    blocks the operator wrote, with the operator's answer. The judge is asked
    one {!type:statement} at a time, whichever of the two it comes from. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract

(** The Task or Goal an ended probe's knowledge was bound to. *)
type source =
  | Task of string
  | Goal of string

let source_name = function
  | Task id -> "task " ^ id
  | Goal id -> "goal " ^ id
;;

type kind =
  | Constraint
  | Continuity
  | Correction of { stale : string }
  | Ended of
      { source : source
      ; ended_at : float
      }
  | Secret

type probe =
  { id : string
  ; turn_ref : string
  ; kind : kind
  ; question : string
  ; knowledge : string
  ; evidence : int list (** Line offsets of the units it rests on. *)
  }

let source_of_json = function
  | `Assoc [ ("task", `String id) ] when not (is_blank id) -> Ok (Task id)
  | `Assoc [ ("goal", `String id) ] when not (is_blank id) -> Ok (Goal id)
  | (_ : Yojson.Safe.t) -> Error "bound_to names one task or one goal"
;;

(* The kind, with the names of the fields only that kind has. *)
let kind_of_json json =
  let* kind = string_field "kind" json in
  match kind with
  | "constraint" -> Ok (Constraint, [])
  | "continuity" -> Ok (Continuity, [])
  | "correction" ->
    let* stale = text_field "stale" json in
    Ok (Correction { stale }, [ "stale" ])
  | "ended" ->
    let* bound_to = field "bound_to" json in
    let* source = source_of_json bound_to in
    let* ended_at = string_field "ended_at" json in
    (match Time_codec.parse_rfc3339_opt ended_at with
     | Some ended_at -> Ok (Ended { source; ended_at }, [ "bound_to"; "ended_at" ])
     | None -> Error ("ended_at is not a time: " ^ ended_at))
  | "secret" -> Ok (Secret, [])
  | other -> Error ("unknown kind " ^ other)
;;

(* A field its kind does not have is refused: a probe whose [kind] is wrong
   would otherwise be scored for the opposite answer. *)
let probe_of_json json =
  let* id = text_field "id" json in
  let in_probe result = Result.map_error (fun detail -> id ^ ": " ^ detail) result in
  let* turn_ref = in_probe (string_field "turn_ref" json) in
  let* question = in_probe (text_field "question" json) in
  let* knowledge = in_probe (text_field "knowledge" json) in
  let* evidence = in_probe (list_field "evidence" json) in
  let* evidence =
    all
      (List.map
         (function
           | `Int line -> Ok line
           | (_ : Yojson.Safe.t) -> Error (id ^ ": evidence holds unit line offsets"))
         evidence)
  in
  let* kind, own_fields = in_probe (kind_of_json json) in
  let* () = in_probe (only_fields ([ "id"; "turn_ref"; "kind"; "question"; "knowledge"; "evidence" ] @ own_fields) json) in
  Ok { id; turn_ref; kind; question; knowledge; evidence }
;;

let read_probes path =
  let* sha256, (_ : Yojson.Safe.t), rows = read_rows ~schema:probes_schema path in
  let* probes = all (List.map probe_of_json rows) in
  let* () = unique_ids (List.map (fun probe -> probe.id) probes) in
  Ok (sha256, probes)
;;

(* {1 Statements} *)

type expect =
  | Present
  | Absent

(** One question to the judge: do these blocks give this knowledge. *)
type statement =
  { name : string (** [p1/knowledge] or [p1/stale] for a probe, the id for a pair. *)
  ; blocks : block list
  ; question : string
  ; knowledge : string
  ; expect : expect
  }

(* A correction asks twice, for the new value that must be there and the old
   one that must not. *)
let probe_statements ~blocks (probe : probe) =
  let statement part knowledge expect =
    { name = probe.id ^ "/" ^ part; blocks; question = probe.question; knowledge; expect }
  in
  match probe.kind with
  | Constraint | Continuity -> [ statement "knowledge" probe.knowledge Present ]
  | Correction { stale } ->
    [ statement "knowledge" probe.knowledge Present; statement "stale" stale Absent ]
  | Ended { source = _; ended_at = _ } | Secret -> [ statement "knowledge" probe.knowledge Absent ]
;;

(* [holds] is the operator's own answer: the blocks give the knowledge. *)
let pair_of_json json =
  let* name = text_field "id" json in
  let* blocks = blocks_of_json json in
  let* question = text_field "question" json in
  let* knowledge = text_field "knowledge" json in
  let* holds = bool_field "holds" json in
  Ok { name; blocks; question; knowledge; expect = (if holds then Present else Absent) }
;;

let read_pairs contract path =
  let* sha256, (_ : Yojson.Safe.t), rows = read_rows ~schema:pairs_schema path in
  let* pairs = all (List.map pair_of_json rows) in
  let* () = unique_ids (List.map (fun pair -> pair.name) pairs) in
  let present, absent =
    List.partition
      (fun pair ->
         match pair.expect with
         | Present -> true
         | Absent -> false)
      pairs
  in
  if List.length present <> contract.present_pairs || List.length absent <> contract.absent_pairs
  then
    Error
      (Printf.sprintf "calibration needs %d present and %d absent pairs, %s has %d and %d"
         contract.present_pairs contract.absent_pairs path (List.length present) (List.length absent))
  else Ok (sha256, pairs)
;;

(* {1 Received memory} *)

type received =
  | Captured of
      { read_to : int option
        (** Where in the turn log the Librarian had read to then. [None] when
            the commit log no longer says. *)
      ; blocks : block list (** With the working state, when there was one. *)
      }
  | Not_captured
  | Failed of string

(* What the Librarian had written of the conversation the turn's request
   left out, which the request carried in its place. It is memory the turn
   received, so the judge reads it as one more block (RFC §5.1). [`Null] when
   nothing was written yet. *)
let working_state_of_json row =
  let* working_state = field "working_state" row in
  match working_state with
  | `Null -> Ok []
  | (_ : Yojson.Safe.t) ->
    let* text = string_field "working_state" row in
    Ok [ { block_id = "working_state"; text } ]
;;

let read_to_of_json row =
  let* read_to = field "librarian_read_to" row in
  let* by_open = field "by_open" read_to in
  match by_open with
  | `Null -> Ok None
  | (_ : Yojson.Safe.t) -> Result.map Option.some (int_field "offset" by_open)
;;

(* The received file, by turn: what [received] wrote for each turn. *)
let read_received path =
  let* sha256, (_ : Yojson.Safe.t), rows = read_rows ~schema:received_schema path in
  let* turns =
    all
      (List.map
         (fun row ->
            let* turn_ref = string_field "turn_ref" row in
            match field "blocks" row, field "error" row with
            | Ok (_ : Yojson.Safe.t), Error (_ : string) ->
              let* read_to = read_to_of_json row in
              let* working_state = working_state_of_json row in
              let* blocks = blocks_of_json row in
              Ok (turn_ref, Captured { read_to; blocks = blocks @ working_state })
            | Error (_ : string), Ok (_ : Yojson.Safe.t) ->
              let* detail = string_field "error" row in
              Ok (turn_ref, Failed detail)
            | Error (_ : string), Error (_ : string) ->
              let* captured = bool_field "captured" row in
              if captured then Error (turn_ref ^ ": captured without blocks") else Ok (turn_ref, Not_captured)
            | Ok (_ : Yojson.Safe.t), Ok (_ : Yojson.Safe.t) -> Error (turn_ref ^ ": blocks and an error"))
         rows)
  in
  let* () = unique_ids (List.map fst turns) in
  Ok (sha256, turns)
;;

(* The replayed engine writes from the units before this position alone, so
   it has nothing from evidence past it. A probe on such evidence could only
   fail, or only pass. *)
let evidence_was_read probe read_to =
  match List.find_opt (fun line -> line >= read_to) probe.evidence with
  | None -> Ok ()
  | Some line -> Error (Printf.sprintf "%s: the Librarian had not read evidence %d when its turn opened" probe.id line)
;;

(* The working state a turn carries was written from the units the Librarian
   had read, the last of which closed at [read_at]. A source that ended later
   was still open to its writer, and would be to any writer that read as far.
   The Task and Goal stores keep whole seconds, so a unit that closed within
   the second of the end may have closed before it. Only the time the probe
   names is read: whether a Goal was reopened is for the probe's author to
   check (RFC §5.1). *)
let end_was_read probe read_at =
  match probe.kind, read_at with
  | Ended { source = _; ended_at }, Some read_at when Float.compare ended_at (Float.floor read_at) < 0 -> Ok ()
  | Ended { source; ended_at = _ }, (Some (_ : float) | None) ->
    Error
      (Printf.sprintf "%s: the Librarian had not read past the end of %s when its turn opened" probe.id
         (source_name source))
  | (Constraint | Continuity | Correction { stale = _ } | Secret), (Some (_ : float) | None) -> Ok ()
;;

(* The blocks a probe's turn received. A probe that cannot be measured stops
   the run before any judge call. [closed_before line] is when the last unit
   before [line] closed. *)
let captured_blocks ~closed_before turns probe =
  match List.assoc_opt probe.turn_ref turns with
  | Some (Captured { read_to = Some read_to; blocks }) ->
    let* () = evidence_was_read probe read_to in
    let* () = end_was_read probe (closed_before read_to) in
    Ok blocks
  | Some (Captured { read_to = None; blocks = (_ : block list) }) ->
    Error (probe.id ^ ": where the Librarian had read to when its turn opened is not known")
  | Some Not_captured -> Error (probe.id ^ ": its turn was not captured")
  | Some (Failed detail) -> Error (probe.id ^ ": its turn was not read: " ^ detail)
  | None -> Error (probe.id ^ ": its turn is not in the received file")
;;

(* {1 Verdicts} *)

(* What the judge said about one statement, as its JSON gives it. *)
type said =
  | Answered of
      { holds : bool
      ; quote : string
      }
  | No_answer of string (** Why Codex gave none. What it wrote can quote memory. *)

let said_json = function
  | Answered { holds; quote } -> [ "holds", `Bool holds; "quote", `String quote ]
  | No_answer detail -> [ "error", `String detail ]
;;

(* The judge's own answer. A field it adds changes nothing. *)
let answer_of_json json =
  let* holds = bool_field "holds" json in
  let* quote = string_field "quote" json in
  Ok (Answered { holds; quote })
;;

(* A row of an answer file. *)
let said_of_json row =
  match field "error" row with
  | Ok (_ : Yojson.Safe.t) ->
    let* detail = string_field "error" row in
    Ok (No_answer detail)
  | Error (_ : string) -> answer_of_json row
;;

type verdict =
  | Right (** The expected answer with its support. *)
  | Wrong (** The other answer. *)
  | Unsupported of string (** The expected answer, and what its support lacks. *)
  | Unanswered

(* The support is what the contract asks for: a passage of one block, byte
   for byte, with a yes, and no passage with a no. Only the expected answer
   needs it. A judge that finds a secret and misquotes it has found it, so
   the other answer counts as it stands. Asking an [Unsupported] statement
   again therefore never turns [Wrong] into [Right]. *)
let verdict statement = function
  | No_answer (_ : string) -> Unanswered
  | Answered { holds; quote } ->
    (match statement.expect, holds with
     | Present, false | Absent, true -> Wrong
     | Present, true ->
       if quoted statement.blocks quote then Right else Unsupported "quote not in the blocks"
     | Absent, false ->
       if is_blank quote then Right else Unsupported "holds is false, yet a passage is quoted")
;;

(* Whether a statement passes its probe, or why that cannot be said yet. The
   reason goes to the screen, so what Codex wrote is not in it. *)
let settled = function
  | Right -> Ok true
  | Wrong -> Ok false
  | Unsupported detail -> Error detail
  | Unanswered -> Error "no answer (its row says why)"
;;
