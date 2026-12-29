module Store = Lane_addon_store
module Types = Lane_addon_types
type subscription = {
  keeper_name : string;
  run_id : string;
  installation_id : string;
  output_id : string;
  wake : bool;
}
type wake_candidate = {
  subscription : subscription;
  instance_id : string;
  after_sequence : int;
  latest_sequence : int;
}
let compare_subscription (a : subscription) (b : subscription) =
  let c = String.compare a.keeper_name b.keeper_name in
  if c <> 0 then c
  else
    let c = String.compare a.run_id b.run_id in
    if c <> 0 then c
    else
      let c = String.compare a.installation_id b.installation_id in
      if c <> 0 then c else String.compare a.output_id b.output_id
let same_subscription_row (a : subscription) (b : subscription) =
  compare_subscription a b = 0 && Bool.equal a.wake b.wake
type operation = Inspect | Save | Read | Acknowledge
type publication = Durable | Unconfirmed of string
type error =
  | Policy_rejected of string
  | Request_rejected of string
  | Authorization_unread of string
let error_to_string = function
  | Policy_rejected message | Request_rejected message | Authorization_unread message -> message
let request_error result =
  Result.map_error (fun message -> Request_rejected message) result
(* What a reader sends: nothing, or the receipt of the observation it acknowledges. *)
type reader_request = Reading | Acknowledging of Yojson.Safe.t
open Result.Syntax
let mutex = Mutex.create ()
(* Order: Keeper intake, publication, schedule ledger. A save releases
   publication before it invokes its observer, which enters the intake.
   Turn readers never wait for schedule I/O under [mutex]. *)
let publication = Cross_context_mutex.create ()
let protect f = try f () with
  | Sys_error error -> Error error
  | Unix.Unix_error (error,fn,_) -> Error (fn ^ ": " ^ Unix.error_message error)
  | Yojson.Json_error error -> Error error
let protect_error f = try f () with
  | Sys_error error -> Error (Request_rejected error)
  | Unix.Unix_error (error,fn,_) -> Error (Request_rejected (fn ^ ": " ^ Unix.error_message error))
  | Yojson.Json_error error -> Error (Request_rejected error)
let object_ = function `Assoc fields -> Ok fields | _ -> Error "expected object"
let field key json = let* fields = object_ json in
  match List.assoc_opt key fields with Some value -> Ok value | None -> Error ("missing " ^ key)
let text = function `String value when String.trim value<>"" -> Ok value | _ -> Error "expected non-blank text"
let integer = function `Int value when value>=0 -> Ok value | _ -> Error "expected nonnegative sequence"
let get key parse json = let* value = field key json in parse value
let rec array parse = function
  | `List [] -> Ok []
  | `List (value::rest) -> let* value = parse value in let* rest = array parse (`List rest) in Ok (value::rest)
  | _ -> Error "expected array"
let save_observer : (config:Workspace.config -> unit) option Atomic.t = Atomic.make None
let install_save_observer fn = Atomic.set save_observer (Some fn)
let notify_save_observer ~config =
  match Atomic.get save_observer with
  | None -> ()
  | Some fn ->
    (try fn ~config with
     | Eio.Cancel.Cancelled _ as exn ->
       let bt = Printexc.get_raw_backtrace () in
       Printexc.raise_with_backtrace exn bt
     | exn ->
       Log.Misc.warn "Lane subscription save observer failed: %s" (Printexc.to_string exn))
let identity_json s = `Assoc ["keeper_name",`String s.keeper_name;"run_id",`String s.run_id;
  "installation_id",`String s.installation_id;"output_id",`String s.output_id]
let json s = `Assoc ["keeper_name",`String s.keeper_name;"run_id",`String s.run_id;
  "installation_id",`String s.installation_id;"output_id",`String s.output_id;
  "wake",`Bool s.wake]
let decode_identity value =
  let* _ = Json_decode_fields.object_fields ~context:"subscription identity"
    ~required:["keeper_name";"run_id";"installation_id";"output_id"] value in
  let* keeper_name = get "keeper_name" text value in let* run_id = get "run_id" text value in
  let* installation_id = get "installation_id" text value in let* output_id = get "output_id" text value in
  Ok {keeper_name;run_id;installation_id;output_id;wake=false}
let decode value =
  let* fields = Json_decode_fields.object_fields ~context:"subscription"
    ~required:["keeper_name";"run_id";"installation_id";"output_id"] ~optional:["wake"] value in
  let* keeper_name = get "keeper_name" text value in let* run_id = get "run_id" text value in
  let* installation_id = get "installation_id" text value in let* output_id = get "output_id" text value in
  let* wake = match List.assoc_opt "wake" fields with
    | None -> Ok false
    | Some (`Bool b) -> Ok b
    | Some _ -> Error "expected boolean wake" in
  Ok {keeper_name;run_id;installation_id;output_id;wake}
let root config = Store.directory ~masc_dir:(Workspace.masc_dir config)
let filename = "lane-subscriptions.toml"
let config_path config =
  let resolution = Config_dir_resolver.resolve_for_base_path ~base_path:config.Workspace.base_path in
  Filename.concat resolution.config_root.path filename
let load config =
  let* bytes = Store.read_retained_record_bytes (config_path config) in
  match bytes with
  | None -> Ok ([],None)
  | Some bytes ->
      let* document = Otoml.Parser.from_string_result bytes in
      let* rows = match document with
        | Otoml.TomlTable ["subscriptions",(Otoml.TomlArray rows | Otoml.TomlTableArray rows)] -> Ok rows
        | Otoml.TomlTable _ | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
        | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
        | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
        | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ->
            Error "subscription TOML requires only subscriptions array" in
      let parse = function
        | Otoml.TomlTable fields | Otoml.TomlInlineTable fields ->
            let rec pairs = function [] -> Ok []
              | ("wake",Otoml.TomlBoolean value)::rest -> let* rest=pairs rest in Ok (("wake",`Bool value)::rest)
              | (key,Otoml.TomlString value)::rest -> let* rest=pairs rest in Ok ((key,`String value)::rest)
              | (_,(Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
                   | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
                   | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _
                   | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _))::_ ->
                  Error "subscription fields must be strings (or boolean wake)" in
            let* fields = pairs fields in decode (`Assoc fields)
        | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
        | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
        | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> Error "subscription requires table" in
      let rec loop = function [] -> Ok [] | row::rest -> let* row=parse row in let* rest=loop rest in Ok(row::rest) in
      let* rows = loop rows in
      if List.length rows<>List.length (List.sort_uniq compare_subscription rows)
      then Error "duplicate subscription" else Ok (rows,Some (Agent_core_sha256.digest_string bytes))
let publish replace path bytes =
  Fs_compat.mkdir_p (Filename.dirname path);
  match replace path bytes with
  | Ok () -> Ok Durable
  | Error (failure : Fs_compat.atomic_replace_failure) ->
      match failure.exception_ with
      | Eio.Cancel.Cancelled _ -> Printexc.raise_with_backtrace failure.exception_ failure.backtrace
      | _ ->
          let detail = Fs_compat.atomic_replace_failure_to_string failure in
          match failure.stage with
          | Before_rename -> Error (Request_rejected detail)
          | After_rename -> Ok (Unconfirmed detail)
let key s = Agent_core_sha256.hex (Yojson.Safe.to_string (identity_json s))
let cursors_directory = "subscriptions"
let cursor_path config s = Filename.concat (Filename.concat (root config) cursors_directory) (key s ^ ".json")
let is_cursor_filename name =
  Filename.check_suffix name ".json"
  &&
  let stem = Filename.chop_suffix name ".json" in
  String_util.is_lowercase_sha256_hex stem
let prune_unreferenced_cursors config rows =
  let sub_dir = Filename.concat (root config) cursors_directory in
  match Unix.lstat sub_dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | exception Unix.Unix_error (err, fn, _) ->
    Log.Misc.warn "Lane subscription cursor GC skipped (%s: %s)" fn (Unix.error_message err)
  | stat ->
    (match stat.Unix.st_kind with
     | Unix.S_DIR ->
       (match Sys.readdir sub_dir with
        | exception Sys_error detail ->
          Log.Misc.warn "Lane subscription cursor GC readdir failed: %s" detail
        | exception Unix.Unix_error (err, fn, _) ->
          Log.Misc.warn "Lane subscription cursor GC readdir failed (%s: %s)" fn (Unix.error_message err)
        | entries ->
          let active = List.map (fun s -> key s ^ ".json") rows in
          Array.iter
            (fun name ->
               if is_cursor_filename name && not (List.mem name active)
               then (
                 let path = Filename.concat sub_dir name in
                 match Unix.lstat path with
                 | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
                 | exception Unix.Unix_error (err, fn, _) ->
                   Log.Misc.warn
                     "Lane subscription cursor GC lstat failed for %s (%s: %s)"
                     path fn (Unix.error_message err)
                 | entry_stat ->
                   (match entry_stat.Unix.st_kind with
                    | Unix.S_REG ->
                      (try Unix.unlink path with
                       | Unix.Unix_error (Unix.ENOENT, _, _) -> ()
                       | Unix.Unix_error (err, fn, _) ->
                         Log.Misc.warn
                           "Lane subscription cursor GC unlink failed for %s (%s: %s)"
                           path fn (Unix.error_message err))
                    | Unix.S_DIR | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
                      ())))
            entries)
     | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> ())
type subscription_io = {
  replace_file : string -> string -> (unit, Fs_compat.atomic_replace_failure) result;
  sync_file : Unix.file_descr -> unit;
  sync_parent : Unix.file_descr -> unit;
}
let real_io = {replace_file=Fs_compat.save_file_atomic_strict_staged;
  sync_file=Unix.fsync;sync_parent=Unix.fsync}
type cursor = {instance_id:string;sequence:int;receipt:Yojson.Safe.t}
type cursor_verification = Visible | Sync_cursor
let cursor_payload s bytes =
  let value=Yojson.Safe.from_string bytes in
  let* _ = Json_decode_fields.object_fields ~context:"subscription cursor"
    ~required:["subscription";"instance_id";"sequence";"output_sha256"] value in
  let* owner = get "subscription" decode_identity value in
  let* () = if compare_subscription owner s = 0 then Ok () else Error "cursor belongs to another subscription" in
  let* instance_id = get "instance_id" text value in let* sequence = get "sequence" integer value in
  let* () = if sequence>0 then Ok () else Error "cursor requires an acknowledged positive sequence" in
  let* digest = get "output_sha256" text value in
  let* () = if String_util.is_lowercase_sha256_hex digest
    then Ok () else Error "cursor output SHA-256 is invalid" in
  Ok {instance_id;sequence;receipt=value}
let bytes_from_fd fd stat =
  let buffer=Bytes.create stat.Unix.st_size in
  let rec read offset =
    if offset=Bytes.length buffer then Ok () else
    match Unix.read fd buffer offset (Bytes.length buffer-offset) with
    | 0 -> Error "cursor changed during its read"
    | count -> read (offset+count)
    | exception Unix.Unix_error (Unix.EINTR,_,_) -> read offset in
  let* ()=read 0 in
  let extra=Bytes.create 1 in
  if Unix.read fd extra 0 1<>0 then Error "cursor grew during its read"
  else Ok (Bytes.to_string buffer)
let cursor ~io ~verification config s =
  let path=cursor_path config s in
  let present=try let _=Unix.lstat path in true with
    | Unix.Unix_error (Unix.ENOENT,_,_) -> false in
  if not present then Ok None else
  Store.with_read_fd path (fun fd ->
    let stat=Unix.fstat fd in
    let* ()=if stat.Unix.st_kind=Unix.S_REG then Ok () else Error "cursor is not a regular file" in
    let* bytes=bytes_from_fd fd stat in
    let* cursor=cursor_payload s bytes in
    let parent=Filename.dirname path in
    Store.with_read_fd parent (fun parent_fd ->
      let parent_stat=Unix.fstat parent_fd in
      let* ()=if parent_stat.Unix.st_kind=Unix.S_DIR then Ok () else Error "cursor parent is not a directory" in
      (match verification with
       | Visible -> ()
       | Sync_cursor -> io.sync_file fd;io.sync_parent parent_fd);
      ignore (Unix.lseek fd 0 Unix.SEEK_SET : int);
      let* verified_bytes=bytes_from_fd fd stat in
      let* ()=if verified_bytes=bytes then Ok () else Error "cursor bytes changed during durability verification" in
      let* ()=if Store.same_file stat (Unix.stat path) && Store.same_file parent_stat (Unix.stat parent)
        then Ok () else Error "cursor or parent changed during durability verification" in
      Ok (Some cursor)))
let select_subscription ~caller args subscriptions =
  let* run_id = get "run_id" text args in
  let* installation_id = get "installation_id" text args in
  let* output_id = get "output_id" text args in
  match List.find_opt (fun s -> s.keeper_name=caller && s.run_id=run_id
    && s.installation_id=installation_id && s.output_id=output_id) subscriptions with
  | Some s -> Ok s | None -> Error "caller has no matching subscription"
let refused refusal =
  let message = Keeper_access.refusal_to_string refusal in
  match refusal with
  | Keeper_access.Denied (_ : Keeper_access.denial) -> Policy_rejected message
  | Keeper_access.Unjudged (_ : Authz_zone.uncertain) -> Authorization_unread message
let denied denial = refused (Keeper_access.Denied denial)
let judge_sub_keeper ~caller ~scope raw_keeper =
  match Keeper_id.Keeper_name.of_string raw_keeper with
  | Error _ -> Error (denied Keeper_access.Denied_access)
  | Ok keeper_name ->
    Keeper_access.judge_named_keeper
      ~caller
      ~scope
      ~allow_unregistered_for_admin:true
      ~keeper:(Keeper_id.Keeper_name.to_string keeper_name)
    |> Result.map_error refused
(* [Ok false] is a refusal. An access that nobody could judge is an error: as a
   refusal it would make a list without the row, or withdraw a wake that is
   still wanted. *)
let sub_readable ~caller raw_keeper =
  match judge_sub_keeper ~caller ~scope:Keeper_access_scope.Private_read raw_keeper with
  | Ok () -> Ok true
  | Error (Policy_rejected (_ : string)) -> Ok false
  | Error ((Authorization_unread (_ : string) | Request_rejected (_ : string)) as unread) ->
    Error unread
let rec filter_map_ok f = function
  | [] -> Ok []
  | item::rest ->
    let* kept = f item in
    let* rest = filter_map_ok f rest in
    Ok (match kept with Some value -> value::rest | None -> rest)
(* A caller the authorization records give no access, or an error while the
   records themselves cannot be trusted. *)
let without_access ~none =
  match Keeper_access.refusal_without_judgment () with
  | Keeper_access.Denied (_ : Keeper_access.denial) -> Ok none
  | Keeper_access.Unjudged (_ : Authz_zone.uncertain) as unread -> Error (refused unread)
(* Who the Keeper of a subscription is in its own turn, when that turn may read
   the Keeper. *)
let own_turn_reader s =
  match Keeper_access.caller_of_keeper_turn s.keeper_name with
  | Keeper_access.Unresolved_turn
  | Keeper_access.Slack_linked_person (_ : Authz_types.User_id.t) -> without_access ~none:None
  | ( Keeper_access.Caller (_ : Auth_gate.authenticated)
    | Keeper_access.Person_keeper_turn (_ : Authz_types.Engine_name.t)
    | Keeper_access.Operator_keeper_turn ) as caller ->
    let* readable = sub_readable ~caller s.keeper_name in
    Ok (if readable then Some caller else None)
let readable_by_own_turn subscriptions =
  filter_map_ok (fun s -> own_turn_reader s |> Result.map (Option.map (fun caller -> s, caller)))
    subscriptions
  |> Result.map_error error_to_string
let with_wake_choice ~config ~subscription_key apply =
  Cross_context_mutex.with_durable_lock publication (fun () ->
    let* active = Eio_guard.run_in_systhread ~label:"lane-subscription-admit" (fun () ->
      protect (fun () ->
        let* rows, _ = load config in
        match List.find_opt (fun s -> s.wake && String.equal (key s) subscription_key) rows with
        | None -> Ok false
        | Some s ->
            let* reader = own_turn_reader s |> Result.map_error error_to_string in
            Ok (Option.is_some reader))) in
    Ok (apply ~active))

let mem_sub target list =
  List.exists (fun item -> compare_subscription item target = 0) list
(* Index one snapshot for every subscription. The instance index includes
   hidden and manual workers and other installations, so duplicate identities
   cannot be made unique by choosing a run or a reader. *)
module Producers = struct
  type t = {
    instances : (string, Yojson.Safe.t) Hashtbl.t;
    installations : ((string * string), string) Hashtbl.t;
    unavailable : ((string * string), unit) Hashtbl.t;
  }
  let empty () = {
    instances = Hashtbl.create 16;
    installations = Hashtbl.create 16;
    unavailable = Hashtbl.create 0;
  }
  let unattributed =
    "A retained binding could not be attributed to one installation. Ask the operator to check configuration.issues in masc_lane_inspect."

  let load store =
    let* reading = Store.read_bindings store in
    let index = empty () in
    let* () = Masc_result_list.iter (fun value ->
      let* instance, address = Lane_addon_retained_binding.subscription_identity value |> Result.map_error (fun _ -> unattributed) in
      Hashtbl.add index.instances instance value;
      Option.iter (fun key -> Hashtbl.add index.installations key instance) address;
      Ok ()) reading.readable in
    let* () = Masc_result_list.iter (fun (issue : Store.unreadable_binding) ->
      (* The store keeps contents only for a matching file. The declaration
         must also be identifiable before we can isolate a bad sequence. *)
      let located =
        let* value = Option.to_result ~none:issue.detail issue.contents in
        let* id, address = Lane_addon_retained_binding.subscription_identity value in
        let* key = Option.to_result ~none:issue.detail address in
        Ok (key, id, value) in
      match located with
      | Error _ -> Error unattributed
      | Ok (key, id, value) ->
          Hashtbl.add index.instances id value;
          Hashtbl.replace index.unavailable key ();
          Ok ()) reading.unreadable in
    Ok index

  let readable index ~keeper_caller ~access s =
    let key = s.run_id, s.installation_id in
    if Hashtbl.mem index.unavailable key then Error "subscribed installation unavailable"
    else
      let rec collect acc = function
        | [] -> Ok acc
        | instance :: rest ->
            match Hashtbl.find_all index.instances instance with
            | [value] as bindings ->
                let authorized = Lane_addon_retained_binding.authorize_retained_read
                  ~keeper_caller ~bindings ~access value in
                (* A denied worker is invisible. If we cannot decide who
                   may read it, we cannot choose a different live owner. *)
                (match authorized with
                 | Ok () ->
                     (* Once the address and reader are known, an ambiguous
                        phase or sequence affects only this installation. *)
                     let* fields = object_ value in
                     let* () = Lane_addon_json.unique fields in
                     collect (value :: acc) rest
                 | Error (Lane_addon_operation.Policy_rejected _ | Request_rejected _) -> collect acc rest
                 | Error (Authorization_unread _ | Runtime_failed _) -> Error "subscribed installation unavailable")
            | [] | _ :: _ :: _ -> Error "subscribed installation unavailable"
      in
      collect [] (Hashtbl.find_all index.installations key)
end
let producer ~keeper_caller ~access bindings s =
  let rec live = function
    | [] -> Ok []
    | value::rest ->
        let* phase = field "phase" value in
        let* phase = Types.phase_of_json phase in
        let* rest = live rest in
        match phase with
        | Types.Attached | Types.Observing | Types.Failed _ -> Ok (value::rest)
        | Types.Detached | Types.Detaching -> Ok rest in
  let* readable = Producers.readable bindings ~keeper_caller ~access s in
  let* candidates = live readable in
  match candidates with
  | [value] ->
      let* instance = get "instance_id" text value in
      let* sequence = get "observation_seq" integer value in
      let* package = field "package" value in
      let* outputs = field "outputs" package in
      let* selection = field s.output_id outputs in
      let* selection = Types.output_selection_of_json selection in
      let* max_bytes = Result.bind (object_ value) Store.binding_reply_limit in
      Ok (instance,sequence,selection,max_bytes)
  | [] -> Error "subscribed installation unavailable"
  | _ -> Error "subscribed installation has multiple owners"
let notice ~io ~keeper_caller ~access config bindings s =
  match producer ~keeper_caller ~access bindings s,protect (fun () -> cursor ~io ~verification:Sync_cursor config s) with
  | Ok (instance,latest,_,_),Ok prior ->
      let after,replaced = match prior with
        | None -> 0,false | Some prior when prior.instance_id=instance -> prior.sequence,false
        | Some _ -> 0,true in
      if after>latest then Error "subscription cursor exceeds retained producer sequence"
      else Ok (`Assoc ["subscription",json s;"instance_id",`String instance;
        "after_sequence",`Int after;"latest_sequence",`Int latest;"new_observations",`Bool (latest>after);
        "replaced",`Bool replaced])
  | Error error,_ | _,Error error -> Error error

let reader_state s resolve =
  match protect resolve with
  | Ok value -> value
  | Error detail -> `Assoc ["subscription",json s;"unavailable",`String detail]

let observe_with ~io ~config ~keeper_name =
  Eio_guard.run_in_systhread ~label:"lane-subscription-observe" (fun () ->
  protect (fun () -> Mutex.protect mutex (fun () ->
  let* subscriptions,_ = load config in
  let subscriptions = List.filter (fun s -> s.keeper_name=keeper_name) subscriptions in
  let* bindings = match subscriptions with
    | [] -> Ok (Producers.empty ())
    | _ -> Producers.load (Store.of_config config) in
  let keeper_caller = Keeper_access.caller_of_keeper_turn keeper_name in
  let notices = List.map (fun s -> reader_state s (fun () ->
    notice ~io ~keeper_caller ~access:(Lane_addon_sources.Keeper keeper_name) config bindings s)) subscriptions in
  Ok (`List (List.filter (fun json -> match json with
    | `Assoc fields -> List.mem_assoc "unavailable" fields || List.assoc_opt "new_observations" fields=Some (`Bool true)
    | _ -> false) notices)))))
module Subscriptions = Map.Make (struct
  type t = subscription
  let compare = compare_subscription
end)
(* What was compared for one subscription: observations [first] to [last] of
   the instance select the same rows, and [next_differs] when the one after
   them selects others. [first] is 0 before the first acknowledgement, which
   counts as no rows. A stored observation is never rewritten, so this stays
   true. *)
type same_rows = {
  instance : string;
  selection : Types.output_selection;
  first : int;
  last : int;
  next_differs : bool;
}
(* By store root, and in memory only: a server that starts attaches new
   instances, whose observations nobody compared yet. *)
let compared : (string, same_rows Subscriptions.t) Hashtbl.t = Hashtbl.create 1
let compared_mutex = Mutex.create ()
(* Whether an unread observation selects other rows than the acknowledged one,
   and what is compared so far. A change is still unread when a later
   observation returns to the acknowledged rows. The unread observations are
   read in order from the first one that [known] leaves out. An acknowledgement
   between [first] and [last] keeps [known], since that observation has the
   rows of the others. An observation that cannot be read back wakes the
   Keeper, and that is not kept, so the next check reads it again. *)
let rows_changed ~store ~selection ~max_bytes ~known (c : wake_candidate) =
  let rows sequence =
    Store.read_visible_observation ~instance_id:c.instance_id ~seq:sequence ~max_bytes store
    |> Result.map (fun (output : Types.output) -> output.rows)
    |> Result.map_error (Printf.sprintf "observation %d: %s" sequence) in
  let acknowledged = lazy (if c.after_sequence = 0 then Ok [] else rows c.after_sequence) in
  let differs sequence =
    let* committed = Lazy.force acknowledged in
    let* observed = rows sequence in
    let next = Types.renumbered_rows ~instance_id:c.instance_id
      ~from:sequence ~seq:c.after_sequence observed in
    Ok (Types.changed_outputs ~instance_id:c.instance_id
      [c.subscription.output_id,selection] ~committed ~next <> []) in
  let rec compare_unread same =
    if same.last >= c.latest_sequence then (false, same)
    else if same.next_differs then (true, same)
    else match differs (same.last + 1) with
      | Ok false -> compare_unread { same with last = same.last + 1 }
      | Ok true -> true, { same with next_differs = true }
      | Error detail ->
        Log.Misc.warn
          "Lane subscription wakes without comparing rows keeper=%s installation=%s output=%s: %s"
          c.subscription.keeper_name c.subscription.installation_id c.subscription.output_id detail;
        true, same in
  compare_unread (match known with
    | Some same when String.equal same.instance c.instance_id && same.selection = selection
        && same.first <= c.after_sequence && c.after_sequence <= same.last -> same
    | Some _ | None -> { instance = c.instance_id; selection; first = c.after_sequence;
        last = c.after_sequence; next_differs = false })
let unread_wake_candidates_with ~io ~config =
  Eio_guard.run_in_systhread ~label:"lane-subscription-wake-candidates" (fun () ->
  protect (fun () ->
  let store = Store.of_config config in
  let* unread = Mutex.protect mutex (fun () ->
  let* subscriptions,_ = load config in
  let wake_subs = List.filter (fun s -> s.wake) subscriptions in
  match wake_subs with
  | [] -> Ok []
  | _ ->
    let* bindings = Producers.load store in
    let* readable = readable_by_own_turn wake_subs in
    Ok (List.filter_map (fun (s, keeper_caller) ->
      match
        producer ~keeper_caller ~access:(Lane_addon_sources.Keeper s.keeper_name) bindings s,
        protect (fun () -> cursor ~io ~verification:Sync_cursor config s)
      with
      | Ok (instance_id, latest_sequence, selection, max_bytes), Ok prior ->
        let after_sequence = match prior with
          | Some prior when prior.instance_id = instance_id -> prior.sequence
          | Some _ | None -> 0 in
        if latest_sequence > after_sequence then
          Some ({ subscription = s; instance_id; after_sequence; latest_sequence }, selection, max_bytes)
        else None
      | Ok _, Error detail | Error _, Error detail ->
        Log.Misc.warn
          "Lane subscription wake cursor unreadable keeper=%s installation=%s output=%s: %s"
          s.keeper_name s.installation_id s.output_id detail;
        None
      | Error _, Ok _ -> None) readable)) in
  (* A stored observation is never rewritten, so rows are compared after
     [mutex] is released: the start of every Keeper turn waits for it. Neither
     lock is held during a read, so checks can overlap. The last one to end
     replaces what the others kept, and what is lost by that is compared once
     more. *)
  let root = Store.root store in
  let known = Mutex.protect compared_mutex (fun () -> Hashtbl.find_opt compared root)
    |> Option.value ~default:Subscriptions.empty in
  let changed, kept = List.fold_left (fun (changed, kept) (candidate, selection, max_bytes) ->
    let subscription = candidate.subscription in
    let differs, same = rows_changed ~store ~selection ~max_bytes
      ~known:(Subscriptions.find_opt subscription known) candidate in
    (if differs then candidate :: changed else changed), Subscriptions.add subscription same kept)
    ([], Subscriptions.empty) unread in
  Mutex.protect compared_mutex (fun () -> Hashtbl.replace compared root kept);
  Ok (List.rev changed)))
let unread_wake_candidates ~config = unread_wake_candidates_with ~io:real_io ~config
let active_wake_subscription_keys ~config =
  Eio_guard.run_in_systhread ~label:"lane-subscription-active-wake-keys" (fun () ->
  protect (fun () -> Mutex.protect mutex (fun () ->
  let* subscriptions, _ = load config in
  let* readable = readable_by_own_turn (List.filter (fun s -> s.wake) subscriptions) in
  Ok (List.map (fun (s, (_ : Keeper_access.caller)) -> key s) readable))))
(* No mutex: the file is replaced by rename ([write]), so one read sees one
   whole saved file, and nothing here touches a cursor. *)
let configured ~config =
  Eio_guard.run_in_systhread ~label:"lane-subscription-configured" (fun () ->
  protect (fun () -> Result.map fst (load config)))
let render = function
  | Error _ -> Some "Lane subscriptions unavailable; inspect their configuration."
  | Ok (`List []) -> None
  | Ok (`List _ as json) -> Some ("Subscribed Lane observation references. " ^
      "Use masc_lane_updates with operation=read for the next retained observation; " ^
      "acknowledge its receipt only after reading. No source bodies are included here.\n" ^ Yojson.Safe.to_string json)
  | Ok _ -> Some "Lane subscription discovery returned an invalid envelope."
(* The rows the caller may see. *)
let visible_subscriptions ~keeper_caller ~access ~caller subscriptions =
  let of_keeper keeper = List.filter (fun s -> String.equal s.keeper_name keeper) subscriptions in
  let readable =
    filter_map_ok (fun s ->
      let* readable = sub_readable ~caller:keeper_caller s.keeper_name in
      Ok (if readable then Some s else None))
  in
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.Test_operator_access ->
    (match access with
     | Lane_addon_sources.Operator_configuration -> Ok subscriptions
     | Keeper keeper when String.equal keeper caller -> Ok (of_keeper keeper)
     | Keeper _ | Unauthenticated -> Ok [])
  | Runtime_account_access.No_keeper_access -> Ok []
  | Runtime_account_access.Multi_account_zone _ ->
    (match keeper_caller with
     | Keeper_access.Unresolved_turn
     | Keeper_access.Slack_linked_person (_ : Authz_types.User_id.t) -> without_access ~none:[]
     | Keeper_access.Caller (_ : Auth_gate.authenticated) -> readable subscriptions
     | Keeper_access.Person_keeper_turn (_ : Authz_types.Engine_name.t)
     | Keeper_access.Operator_keeper_turn ->
       (match access with
        | Lane_addon_sources.Keeper keeper when not (String.equal keeper caller) -> Ok []
        | Lane_addon_sources.Keeper keeper -> readable (of_keeper keeper)
        | Lane_addon_sources.Operator_configuration
        | Lane_addon_sources.Unauthenticated -> readable subscriptions))
let configuration_snapshot ~io ~keeper_caller ~access config ~visible:subscriptions revision published =
  let bindings = match subscriptions with [] -> Ok (Producers.empty ())
    | _ -> Producers.load (Store.of_config config) in
  let reader_states = List.map (fun s -> reader_state s (fun () ->
    let* bindings = bindings in notice ~io ~keeper_caller ~access config bindings s)) subscriptions in
  let write = match published with
    | None -> []
    | Some durability ->
        let status, detail = match durability with
          | Durable -> "durable", `Null
          | Unconfirmed detail -> "unconfirmed", `String detail in
        ["write", `Assoc ["published", `Bool true; "durability", `String status; "detail", detail]] in
  `Assoc (write @ ["source_path",`String (config_path config);
    "source_revision",(match revision with None->`Null|Some value->`String (Agent_core_sha256.to_hex value));
    "subscriptions",`List (List.map json subscriptions);"reader_states",`List reader_states])

let dispatch_with ~io ?(access=Lane_addon_sources.Unauthenticated) ~keeper_caller ~config ~caller ~operation args =
  let execute () =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
  Eio_guard.run_in_systhread ~label:"lane-subscription-dispatch" (fun () ->
  protect_error (fun () -> Mutex.protect mutex (fun () ->
  let* subscriptions,revision = load config |> request_error in
  (* Read and Acknowledge differ in the fields they accept and in whether the
     request carries a receipt. The rest is shared. *)
  let reader ~scope ~required ~request =
    let* _=Json_decode_fields.object_fields ~context:"subscription reader request" ~required args |> request_error in
    let* s =
      match Runtime_account_access.keeper_access_environment () with
      | Runtime_account_access.Test_operator_access ->
        let* () =
          match access with
          | Lane_addon_sources.Operator_configuration -> Ok ()
          | Keeper keeper when String.equal keeper caller -> Ok ()
          | Keeper _ | Unauthenticated ->
            Error (Request_rejected "Authenticated subscription owner required")
        in
        select_subscription ~caller args subscriptions |> request_error
      | Runtime_account_access.No_keeper_access ->
        Error (denied Keeper_access.Denied_access)
      | Runtime_account_access.Multi_account_zone _ ->
        let select_for_human_or_operator () =
          let* run_id = get "run_id" text args |> request_error in
          let* installation_id = get "installation_id" text args |> request_error in
          let* output_id = get "output_id" text args |> request_error in
          let matches =
            List.filter
              (fun s ->
                String.equal s.run_id run_id
                && String.equal s.installation_id installation_id
                && String.equal s.output_id output_id)
              subscriptions
          in
          match matches with
          | [] -> Error (Request_rejected "caller has no matching subscription")
          | [ s ] ->
            let* () = judge_sub_keeper ~caller:keeper_caller ~scope s.keeper_name in
            Ok s
          | _ :: _ :: _ ->
            let allowed, errors =
              List.fold_left
                (fun (ok_acc, err_acc) s ->
                  match judge_sub_keeper ~caller:keeper_caller ~scope s.keeper_name with
                  | Ok () -> s :: ok_acc, err_acc
                  | Error detail -> ok_acc, detail :: err_acc)
                ([], [])
                matches
            in
            (match List.rev allowed, List.rev errors with
             | [ s ], _ -> Ok s
             | [], first_err :: _ -> Error first_err
             | [], [] -> Error (denied Keeper_access.Denied_access)
             | _ :: _ :: _, _ ->
               Error (Request_rejected "matching subscription is ambiguous across Keepers"))
        in
        (match keeper_caller with
         | Keeper_access.Unresolved_turn
         | Keeper_access.Slack_linked_person (_ : Authz_types.User_id.t) ->
           Error (refused (Keeper_access.refusal_without_judgment ()))
         | Keeper_access.Caller (_ : Auth_gate.authenticated) ->
           select_for_human_or_operator ()
         | Keeper_access.Person_keeper_turn (_ : Authz_types.Engine_name.t)
         | Keeper_access.Operator_keeper_turn ->
           (match access with
            | Lane_addon_sources.Keeper keeper when not (String.equal keeper caller) ->
              Error (Request_rejected "Authenticated subscription owner required")
            | Lane_addon_sources.Keeper keeper ->
              let* () = judge_sub_keeper ~caller:keeper_caller ~scope keeper in
              select_subscription ~caller:keeper args subscriptions |> request_error
            | Lane_addon_sources.Operator_configuration
            | Lane_addon_sources.Unauthenticated ->
              select_for_human_or_operator ()))
    in
    let store=Store.of_config config in
    let* bindings=Producers.load store |> request_error in
    let* instance,latest,selection,max_bytes=
      producer ~keeper_caller ~access bindings s |> request_error in
    let* prior=cursor ~io ~verification:Sync_cursor config s |> request_error in
    let after=match prior with Some prior when prior.instance_id=instance -> prior.sequence | _ -> 0 in
    let* request=request () in
    let equal a b=Yojson.Safe.sort a=Yojson.Safe.sort b in
    let retry=match request,prior with
      | Acknowledging supplied,Some prior when prior.instance_id=instance && equal prior.receipt supplied -> Some prior
      | (Reading | Acknowledging _),_ -> None in
    let* sequence=match retry with
      | Some prior when prior.sequence<=latest -> Ok prior.sequence
      | Some _ -> Error (Request_rejected "subscription cursor exceeds retained producer sequence")
      | None when after>latest -> Error (Request_rejected "subscription cursor exceeds retained producer sequence")
      | None when after=latest -> Error (Request_rejected "no unread completed observation")
      | None -> Ok (after+1) in
    let* output=Store.read_observation ~instance_id:instance ~seq:sequence ~max_bytes store |> request_error in
    let selected=Types.select_output ~instance_id:instance selection output in
    let receipt=`Assoc ["subscription",identity_json s;"instance_id",`String instance;"sequence",`Int sequence;
      "output_sha256",`String (Agent_core_sha256.hex (Yojson.Safe.to_string (Types.output_to_json output)))] in
    let acknowledged ()=Ok (`Assoc ["acknowledged",`Bool true;"receipt",receipt],None) in
    match request with
    | Reading -> Ok (`Assoc ["receipt",receipt;"output",Types.output_to_json selected;
        "complete",`Bool (List.for_all (fun (c:Types.coverage)->c.complete) output.coverage)],
        Some (s.installation_id,s.output_id))
    | Acknowledging supplied ->
        if not (equal supplied receipt) then Error (Request_rejected "receipt no longer identifies the next unread observation")
        else if Option.is_some retry then acknowledged ()
        else (
          let path=cursor_path config s in
          Fs_compat.mkdir_p (Filename.dirname path);
          match io.replace_file path (Yojson.Safe.to_string receipt) with
          | Ok () -> acknowledged ()
          | Error failure ->
            match failure.Fs_compat.stage with
            | Fs_compat.Before_rename ->
              (match failure.exception_ with
               | Eio.Cancel.Cancelled _ -> Printexc.raise_with_backtrace failure.exception_ failure.backtrace
               | _ -> Error (Request_rejected (Fs_compat.atomic_replace_failure_to_string failure)))
            | Fs_compat.After_rename ->
              let verification_error=match protect (fun () -> cursor ~io ~verification:Visible config s) with
                | Ok (Some visible) when equal visible.receipt receipt -> None
                | Ok (Some _) | Ok None -> Some "published cursor does not identify the proposed acknowledgement"
                | Error detail -> Some detail in
              (match failure.exception_ with
               | Eio.Cancel.Cancelled _ -> Printexc.raise_with_backtrace failure.exception_ failure.backtrace
               | _ ->
                 let detail=Fs_compat.atomic_replace_failure_to_string failure in
                 let detail=match verification_error with None -> detail
                   | Some error -> detail ^ "; publication verification: " ^ error in
                 Ok (`Assoc ["acknowledged",`Bool false;"published",`Bool true;
                   "durability",`String "unconfirmed";"receipt",receipt;
                   "detail",`String detail],None)))
  in
  let reading response = Result.map (fun value -> value, None) response in
  match operation with
  | Inspect -> let* _=Json_decode_fields.object_fields ~context:"subscription inspection" ~required:[] args |> request_error in
      let* visible = visible_subscriptions ~keeper_caller ~access ~caller subscriptions in
      Ok ((configuration_snapshot ~io ~keeper_caller ~access config ~visible revision None, None), None)
  | Save ->
      let* fields=Json_decode_fields.object_fields ~context:"subscription save" ~required:["subscriptions"]
        ~optional:["expected_source_revision"] args |> request_error in
      let* expected=(match List.assoc_opt "expected_source_revision" fields with
        | None | Some `Null -> Ok None
        | Some (`String text) ->
            Agent_core_sha256.of_hex text |> Result.map Option.some
            |> Result.map_error (fun error ->
              "expected_source_revision: " ^ Agent_core_sha256.hex_error_to_string error)
        | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
            Error "expected_source_revision must be a string or null") |> request_error in
      if not (Option.equal Agent_core_sha256.equal expected revision)
      then Error (Request_rejected "subscription configuration revision conflict") else
      let* rows=get "subscriptions" (array decode) args |> request_error in
      if List.length rows<>List.length (List.sort_uniq compare_subscription rows) then Error (Request_rejected "duplicate subscription") else
      let* rows =
        match Runtime_account_access.keeper_access_environment () with
        | Runtime_account_access.Test_operator_access ->
          (match access with
           | Lane_addon_sources.Operator_configuration -> Ok rows
           | Keeper keeper when String.equal keeper caller ->
               if List.for_all (fun s -> String.equal s.keeper_name keeper) rows then
                 Ok (List.filter (fun s -> not (String.equal s.keeper_name keeper)) subscriptions @ rows)
               else Error (Request_rejected "Keeper saves may contain only the caller's subscriptions")
           | Keeper _ | Unauthenticated -> Error (Request_rejected "Authenticated subscription owner required"))
        | Runtime_account_access.No_keeper_access ->
          Error (denied Keeper_access.Denied_access)
        | Runtime_account_access.Multi_account_zone _ ->
          let* () =
            match keeper_caller with
            | Keeper_access.Unresolved_turn | Keeper_access.Slack_linked_person _ ->
              Error (refused (Keeper_access.refusal_without_judgment ()))
            | Keeper_access.Caller _
            | Keeper_access.Person_keeper_turn _
            | Keeper_access.Operator_keeper_turn ->
              if
                Keeper_access.caller_lacks_own_keeper_pat
                  ~caller:keeper_caller
                  ~scope:Keeper_access_scope.Private_mutate
              then Error (denied Keeper_access.Denied_pat_lacks_own_keeper)
              else Ok ()
          in
          let save_with_diff () =
            let rec check_added = function
              | [] -> Ok ()
              | s :: rest ->
                let* readable = sub_readable ~caller:keeper_caller s.keeper_name in
                if readable && List.exists (same_subscription_row s) subscriptions
                then check_added rest
                else
                  let* () =
                    judge_sub_keeper
                      ~caller:keeper_caller
                      ~scope:Keeper_access_scope.Private_mutate
                      s.keeper_name
                  in
                  check_added rest
            in
            let* () = check_added rows in
            let rec partition_omitted preserved = function
              | [] -> Ok (List.rev preserved)
              | s :: rest when mem_sub s rows -> partition_omitted preserved rest
              | s :: rest ->
                let* readable = sub_readable ~caller:keeper_caller s.keeper_name in
                if readable
                then
                  let* () =
                    judge_sub_keeper
                      ~caller:keeper_caller
                      ~scope:Keeper_access_scope.Private_mutate
                      s.keeper_name
                  in
                  partition_omitted preserved rest
                else partition_omitted (s :: preserved) rest
            in
            let* preserved = partition_omitted [] subscriptions in
            Ok (preserved @ rows)
          in
          (match keeper_caller with
           | Keeper_access.Unresolved_turn
           | Keeper_access.Slack_linked_person (_ : Authz_types.User_id.t) ->
             Error (refused (Keeper_access.refusal_without_judgment ()))
           | Keeper_access.Caller (_ : Auth_gate.authenticated) ->
             save_with_diff ()
           | Keeper_access.Person_keeper_turn (_ : Authz_types.Engine_name.t)
           | Keeper_access.Operator_keeper_turn ->
             (match access with
              | Lane_addon_sources.Keeper keeper when String.equal keeper caller ->
                if List.for_all (fun s -> String.equal s.keeper_name keeper) rows
                then
                  let* () =
                    judge_sub_keeper
                      ~caller:keeper_caller ~scope:Keeper_access_scope.Private_mutate keeper
                  in
                  Ok (List.filter (fun s -> not (String.equal s.keeper_name keeper)) subscriptions @ rows)
                else Error (Request_rejected "Keeper saves may contain only the caller's subscriptions")
              | Lane_addon_sources.Keeper _ ->
                Error (Request_rejected "Authenticated subscription owner required")
              | Lane_addon_sources.Operator_configuration
              | Lane_addon_sources.Unauthenticated ->
                save_with_diff ()))
      in
      let string s=Otoml.Printer.to_string (Otoml.TomlString s) in
      let bytes=if rows=[] then "subscriptions = []\n" else String.concat "\n" (List.map (fun s ->
        String.concat "\n" ["[[subscriptions]]";"keeper_name = " ^ string s.keeper_name;
          "run_id = " ^ string s.run_id;"installation_id = " ^ string s.installation_id;
          "output_id = " ^ string s.output_id;
          "wake = " ^ (if s.wake then "true" else "false");""]) rows) in
      (* Before the write, so that an error still means nothing was saved. *)
      let* visible = visible_subscriptions ~keeper_caller ~access ~caller rows in
      let* status = publish io.replace_file (config_path config) bytes in
      (* Keep the old readers' evidence until the configuration removing them
         is durable. A later durable save owns the next pruning pass. *)
      (match status with Durable -> prune_unreferenced_cursors config rows | Unconfirmed _ -> ());
      let revision = Some (Agent_core_sha256.digest_string bytes) in
      let saved = Some status in
      Ok ((configuration_snapshot ~io ~keeper_caller ~access config ~visible revision saved, None), saved)
  | Read ->
      reader ~scope:Keeper_access_scope.Private_read
        ~required:["run_id";"installation_id";"output_id"] ~request:(fun () -> Ok Reading) |> reading
  | Acknowledge ->
      reader ~scope:Keeper_access_scope.Private_mutate
        ~required:["run_id";"installation_id";"output_id";"receipt"]
        ~request:(fun () ->
          field "receipt" args |> request_error |> Result.map (fun receipt -> Acknowledging receipt)) |> reading))))
  in
  let result = match operation with
    | Save -> Cross_context_mutex.with_durable_lock publication execute
    | Inspect | Read | Acknowledge -> execute () in
  (* On the calling fiber: the observer waits for a Keeper's intake, whose
     holder may need a worker of the pool. *)
  (match result with
   | Ok (_, Some _) -> notify_save_observer ~config
   | Ok (_, None) | Error _ -> ());
  result
let dispatch ?access ~keeper_caller ~config ~caller ~operation args =
  dispatch_with ~io:real_io ?access ~keeper_caller ~config ~caller ~operation args
  |> Result.map (fun ((response, _), _) -> response)
let add ~access ~keeper_caller ~config ~caller ~replaces subscription =
  let ask operation args = dispatch ~access ~keeper_caller ~config ~caller ~operation args in
  let* snapshot = ask Inspect (`Assoc []) in
  let* revision = field "source_revision" snapshot |> request_error in
  let* rows = get "subscriptions" (array decode) snapshot |> request_error in
  let there, others =
    List.partition (fun row -> String.equal (key row) (key subscription)) rows
  in
  if there <> Option.to_list replaces
  then Ok None
  else
    dispatch_with ~io:real_io ~access ~keeper_caller ~config ~caller ~operation:Save (`Assoc ["expected_source_revision", revision;
      "subscriptions", `List (List.map json (others @ [subscription]))])
    |> Result.map snd
let observe = observe_with ~io:real_io
let operation_of_args args = get "operation" (function
    | `String "inspect" -> Ok Inspect | `String "save" -> Ok Save
    | `String "read" -> Ok Read | `String "acknowledge" -> Ok Acknowledge
    | _ -> Error "unknown subscription operation") args
let handle_with ~io ?access ~keeper_caller ~config ~caller args =
  let* operation = operation_of_args args |> request_error in
  let* fields = object_ args |> request_error in
  dispatch_with ~io ?access ~keeper_caller ~config ~caller ~operation (`Assoc (List.remove_assoc "operation" fields))
  |> Result.map fst

let handle_attributed ?access ~keeper_caller ~config ~caller args =
  handle_with ~io:real_io ?access ~keeper_caller ~config ~caller args
let handle ?access ~keeper_caller ~config ~caller args =
  Result.map fst (handle_attributed ?access ~keeper_caller ~config ~caller args)
module For_testing = struct
  let handle ?access ~keeper_caller ~replace_file ~sync_file ~sync_parent ~config ~caller args =
    handle_with ~io:{replace_file;sync_file;sync_parent} ?access ~keeper_caller ~config ~caller args
    |> Result.map fst
  let observe ~sync_file ~sync_parent =
    observe_with ~io:{real_io with sync_file;sync_parent}
  let unread_wake_candidates ~sync_parent =
    unread_wake_candidates_with ~io:{real_io with sync_parent}
end
