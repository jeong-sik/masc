type kind = Claim | Conflict
type source = { id : string; kind : kind; text : string }
type summary = { source_ids : string list; text : string }
type publication = { keys : (string * string) list; text : string; contract : string }
type building =
  { target : (string * string) list
  ; remaining : source list
  ; text : string option
  ; contract : string
  }
type t = { published : publication option; building : building option }
type observation = Missing | Current of summary | Stale of summary
type key = string * string

(* A source beside its key, so a batch names its entries without hashing them
   again. *)
type entry = { key : key; source : source }
type batch =
  { state : t
  ; selected : entry list
  ; remaining : entry list
  ; input : Yojson.Safe.t
  ; rendered_prompt : string
  }
type preparation = Unchanged | Cleanup of t | Prepared of batch
type pass = { target : int; remaining : int }

let pass t =
  match t.building with
  | None -> None
  | Some b -> Some { target = List.length b.target; remaining = List.length b.remaining }

open Result.Syntax
let empty = { published = None; building = None }
let is_empty t = match t.published, t.building with
  | None, None -> true
  | Some _, _ | _, Some _ -> false
let nonblank value = String.trim value <> ""
let kind_name = function Claim -> "claim" | Conflict -> "conflict"
let source_json (source : source) = `Assoc
  ["id", `String source.id; "kind", `String (kind_name source.kind);
   "text", `String source.text]
let compare_source_key (id1, h1) (id2, h2) =
  let c = String.compare id1 id2 in
  if c <> 0 then c else String.compare h1 h2
let source_key source =
  source.id, Agent_core_sha256.(digest_string (Yojson.Safe.to_string (source_json source)) |> to_hex)
let entry source = { key = source_key source; source }
let keys_of entries = List.map (fun entry -> entry.key) entries |> List.sort_uniq compare_source_key
let source_keys sources = keys_of (List.map entry sources)
module Keys = Set.Make (struct type t = string * string let compare = compare_source_key end)
let subset left right = Keys.subset (Keys.of_list left) (Keys.of_list right)
let summary (publication : publication) =
  { source_ids = List.map fst publication.keys; text = publication.text }

let observe ~sources ~contract t =
  match sources, t.published with
  | [], _ -> Current { source_ids = []; text = "" }
  | _ :: _, None -> Missing
  | _ :: _, Some published ->
    if String.equal published.contract contract && source_keys sources = published.keys
    then Current (summary published)
    else Stale (summary published)

let input batch = batch.input
let rendered_prompt batch = batch.rendered_prompt
let selected_count batch = List.length batch.selected
let remaining_count (batch : batch) = List.length batch.remaining
let equal_key (id1, h1) (id2, h2) = String.equal id1 id2 && String.equal h1 h2
let selected_keys batch = List.map (fun entry -> entry.key) batch.selected
let prepared_state batch = batch.state

let validate_sources sources =
  let rec check seen = function
    | [] -> Ok ()
    | (source : source) :: rest ->
      if not (nonblank source.id && nonblank source.text)
      then Error "briefing sources require nonblank ids and text"
      else if Set_util.StringSet.mem source.id seen
      then Error ("briefing repeats source id: " ^ source.id)
      else check (Set_util.StringSet.add source.id seen) rest in
  check Set_util.StringSet.empty sources

let pass_is_current ~keys ~contract (building : building) =
  String.equal building.contract contract && subset building.target keys

let publishes ~keys ~contract t =
  match t.published with
  | None -> false
  | Some published -> String.equal published.contract contract && published.keys = keys

let needs_refresh ~sources ~contract t =
  match sources with
  | [] -> false
  | _ :: _ ->
    Result.is_error (validate_sources sources)
    || not (publishes ~keys:(source_keys sources) ~contract t)

let start_pass ~entries ~target ~contract (published : publication option) =
  let previous = match published with
    | Some previous when String.equal previous.contract contract
                         && subset previous.keys target -> Some previous
    | Some _ | None -> None in
  let previous_keys = match previous with
    | None -> Keys.empty | Some previous -> Keys.of_list previous.keys in
  { target
  ; remaining =
      List.filter_map
        (fun { key; source } -> if Keys.mem key previous_keys then None else Some source)
        entries
  ; text = Option.map (fun (previous : publication) -> previous.text) previous
  ; contract
  }

let model_input previous selected = `Assoc
  ["previous_summary", (match previous with None -> `Null | Some text -> `String text);
   "entries", `List (List.map (fun entry -> source_json entry.source) selected)]

let render_batch ~render ~state ~selected ~remaining =
  match state.building with
  | None -> Error "briefing batch has no active pass"
  | Some building ->
    (* A snapshot keeps neither the input nor the prompt; a restore builds both
       again from the pass and its selection. *)
    let input = model_input building.text selected in
    let* rendered_prompt = render input in
    Ok { state; selected; remaining; input; rendered_prompt }

let prepare ~sources ~contract ~render =
  let checked = validate_sources sources in
  let entries =
    List.sort (fun (a : source) b -> String.compare a.id b.id) sources |> List.map entry in
  let keys = keys_of entries in
  fun t ->
    let* () = checked in
    match entries, t.building with
    | [], _ -> Ok (if is_empty t then Unchanged else Cleanup empty)
    | _ :: _, Some _ when publishes ~keys ~contract t -> Ok (Cleanup { t with building = None })
    | _ :: _, None when publishes ~keys ~contract t -> Ok Unchanged
    | _ :: _, (Some _ | None) ->
      if not (nonblank contract) then Error "briefing contract must be nonblank"
      else
        let start published = start_pass ~entries ~target:keys ~contract published in
        let building = match t.building with
          | Some building when pass_is_current ~keys ~contract building -> building
          | Some _ -> start None
          | None -> start t.published in
        let state = { t with building = Some building } in
        let* batch =
          render_batch ~render ~state ~selected:(List.map entry building.remaining) ~remaining:[] in
        Ok (Prepared batch)

let select ~render batch ~count =
  let available = List.length batch.selected in
  if count < 1 || count > available
  then Error "a briefing batch selects between one and all of its entries"
  else if count = available then Ok batch
  else
    render_batch ~render ~state:batch.state ~selected:(List.take count batch.selected)
      ~remaining:(List.drop count batch.selected @ batch.remaining)

let narrow ~render batch =
  match batch.selected with
  | [] | [_] -> Ok None
  | _ :: _ :: _ ->
    (* Bisection after a walk the curator narrows on, not an estimated
       byte/token allowance. Both halves retain complete source entries. *)
    let* smaller = select ~render batch ~count:(List.length batch.selected / 2) in
    Ok (Some smaller)

let output_schema = `Assoc
  ["type", `String "object";
   "properties", `Assoc ["briefing", `Assoc ["type", `String "string"; "minLength", `Int 1]];
   "required", `List [`String "briefing"]; "additionalProperties", `Bool false]

let contract ~template =
  Agent_core_sha256.(digest_string
    (Yojson.Safe.to_string (`List [`String template; output_schema])) |> to_hex)

let exact_fields what names = function
  | `Assoc fields when List.sort String.compare (List.map fst fields) = List.sort String.compare names -> Ok fields
  | _ -> Error (what ^ " has unknown, missing, or repeated fields")
let string = function `String text when nonblank text -> Ok text | _ -> Error "briefing expects nonblank text"
let decode_output json =
  let* fields = exact_fields "briefing output" ["briefing"] json in
  string (List.assoc "briefing" fields)

let accept batch ~text =
  if not (nonblank text) then Error "briefing output must be nonblank"
  else match batch.state.building with
  | None -> Error "briefing batch has no active pass"
  | Some building ->
    if batch.remaining = [] then
      Ok { published = Some { keys = building.target; text; contract = building.contract }; building = None }
    else
      let remaining = List.map (fun entry -> entry.source) batch.remaining in
      Ok { batch.state with building = Some { building with remaining; text = Some text } }

(* State encoding retains only source identities and not-yet-consumed entries.
   Completed raw prose is represented by the model's semantic summary. *)
let keys_json keys = `List (List.map (fun (id, digest) ->
  `Assoc ["id", `String id; "sha256", `String digest]) keys)
let option_json encode = function None -> `Null | Some value -> encode value
let publication_json (p : publication) = `Assoc
  ["sources", keys_json p.keys; "text", `String p.text; "contract", `String p.contract]
let building_json (b : building) = `Assoc
  ["target", keys_json b.target; "remaining", `List (List.map source_json b.remaining);
   "text", option_json (fun text -> `String text) b.text; "contract", `String b.contract]
let to_json t = `Assoc
  ["schema", `String "workspace.memory.briefing.v1";
   "published", option_json publication_json t.published;
   "building", option_json building_json t.building]

let traverse decode rows =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | row :: rest -> let* value = decode row in loop (value :: acc) rest in
  loop [] rows
let array decode = function
  | `List values -> traverse decode values
  | _ -> Error "briefing state expects an array"
let option decode = function `Null -> Ok None | json -> Result.map Option.some (decode json)
let decode_source json =
  let* fields = exact_fields "briefing source" ["id"; "kind"; "text"] json in
  let* id = string (List.assoc "id" fields) in
  let* text = string (List.assoc "text" fields) in
  let* kind = match List.assoc "kind" fields with
    | `String "claim" -> Ok Claim | `String "conflict" -> Ok Conflict
    | _ -> Error "unknown briefing source kind" in
  Ok { id; kind; text }
let decode_keys json =
  let* keys = array (fun json ->
    let* fields = exact_fields "briefing source identity" ["id"; "sha256"] json in
    let* id = string (List.assoc "id" fields) in
    let* digest = string (List.assoc "sha256" fields) in
    if String.length digest <> 64 || not (String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) digest)
    then Error "briefing source identity is not a SHA256 digest"
    else Ok (id, digest)) json in
  let ids = List.map fst keys in
  if List.length ids <> List.length (List.sort_uniq String.compare ids)
  then Error "briefing state repeats a source id"
  else Ok (List.sort compare_source_key keys)
let decode_publication json =
  let* fields = exact_fields "briefing publication" ["sources"; "text"; "contract"] json in
  let* keys = decode_keys (List.assoc "sources" fields) in
  let* text = string (List.assoc "text" fields) in
  let* contract = string (List.assoc "contract" fields) in
  if keys = [] then Error "nonempty briefing publication has no sources"
  else Ok { keys; text; contract }
let decode_building json =
  let* fields = exact_fields "briefing pass" ["target"; "remaining"; "text"; "contract"] json in
  let* target = decode_keys (List.assoc "target" fields) in
  let* remaining = array decode_source (List.assoc "remaining" fields) in
  let* () = validate_sources remaining in
  let* text = option string (List.assoc "text" fields) in
  let* contract = string (List.assoc "contract" fields) in
  let remaining_keys = source_keys remaining in
  if remaining = [] || not (subset remaining_keys target)
  then Error "briefing pass must retain unconsumed entries from its target"
  else if (remaining_keys = target) <> Option.is_none text
  then Error "briefing pass summary does not match its consumed source boundary"
  else Ok { target; remaining; text; contract }
let of_json json =
  let* fields = exact_fields "briefing state" ["schema"; "published"; "building"] json in
  match List.assoc "schema" fields with
  | `String "workspace.memory.briefing.v1" ->
    let* published = option decode_publication (List.assoc "published" fields) in
    let* building = option decode_building (List.assoc "building" fields) in
    Ok { published; building }
  | _ -> Error "unknown workspace briefing schema"

let batch_schema = "workspace.memory.briefing-batch.v2"

(* The batch selects a prefix of the pass's unconsumed entries and leaves the
   rest, so the snapshot keeps that prefix length, not a second copy of them. *)
let batch_to_json batch = `Assoc
  ["schema", `String batch_schema;
   "state", to_json batch.state;
   "selected_count", `Int (List.length batch.selected)]

let batch_of_json ~render json =
  let* fields = exact_fields "briefing batch" ["schema"; "state"; "selected_count"] json in
  let* () = match List.assoc "schema" fields with
    | `String schema when String.equal schema batch_schema -> Ok ()
    | _ -> Error "unknown workspace briefing batch schema" in
  let* state = of_json (List.assoc "state" fields) in
  match state.building, List.assoc "selected_count" fields with
  | None, _ -> Error "briefing batch snapshot has no active pass"
  | Some building, `Int count when count >= 1 && count <= List.length building.remaining ->
    let entries = List.map entry building.remaining in
    render_batch ~render ~state ~selected:(List.take count entries)
      ~remaining:(List.drop count entries)
  | Some _, _ -> Error "briefing batch snapshot must select between one and all unconsumed entries"

let path ~directory = Filename.concat directory "briefing.json"
let io f =
  try f () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | File_lock_eio.Flock_timeout { caller; path; attempts } ->
    Error (Printf.sprintf "%s: flock timeout on %s after %d attempts" caller path attempts)
  | Unix.Unix_error (error, fn, arg) -> Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error))
  | Sys_error detail -> Error detail
  | Eio.Io _ as exn -> Error (Printexc.to_string exn)
let load_unlocked ~directory =
  match Fs_compat.load_file_opt (path ~directory) with
  | None -> Ok empty
  | Some text ->
    let* json = try Ok (Yojson.Safe.from_string text) with
      | Yojson.Json_error detail -> Error detail in
    of_json json
(* Lock-free atomic snapshot read: [save] writes via staged atomic rename, so
   readers never acquire a workspace-global flock. *)
let load ~directory = io (fun () ->
  if Sys.file_exists directory then
    load_unlocked ~directory
  else
    Ok empty)
let save_unlocked ~directory t =
  match Fs_compat.save_file_atomic_strict_staged (path ~directory) (Yojson.Safe.to_string (to_json t)) with
  | Ok () -> Ok ()
  | Error failure ->
    match failure.exception_ with
    | Eio.Cancel.Cancelled _ as exn -> Printexc.raise_with_backtrace exn failure.backtrace
    | _ -> Error (Fs_compat.atomic_replace_failure_to_string failure)
let save ~directory t = io (fun () ->
  Fs_compat.mkdir_p directory;
  let changed_directory = Fs_compat.realpath_lenient directory in
  Fun.protect
    ~finally:(fun () -> Workspace_memory_changed.written ~directory:changed_directory)
    (fun () -> File_lock_eio.with_lock (path ~directory) (fun () -> save_unlocked ~directory t)))
let update ~directory f = io (fun () ->
  Fs_compat.mkdir_p directory;
  let changed_directory = Fs_compat.realpath_lenient directory in
  let attempted_write = ref false in
  Fun.protect
    ~finally:(fun () ->
      if !attempted_write then Workspace_memory_changed.written ~directory:changed_directory)
    (fun () ->
       File_lock_eio.with_lock (path ~directory) (fun () ->
         let* current = load_unlocked ~directory in
         let* next = f current in
         let briefing_path = path ~directory in
         if Sys.file_exists briefing_path && Yojson.Safe.equal (to_json current) (to_json next) then
           Ok next
         else begin
           attempted_write := true;
           let* () = save_unlocked ~directory next in
           Ok next
         end)))
