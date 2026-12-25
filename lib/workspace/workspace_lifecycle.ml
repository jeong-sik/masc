(** Workspace Lifecycle - Agent session binding operations.

    Extracted from Workspace module. Handles agent entry and re-entry,
    including nickname resolution, dedup and metadata. *)

open Masc_domain
open Workspace_utils
open Workspace_state
open Workspace_broadcast
open Workspace_identity

(** Bounded snapshot of a corrupt agent JSON file for error diagnostics.
    Reads at most 200 bytes to avoid OOM on large/corrupt files. A file that
    cannot be read says why, apart from a file that is empty. *)
let agent_parse_error_snapshot ~agent_name ~agent_file =
  let head_fields =
    match
      In_channel.with_open_text agent_file (fun ic ->
        let buf = Bytes.create 200 in
        let n = In_channel.input ic buf 0 200 in
        Bytes.sub_string buf 0 n)
    with
    | "" -> [ ("raw_head", `Null) ]
    | raw_head -> [ ("raw_head", `String raw_head) ]
    | exception Sys_error detail ->
      [ ("raw_head", `Null); ("raw_head_read_error", `String detail) ]
  in
  `Assoc
    (("agent_name", `String agent_name)
     :: ("agent_file", `String agent_file)
     :: head_fields)

(** Bind agent session - with auto-generated nickname and metadata *)
let bind_session config ~agent_name ?(agent_type_override=None) ~capabilities
    ?(pid=None) ?(hostname=None) ?(tty=None)
    ?(parent_task=None) ?(keeper_name=None) ?(keeper_id=None) () =
  ensure_initialized config;

  (* Determine whether [agent_name] is a stable nickname or an agent type. *)
  let agent_type = match agent_type_override with
    | Some t -> t
    | None ->
        (* Check if agent_name looks like a nickname (has dashes) *)
        if Nickname.is_generated_nickname agent_name then
          Option.value (Nickname.extract_agent_type agent_name) ~default:agent_name
        else
          agent_name  (* Legacy: agent_name is the type *)
  in

  (* Reuse existing nickname for same agent_type if already bound,
     otherwise generate a new one. This prevents identity drift when
     the same agent_name binds multiple times within a session. *)
  let nickname =
    if Nickname.is_generated_nickname agent_name then
      agent_name  (* Already a nickname, use as-is *)
    else begin
      let dir = agents_dir config in
      let prefix = safe_filename agent_type ^ "-" in
      (* Backend-aware: the bare [Sys.readdir] scan saw only the local
         mirror, so a Memory-backend workspace never found the existing
         record and minted a fresh nickname per session.
         [list_dir] is total — missing dir reads as []. *)
      let existing =
        list_dir config dir
        |> List.find_opt (fun f ->
             Filename.check_suffix f ".json"
             && String.length f > String.length prefix
             && String.starts_with f ~prefix)
        |> Option.map (fun f -> Filename.chop_suffix f ".json")
      in
      match existing with
      | Some nick -> nick  (* Reuse existing nickname for this agent_type *)
      | None -> Nickname.generate agent_type
    end
  in

  (* Dedup: if agent already has a session, update last_seen and return early *)
  let agent_file_dedup = Filename.concat (agents_dir config) (safe_filename nickname ^ ".json") in
  let already_bound = path_exists config agent_file_dedup in
  if already_bound then begin
    (* The record is read and rewritten under its lock, as a heartbeat does,
       so neither overwrites the other's status. *)
    (match with_file_lock config agent_file_dedup (fun () ->
       match read_agent config agent_file_dedup with
       | Error e -> Error e
       | Ok existing_agent ->
         let new_meta : agent_meta = {
           session_id =
             (match existing_agent.meta with
              | Some m -> m.session_id
              | None -> generate_session_id ());
           agent_type;
           pid;
           hostname = (match hostname with Some h -> Some h | None -> get_hostname ());
           tty = (match tty with Some t -> Some t | None -> get_tty ());
           parent_task;
           keeper_name;
           keeper_id;
         } in
         let updated = { (agent_with_task existing_agent existing_agent.current_task) with
           last_seen = now_iso ();
           capabilities;
           meta = Some new_meta;
         } in
         Ok (Workspace_agent_record.write config agent_file_dedup
               ~previous:(Some existing_agent) updated)) with
     | Ok () -> ()
     | Error e ->
         let snapshot =
           agent_parse_error_snapshot ~agent_name:nickname
             ~agent_file:agent_file_dedup
         in
         Log.Workspace.warn
           ~diagnostic_kind:Log.Agent_decode_failure
           "agent session bind: invalid agent JSON for %s: %s | snapshot=%s"
           nickname e (Yojson.Safe.to_string snapshot));
    Printf.sprintf "%s already bound in the namespace (last_seen updated)" nickname
  end else begin
    (* Collect metadata *)
  let session_id = generate_session_id () in
  let meta : agent_meta = {
    session_id;
    agent_type;
    pid;
    hostname = (match hostname with Some h -> Some h | None -> get_hostname ());
    tty = (match tty with Some t -> Some t | None -> get_tty ());
    parent_task;
    keeper_name;
    keeper_id;
  } in

  let agent_file = Filename.concat (agents_dir config) (safe_filename nickname ^ ".json") in
  let agent = {
    id = None;
    name = nickname;
    agent_type;
    status = Active;
    capabilities;
    current_task = None;
    session_bound_at = now_iso ();
    last_seen = now_iso ();
    meta = Some meta;
  } in
  (* Write to filesystem — agent state is short-term workspace data. *)
  Workspace_agent_record.write config agent_file ~previous:None agent;

  (* Update state *)
  let _state = update_state config (fun s ->
    let agents = nickname :: (List.filter ((<>) nickname) s.active_agents) in
    { s with active_agents = agents }
  ) in

  (* Broadcast session binding *)
  broadcast ~audience:System_record config ~from_agent:nickname
    ~msg_type:Msg_session_bound
    ~content:(Printf.sprintf "%s bound the namespace session" nickname)
  |> Result.iter_error (fun error ->
       Log.Workspace.error
         "agent session bound but its broadcast was not persisted agent=%s detail=%s"
         nickname
         (broadcast_error_to_string error));

  (* Log event with metadata *)
  log_event config (`Assoc [
    ("type", `String "agent_session_bound");
    ("agent", `String nickname);
    ("agent_type", `String agent_type);
    ("session_id", `String session_id);
    ("capabilities", `List (List.map (fun s -> `String s) capabilities));
    ("ts", `String (now_iso ()));
  ]);
  (Atomic.get Workspace_hooks.observe_agent_session_bound_fn) config ~agent_id:nickname
    ~details:
      (`Assoc
        [
          ("agent_type", `String agent_type);
          ("session_id", `String session_id);
          ( "capabilities",
            `List (List.map (fun s -> `String s) capabilities) );
        ]);

  Printf.sprintf "%s session bound\n  Nickname: %s\n  Type: %s\n  Session: %s"
    nickname nickname agent_type session_id
  end
