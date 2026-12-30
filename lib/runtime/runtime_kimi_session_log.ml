(* See the .mli. *)

open Result.Syntax

type root = string

type error =
  | Home_unavailable
  | Session_id_invalid of string
  | Session_record_not_found of
      { searched : string
      ; session_id : string
      }
  | Session_record_ambiguous of
      { session_id : string
      ; paths : string list
      }
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Record_replaced of { path : string }
  | Record_shrank of
      { path : string
      ; marked_at : int
      ; size : int
      }
  | Slice_too_large of { bytes : int }
  | Unsupported_protocol of
      { path : string
      ; found : string option
      ; supported : string
      }
  | Malformed_record of
      { byte_offset : int
      ; detail : string
      }

(* Checked against Kimi Code 2.7.3 on 2026-11-27: every record file of the
   102 sessions written in the two days before opened with this version. *)
let supported_protocol_version = "1.5"
let max_slice_bytes = 256 * 1024 * 1024
let record_path_under_session = [ "agents"; "main"; "wire.jsonl" ]

let error_to_string = function
  | Home_unavailable ->
    "KIMI_CODE_HOME is a relative path, or it is unset and HOME is not an absolute \
     directory, so the host's home is unknown"
  | Session_id_invalid id -> Printf.sprintf "session id %S cannot name a session directory" id
  | Session_record_not_found { searched; session_id } ->
    Printf.sprintf "no record of session %s under %s" session_id searched
  | Session_record_ambiguous { session_id; paths } ->
    Printf.sprintf
      "session %s has a record in more than one workspace directory: %s"
      session_id
      (String.concat ", " paths)
  | Read_failed { path; detail } -> Printf.sprintf "cannot read %s: %s" path detail
  | Record_replaced { path } -> Printf.sprintf "%s was replaced after the prompt was marked" path
  | Record_shrank { path; marked_at; size } ->
    Printf.sprintf
      "%s is %d bytes, shorter than the %d bytes it had when the prompt was sent"
      path
      size
      marked_at
  | Slice_too_large { bytes } ->
    Printf.sprintf "the prompt added %d bytes to the record, more than %d" bytes max_slice_bytes
  | Unsupported_protocol { path; found; supported } ->
    Printf.sprintf
      "%s opens with protocol_version %s; this reader was checked against %s"
      path
      (Option.value found ~default:"(none)")
      supported
  | Malformed_record { byte_offset; detail } ->
    Printf.sprintf "the record at byte %d is not readable: %s" byte_offset detail
;;

(* ── Where the record is ─────────────────────────────────────────────────── *)

let root_of_environment env =
  match Runtime_acp_home.folder ~env Runtime_acp_home.Kimi_code with
  | Ok home -> Ok (Filename.concat home "sessions")
  | Error (_ : string) -> Error Home_unavailable
;;

let root_directory root = root

let valid_session_id id =
  id <> ""
  && id <> "."
  && id <> ".."
  && String.for_all (fun c -> c <> '/' && c <> '\\' && c <> '\000') id
;;

(* The host names each workspace directory after the workspace and a hash of
   its path, so the session is found by its id under every one of them. *)
let locate root ~session_id =
  if not (valid_session_id session_id)
  then Error (Session_id_invalid session_id)
  else (
    let record_in workspace =
      let path =
        List.fold_left
          Filename.concat
          (Filename.concat (Filename.concat root workspace) session_id)
          record_path_under_session
      in
      if Sys.file_exists path then Some path else None
    in
    let workspaces =
      match Sys.readdir root with
      | names -> Array.to_list names
      | exception Sys_error _ -> []
    in
    match List.filter_map record_in workspaces with
    | [ path ] -> Ok path
    | [] -> Error (Session_record_not_found { searched = root; session_id })
    | paths -> Error (Session_record_ambiguous { session_id; paths }))
;;

module Journal_json = Runtime_official_client_json.Make (struct
    type t = string
    let protocol ~stage:_ ~detail = detail
  end)

let parse_record ~byte_offset line =
  match Yojson.Safe.from_string line with
  | exception Yojson.Json_error detail -> Error (Malformed_record { byte_offset; detail })
  | json ->
    let* () =
      Journal_json.validate_unique_object_keys ~stage:"Kimi journal" ~path:"record" json
      |> Result.map_error (fun detail -> Malformed_record { byte_offset; detail })
    in
    Ok json
;;

let string_field key json = Json_util.get_string json key

let int_field key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`Int n) -> Some n
     | Some _ | None -> None)
  | _ -> None
;;

let object_field key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`Assoc _ as value) -> Some value
     | Some _ | None -> None)
  | _ -> None
;;

let with_record path read =
  let read_opened ic =
    let stats = Unix.fstat (Unix.descr_of_in_channel ic) in
    if stats.Unix.st_kind = Unix.S_REG then read ic stats
    else Error (Read_failed { path; detail = "the record is not a regular file" })
  in
  match In_channel.with_open_gen [ Open_rdonly; Open_binary; Open_nonblock ] 0 path read_opened with
  | result -> result
  | exception Sys_error detail -> Error (Read_failed { path; detail })
  | exception Unix.Unix_error (error, _, _) ->
    Error (Read_failed { path; detail = Unix.error_message error })
;;

let check_protocol path ic =
  let unsupported found =
    Error (Unsupported_protocol { path; found; supported = supported_protocol_version })
  in
  match In_channel.input_line ic with
  | None -> unsupported None
  | Some first ->
    (match parse_record ~byte_offset:0 first with
     | Error _ -> unsupported None
     | Ok json ->
       (match string_field "type" json, string_field "protocol_version" json with
        | Some "metadata", Some version when String.equal version supported_protocol_version ->
          Ok ()
        | Some "metadata", found -> unsupported found
        | (Some _ | None), _ -> unsupported None))
;;

(* The host numbers turns within an agent's stream. Older prompt records
   can lack the number even when their endings have it. *)
type turn_key = { agent : string option; turn : int option }

module Open_turns = Map.Make (struct
    type t = turn_key
    let compare a b =
      match Option.compare String.compare a.agent b.agent with
      | 0 -> Option.compare Int.compare a.turn b.turn
      | order -> order
  end)

(* A missing agent cannot establish that two starts are independent.
   Only exact agent equality can close a start in [close_start]. *)
let overlaps current other =
  (match current.agent, other.agent with
   | Some a, Some b -> String.equal a b
   | None, _ | Some _, None -> true)
  && (Option.is_none current.turn || Option.equal Int.equal current.turn other.turn)
;;

let already_open key turns =
  match key.agent, key.turn with
  | Some _, Some _ ->
    Open_turns.mem key turns || Open_turns.mem { key with agent = None } turns
  | None, _ | Some _, None ->
    Open_turns.exists (fun other _ -> overlaps key other) turns
;;

(* A failed RPC may still produce a complete prompt record after a later
   RPC has finished. Keep only a count per outstanding input digest.
   [None] groups starts that cannot be distinguished by their input. *)
module Inputs = Map.Make (struct
    type t = string option
    let compare = Option.compare String.compare
  end)

type submission =
  | Untracked
  | Waiting of Inputs.key
  | Indistinguishable of Inputs.key
  | Started

type history = Unchecked | Recovered | Incomplete

type application = No_application | Awaiting_completion

type mark =
  { path : string
  ; device : int
  ; inode : int
  ; offset : int
  ; prompt_offset : int
  ; history : history
  ; application : application
  ; open_turns : int Open_turns.t
  ; awaiting_end : turn_key option
  ; earlier : int Inputs.t
  ; submission : submission
  }

let fingerprint text = Agent_core_sha256.(digest_string text |> to_raw_string)

let expect_prompt m ~text =
  { m with submission = Waiting (Option.map fingerprint text) }
;;

let can_still_end m =
  match m.submission with
  | Waiting _ | Indistinguishable _ | Untracked -> true
  | Started -> Option.is_some m.awaiting_end
;;

let mark root ~session_id =
  let* path = locate root ~session_id in
  with_record path (fun ic _ ->
    let* () = check_protocol path ic in
    let stats = Unix.fstat (Unix.descr_of_in_channel ic) in
    let offset = stats.Unix.st_size in
    Ok
      { path; device = stats.Unix.st_dev; inode = stats.Unix.st_ino
      ; offset; prompt_offset = offset; history = Unchecked
      ; application = No_application
      ; open_turns = Open_turns.empty; awaiting_end = None
      ; earlier = Inputs.empty; submission = Untracked
      })
;;

(* ── What the prompt added ────────────────────────────────────────────────── *)

let with_marked_record { path; device; inode; prompt_offset; _ } read =
  with_record path (fun ic stats ->
    let size = stats.Unix.st_size in
    if stats.Unix.st_dev <> device || stats.Unix.st_ino <> inode
    then Error (Record_replaced { path })
    else if size < prompt_offset
    then Error (Record_shrank { path; marked_at = prompt_offset; size })
    else read ic size)
;;

(* A failed prompt can leave uncounted compactions behind. Its ending,
   however, never belongs to the next call. *)
let mark_next_prompt m =
  with_marked_record m (fun _ prompt_offset ->
    let earlier =
      match m.submission with
      | Untracked | Started -> m.earlier
      | Waiting key | Indistinguishable key ->
        Inputs.update key (fun count -> Some (1 + Option.value count ~default:0)) m.earlier
    in
    Ok { m with prompt_offset; awaiting_end = None; earlier; submission = Untracked })
;;

(* Returns the file offset of the first byte read and the bytes up to the end
   of the file as it is now. One byte before the mark is read as well: it
   tells whether the mark fell between two records. *)
let read_slice ({ path; offset; _ } as m) =
  with_marked_record m (fun ic size ->
    if size - offset > max_slice_bytes
    then Error (Slice_too_large { bytes = size - offset })
    else (
      let start = max 0 (offset - 1) in
      In_channel.seek ic (Int64.of_int start);
      match In_channel.really_input_string ic (size - start) with
      | Some slice -> Ok (start, slice)
      | None ->
        Error
          (Read_failed { path; detail = "the file ended before the length it had when read" })))
;;

(* The newline-terminated lines of [slice] that begin at or after [offset],
   each with the file offset it begins at. [start] is the file offset of
   [slice.[0]]. A line the host was still writing has no newline yet and is
   left out. When [offset > 0], [slice.[0]] is the byte before the mark: a
   newline there means the mark fell between two records; anything else means
   it fell inside one, which belongs to earlier activity, so that record's
   remaining bytes are skipped. *)
let complete_lines ~start ~offset slice =
  let first_line =
    if offset = 0
    then Some 0
    else if String.length slice = 0
    then None
    else if slice.[0] = '\n'
    then Some 1
    else Option.map (fun newline -> newline + 1) (String.index_from_opt slice 1 '\n')
  in
  let rec from position found =
    match String.index_from_opt slice position '\n' with
    | Some newline ->
      from
        (newline + 1)
        ((start + position, String.sub slice position (newline - position)) :: found)
    | None -> List.rev found
  in
  match first_line with
  | Some position when position <= String.length slice -> from position []
  | Some _ | None -> []
;;

type quota_evidence =
  | Non_retryable_quota
  | No_quota_evidence

type turn_failure =
  { code : string
  ; message : string
  ; status : int option
  ; quota_evidence : quota_evidence
  }

type turn_end =
  | Turn_completed
  | Turn_cancelled
  | Turn_failed of turn_failure

type compactions =
  | No_compactions
  | Unconfirmed
  | Applied of int

let combine_compactions a b =
  match a, b with
  | Applied n, Applied m -> Applied (n + m)
  | (Applied _ as count), (Unconfirmed | No_compactions)
  | (Unconfirmed | No_compactions), (Applied _ as count) -> count
  | Unconfirmed, (Unconfirmed | No_compactions)
  | No_compactions, Unconfirmed -> Unconfirmed
  | No_compactions, No_compactions -> No_compactions
;;

type compaction_event = Began | Installed | Completed | Unattributed

type record =
  | Prompt_started of turn_key * string option
  | Compaction of compaction_event
  | Turn_ended of turn_key * turn_end
  | Other_event

(* [turn.ended] reasons seen in 290 records of 144 sessions written in the
   three days to 2026-11-27: [completed] 269, [cancelled] 9, [failed] 12. Every
   [failed] record carried [error.code] and [error.message]; a provider refusal
   also carries [error.details.statusCode] (429 for the weekly usage limit). *)
let decode_turn_end ~byte_offset json =
  let malformed detail = Error (Malformed_record { byte_offset; detail }) in
  match string_field "reason" json with
  | Some "completed" -> Ok Turn_completed
  | Some "cancelled" -> Ok Turn_cancelled
  | Some "failed" ->
    let error = object_field "error" json in
    (match
       Option.bind error (string_field "code"), Option.bind error (string_field "message")
     with
     | Some code, Some message ->
       let status =
         Option.bind (Option.bind error (object_field "details")) (int_field "statusCode")
       in
       (* Kimi uses 429 for both a throttle and a spent plan. Only the
          host's explicit, non-retryable quota error distinguishes them.
          The provider's message can vary with locale and plan. *)
       let name = Option.bind error (string_field "name") in
       let retryable =
         match error with
         | Some (`Assoc fields) -> List.assoc_opt "retryable" fields
         | _ -> None
       in
       let quota_evidence =
         match code, status, name, retryable with
         | "provider.api_error", Some 429, Some "APIProviderQuotaExhaustedError",
           Some (`Bool false) -> Non_retryable_quota
         | _ -> No_quota_evidence
       in
       Ok (Turn_failed { code; message; status; quota_evidence })
     | (Some _ | None), _ ->
       malformed "turn.ended failed without string error.code and error.message")
  | Some reason -> malformed (Printf.sprintf "turn.ended has unknown reason %S" reason)
  | None -> malformed "turn.ended has no string \"reason\" field"
;;

let turn_key ~byte_offset json =
  let invalid detail = Error (Malformed_record { byte_offset; detail }) in
  match json with
  | `Assoc fields ->
    let* agent = match List.assoc_opt "agentId" fields with
      | None -> Ok None
      | Some (`String s) when String.trim s = "" -> Ok None
      | Some (`String s) -> Ok (Some s)
      | Some _ -> invalid "turn record has a non-string agentId"
    in
    let* turn = match List.assoc_opt "turnId" fields with
      | None -> Ok None
      | Some (`Int n) -> Ok (Some n)
      | Some _ -> invalid "turn record has a non-integer turnId"
    in
    Ok { agent; turn }
  | _ -> invalid "turn record is not an object"
;;

(* Only a single ACP text block has the same representation on both
   sides. Kimi normalizes images and can combine multiple blocks. *)
let single_text_input = function
  | `Assoc fields ->
    (match List.assoc_opt "input" fields with
     | Some (`List [ block ]) when string_field "type" block = Some "text" ->
       string_field "text" block
     | Some _ | None -> None)
  | _ -> None
;;

let compaction_for_main json evidence =
  match string_field "agentId" json with
  | Some "main" -> Compaction evidence
  | None -> Compaction Unattributed
  | Some agent when String.trim agent = "" -> Compaction Unattributed
  | Some _ -> Other_event
;;

let decode_record ~byte_offset line =
  let* json = parse_record ~byte_offset line in
  match string_field "type" json with
  | Some "turn.prompt" ->
    let* key = turn_key ~byte_offset json in
    Ok (Prompt_started (key, single_text_input json))
  | Some "full_compaction.begin" -> Ok (compaction_for_main json Began)
  | Some "context.apply_compaction" -> Ok (compaction_for_main json Installed)
  | Some "full_compaction.complete" -> Ok (compaction_for_main json Completed)
  | Some "turn.ended" ->
    let* key = turn_key ~byte_offset json in
    let* turn_end = decode_turn_end ~byte_offset json in
    Ok (Turn_ended (key, turn_end))
  | Some _ -> Ok Other_event
  | None -> Error (Malformed_record { byte_offset; detail = "no string \"type\" field" })
;;

(* The next count starts after the last newline read, so a record the host
   was still writing is read once it ends. *)
let next_mark m ~start slice =
  match String.rindex_opt slice '\n' with
  | Some newline ->
    let offset = max m.offset (start + newline + 1) in
    { m with offset; prompt_offset = max m.prompt_offset offset }
  | None -> m
;;

type prompt_record =
  { starts : int
  ; compactions : compactions
  ; turn_end : turn_end option
  }

let consume_earlier earlier observed =
  let remove key =
    Inputs.update key (function
      | Some n when n > 1 -> Some (n - 1)
      | Some _ | None -> None) earlier
  in
  if Inputs.is_empty earlier then None
  else match observed with
    | Some _ when Inputs.mem observed earlier -> Some (remove observed, observed)
    | Some _ when Inputs.mem None earlier -> Some (remove None, None)
    | Some _ -> None
    | None ->
      (* Even if one submission had no digest, this row could belong to
         any of them. No particular digest can identify the remainder. *)
      let remaining = Inputs.fold (fun _ n total -> total + n) earlier 0 - 1 in
      let rest = if remaining = 0 then Inputs.empty else Inputs.singleton None remaining in
      Some (rest, None)
;;

(* A proven new start leaves unrelated earlier submissions outstanding.
   Indistinguishable inputs use the order of the host's journal. *)
let attribute_start m ~byte_offset text =
  let fresh = byte_offset >= m.prompt_offset in
  match m.submission with
  | Untracked -> m, fresh
  | Waiting _ | Indistinguishable _ | Started ->
    let observed = Option.map fingerprint text in
    let compatible = function
      | Some expected ->
        (match observed with Some actual -> String.equal expected actual | None -> true)
      | None -> true
    in
    (match consume_earlier m.earlier observed with
     | Some (earlier, matched) ->
       (* When either side lacks a comparable input we cannot tell which
          submission is still missing, even across the next RPC boundary. *)
       let submission = match m.submission with
         | (Waiting key | Indistinguishable key) when fresh && compatible key ->
           Indistinguishable (if Option.is_some matched then key else None)
         | Waiting _ | Indistinguishable _ | Started | Untracked -> m.submission
       in
       { m with earlier; submission }, false
     | None ->
       (match m.submission with
        | Waiting key when fresh && compatible key -> { m with submission = Started }, true
        | Indistinguishable key when fresh && compatible key ->
          { m with submission = Started }, false
        | Waiting _ | Indistinguishable _ | Started | Untracked -> m, false))
;;

let add_start turns key =
  Open_turns.update key (fun count -> Some (1 + Option.value ~default:0 count)) turns
;;

let close_start turns key =
  let start = if Open_turns.mem key turns then key else { key with turn = None } in
  match Open_turns.find_opt start turns with
  | None -> turns, None
  | Some count ->
    let turns =
      if count = 1 then Open_turns.remove start turns
      else Open_turns.add start (count - 1) turns
    in
    turns, Some start
;;

(* A pending key may predate our first mark. At the first new start,
   recover open keys once, without replaying old counts or results.
   Incomplete history cannot establish that an unnumbered start is alone. *)
let recover_open_turns m ~before =
  let finish history open_turns = Ok { m with history; open_turns } in
  if before > max_slice_bytes then finish Incomplete m.open_turns
  else
    with_marked_record m (fun ic _ ->
      let rec read history open_turns =
        let byte_offset = pos_in ic in
        if byte_offset = before then finish history open_turns
        else if byte_offset > before then finish Incomplete open_turns
        else match In_channel.input_line ic with
          | None -> finish Incomplete open_turns
          | Some "" -> read history open_turns
          | Some line ->
            (match decode_record ~byte_offset line with
             | Ok (Prompt_started (key, _)) -> read history (add_start open_turns key)
             | Ok (Turn_ended (key, _)) -> read history (fst (close_start open_turns key))
             | Ok (Compaction _ | Other_event) -> read history open_turns
             | Error _ -> read Incomplete open_turns)
      in
      read Recovered Open_turns.empty)
;;

(* Each start needs an ending, even after its RPC has stopped waiting.
   A numbered start owns its exact key. An unnumbered one needs to be
   the only open turn for this agent for its entire lifetime. *)
let begin_turn m record ~byte_offset key text =
  (* Rows for another agent cannot consume a pending main submission,
     even with identical input. Keep unnamed starts for overlap checks. *)
  let m, eligible =
    match key.agent with
    | Some "main" -> attribute_start m ~byte_offset text
    | Some _ | None -> m, false
  in
  let awaiting_end =
    if eligible then
      let ambiguous =
        (m.history <> Recovered && Option.is_none key.turn) || already_open key m.open_turns
      in
      if ambiguous then None else Some key
    else match m.awaiting_end with
      | Some current when overlaps current key -> None
      | waiting -> waiting
  in
  let open_turns = add_start m.open_turns key in
  { m with open_turns; awaiting_end },
  { record with starts = record.starts + 1; turn_end = if eligible then None else record.turn_end }
;;

let end_turn m record key ending =
  let open_turns, closed = close_start m.open_turns key in
  match m.awaiting_end, closed with
  | Some target, Some start when target = start ->
    { m with open_turns; awaiting_end = None }, { record with turn_end = Some ending }
  | _ -> { m with open_turns }, record
;;

(* A completion can be flushed after the prompt that observed the
   application. Only a new start or a gap in attribution breaks that pair. *)
let compaction_step application = function
  | Began | Unattributed -> No_application, Unconfirmed
  | Installed -> Awaiting_completion, Applied 1
  | Completed ->
    (match application with
     | Awaiting_completion -> No_application, No_compactions
     | No_application -> No_application, Unconfirmed)
;;

let read_prompt m =
  let* start, slice = read_slice m in
  let* m, record =
    List.fold_left
      (fun acc (byte_offset, line) ->
         let* (m, record) as state = acc in
         if line = ""
         then Ok state
         else (
           let* event = decode_record ~byte_offset line in
           match event with
           | Prompt_started (key, text) ->
             let* m =
               if m.history = Unchecked
               then recover_open_turns m ~before:byte_offset
               else Ok m
             in
             Ok (begin_turn m record ~byte_offset key text)
           (* Kimi can apply a summary during the next prompt. The earlier
              start can invalidate retention but only the apply counts. *)
           | Compaction event ->
             let application, observed = compaction_step m.application event in
             let compactions = combine_compactions record.compactions observed in
             Ok ({ m with application }, { record with compactions })
           | Turn_ended (key, turn_end) -> Ok (end_turn m record key turn_end)
           | Other_event -> Ok state))
      (Ok (m, { starts = 0; compactions = No_compactions; turn_end = None }))
      (complete_lines ~start ~offset:m.offset slice)
  in
  Ok (record, next_mark m ~start slice)
;;
