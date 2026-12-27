open Result.Syntax
module Call = Lane_addon_call_context

type mark = { property : string; max_bytes : int }

(* Every word that masc adds to JSON Schema begins with this. *)
let family = "x-io.github.jeong-sik/masc."
let largest = Tool_blob_store.max_served_bytes

let mark_of property words =
  match
    List.filter (fun (key, _) -> String.equal key Call.stored_file_marker) words, List.assoc_opt "type" words
  with
  | [], _ -> Ok None
  | [ _, `Assoc [ "max_bytes", `Int max_bytes ] ], Some (`String "string")
    when 1 <= max_bytes && max_bytes <= largest -> Ok (Some { property; max_bytes })
  | _ :: _, _ ->
      Error (Printf.sprintf {|%s: %s goes on a string, as {"max_bytes": N} with N from 1 to %d|}
        property Call.stored_file_marker largest)

let rec unknown_word : Yojson.Safe.t -> string option = function
  | `Assoc fields -> List.find_map (fun (key, value) ->
      if String.starts_with ~prefix:family key then Some key else unknown_word value) fields
  | `List values -> List.find_map unknown_word values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> None

let take_marks properties =
  List.fold_right (fun (property, shape) rest ->
    let* marks, properties = rest in
    match shape with
    | `Assoc words ->
        let+ mark = mark_of property words in
        Option.to_list mark @ marks,
        (property, `Assoc (List.remove_assoc Call.stored_file_marker words)) :: properties
    | _ -> Ok (marks, (property, shape) :: properties)) properties (Ok ([], []))

let of_input_schema schema =
  let* unmarked = Call.webhook_input_schema schema in
  match Option.value unmarked ~default:schema with
  | `Assoc fields ->
      let* marks, fields = match List.assoc_opt "properties" fields with
        | Some (`Assoc properties) ->
            let+ marks, properties = take_marks properties in
            marks, List.map (function
              | "properties", _ -> "properties", `Assoc properties
              | field -> field) fields
        | Some _ | None -> Ok ([], fields) in
      (* A package may export a tool under the name of the effects port. The
         port's mark is known here and says nothing of that tool. *)
      (match unknown_word (`Assoc (List.remove_assoc Call.effects_marker fields)) with
       | None -> Ok (marks, `Assoc fields)
       | Some word -> Error ("this host does not know " ^ word ^ " in this place"))
  | other -> Ok ([], other)

type refusal =
  | No_reference of string
  | Not_kept
  | Pushed_out
  | Not_yours
  | Too_large of { name : string; bytes : int }
  | Unreadable of string

let refuse { property; max_bytes } reference refusal =
  let rejected why = Call.Rejected (Printf.sprintf "%s: %s" property why) in
  match refusal with
  | No_reference detail -> rejected (Printf.sprintf
      "this is not the id of a stored file: %s. Send the sha256 of a tool result or of a finished download, or the id \
       of an attachment. A download that is still running has no sha256 yet." detail)
  | Not_kept -> rejected (Printf.sprintf
      "masc has no file %s. One that nothing mentions any more is deleted after two days. Make it again and send what \
       names it then." reference)
  | Pushed_out -> rejected (Printf.sprintf
      "%s was dropped when newer temporary files needed the room. Make or attach it again, and send this call right \
       after that." reference)
  | Not_yours -> rejected (Printf.sprintf
      "%s is a file of another Keeper. It opens to you when that Keeper posts it." reference)
  | Too_large { name; bytes } -> rejected (Printf.sprintf
      "%s has %d bytes, and at most %d can be sent here." name bytes max_bytes)
  | Unreadable detail ->
      (* What the store says names folders of this machine. That is for the log. *)
      Log.Misc.error "Lane Add-on: the stored file %s cannot be read: %s" reference detail;
      Call.Unavailable (Printf.sprintf
        "%s: masc cannot read %s now. Send the same call again. If that does not help, tell the operator: the log says \
         why." property reference)

type found =
  | Kept of { sha256 : Agent_core_sha256.t; bytes : int }
  | Attached of Attachment_store.meta

let letters_of_a_short_name = 12
let short sha256 = String.sub (Agent_core_sha256.to_hex sha256) 0 letters_of_a_short_name

let name = function
  | Kept { sha256; bytes = (_ : int) } -> short sha256
  | Attached { Attachment_store.filename = Some name; _ } -> name
  | Attached { Attachment_store.filename = None; sha256; _ } -> Attachment_store.id_prefix ^ short sha256

let size = function
  | Kept { bytes; sha256 = (_ : Agent_core_sha256.t) } -> bytes
  | Attached meta -> meta.Attachment_store.bytes

let attachment store ~keeper sha256 =
  let unreadable error = Error (Unreadable (Attachment_store.get_error_to_string error)) in
  match Attachment_store.get_meta_by_sha256 store ~sha256 with
  | Error error -> unreadable error
  | Ok None -> Error (if Attachment_store.evicted_marker_exists store ~sha256 then Pushed_out else Not_kept)
  | Ok (Some meta) ->
      (match Attachment_store.readable_by store ~readers:[keeper] meta with
       | Ok true -> Ok (Attached meta)
       | Ok false -> Error Not_yours
       | Error error -> unreadable error)

(* The store of tool results and downloads keeps no owner: whoever knows the
   sha256 reads the file. An attachment has one, also when only its sha256 is
   given. *)
let look_up ~base_path ~keeper reference =
  let store = Attachment_store.create ~base_path in
  match Attachment_store.parse_id reference, Attachment_store.parse_id_or_sha256 reference with
  | (Ok _ | Error _), Error detail -> Error (No_reference detail)
  | Ok sha256, Ok _ -> attachment store ~keeper sha256
  | Error _, Ok sha256 ->
      (match Tool_blob_store.blob_status (Tool_blob_store.create ~base_path) ~sha256 with
       | Present { bytes; modified_at = (_ : float) } -> Ok (Kept { sha256; bytes })
       | Absent -> attachment store ~keeper sha256
       | Not_regular (_ : Unix.file_kind) -> Error (Unreadable "it is not a regular file")
       | Stat_failed detail -> Error (Unreadable detail))

type named = { mark : mark; reference : string; found : found }

(* The marked arguments of a call, as they were sent. *)
let sent marks = function
  | `Assoc given -> List.filter_map (fun mark ->
      Option.map (fun value -> mark, value) (List.assoc_opt mark.property given)) marks
  | _ -> []

let find ~base_path ~keeper (mark, value) =
  match value with
  | `String reference ->
      let found =
        let* found = look_up ~base_path ~keeper reference in
        let bytes = size found in
        if bytes <= mark.max_bytes then Ok found else Error (Too_large { name = name found; bytes }) in
      Result.map (fun found -> { mark; reference; found }) found
      |> Result.map_error (refuse mark reference)
  | _ -> Error (Call.Rejected (mark.property ^ ": the id of a stored file is text."))

let read ~base_path { mark; reference; found } =
  let bytes = match found with
    | Kept { sha256; bytes = (_ : int) } ->
        Tool_blob_store.fetch_bounded (Tool_blob_store.create ~base_path) ~sha256 ~max_bytes:mark.max_bytes
        |> Result.map_error Tool_blob_store.fetch_error_to_string
    | Attached meta ->
        Attachment_store.get_bytes_by_sha256 (Attachment_store.create ~base_path) ~sha256:meta.sha256
        |> Result.map_error Attachment_store.get_error_to_string in
  match bytes with
  | Error detail -> Error (refuse mark reference (Unreadable detail))
  | Ok None -> Error (refuse mark reference Not_kept)
  | Ok (Some bytes) ->
      let content = match found with
        | Attached meta -> meta.content
        | Kept _ -> Attachment_store.(match sniff_mime bytes with
            | Some mime -> Known mime
            | None -> Opaque_binary) in
      Ok (reference, { Call.mime_type = Attachment_store.mime_type_of_content content; bytes })

(* Two arguments can name the same file. It is read once, and sent once. *)
let each_file_once named =
  List.fold_left (fun kept one ->
    if List.exists (fun { reference; _ } -> String.equal reference one.reference) kept then kept else one :: kept)
    [] named
  |> List.rev

type reader =
  principal:Call.principal -> mark list -> Yojson.Safe.t -> (Call.sent_files, Call.host_refusal) result

let reader ~base_path ~principal marks arguments =
  match sent marks arguments, principal with
  | [], _ -> Ok Call.no_files
  | _ :: _, (Call.Authenticated_agent _ | Host_actor _ | Operator | Anonymous) ->
      Error (Call.Rejected "Only a Keeper can send a stored file.")
  | (_ :: _ as sent), Keeper keeper ->
      Systhread_host.run ~label:"addon-stored-file" (fun () ->
        let* named = Masc_result_list.map (find ~base_path ~keeper) sent in
        let+ files = Masc_result_list.map (read ~base_path) (each_file_once named) in
        Call.files_to_send files)

let no_reader ~principal:(_ : Call.principal) marks arguments =
  match sent marks arguments with
  | [] -> Ok Call.no_files
  | _ :: _ -> Error (Call.Unavailable "This worker cannot be handed a stored file.")

let text = function
  | Call.Rejected why | Unavailable why | Activity_disabled why | Activity_unobserved why -> why

let shown ~base_path ~keeper_name ~schema arguments =
  let* marks, (_ : Yojson.Safe.t) = of_input_schema schema in
  match arguments, sent marks arguments with
  | `Assoc given, (_ :: _ as sent) ->
      Systhread_host.run ~label:"addon-stored-file-look-up" (fun () ->
        let+ named = Masc_result_list.map (find ~base_path ~keeper:keeper_name) sent |> Result.map_error text in
        let stands_in = List.map (fun { mark; found; reference = (_ : string) } ->
          mark.property, `String (Printf.sprintf "%s (%d bytes)" (name found) (size found))) named in
        `Assoc (List.map (fun (key, value) ->
          key, Option.value (List.assoc_opt key stands_in) ~default:value) given))
  | _, ([] | _ :: _) -> Ok arguments
