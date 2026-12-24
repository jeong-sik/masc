type t =
  { dir : string
  ; host : unit ref
  }

let dir t = t.dir
let cli dir = Filename.concat dir "antigravity-cli"
let brain_dirname = "brain"
let conversations = [ brain_dirname; "conversations" ]
let brain dir = Filename.concat (cli dir) brain_dirname

(* As [Runtime_acp_host_folders.prepare_antigravity_gemini_dir] writes them. *)
let written_by_masc dir =
  Filename.concat dir "config"
  :: List.map
       (Filename.concat (cli dir))
       [ "settings.json"; "mcp"; "antigravity-oauth-token" ]
;;

(* The host that took each folder last. A host whose child was not reaped in
   time ends after the next one took the folder, and must not remove what was
   written for that one. *)
let last_host : (string, unit ref) Hashtbl.t = Hashtbl.create 16

(* Not [use_rw]: a removal that raises must not close the folder to every
   later host. *)
let lock = Eio.Mutex.create ()

let take dir =
  let host = ref () in
  Eio.Mutex.use_ro lock (fun () ->
    (* First: behind a link the removals below would take another folder's
       login. *)
    (match Unix.mkdir (cli dir) 0o700 with
     | () -> ()
     | exception Unix.Unix_error (Unix.EEXIST, _, _)
       when (Unix.lstat (cli dir)).Unix.st_kind = Unix.S_DIR -> ());
    List.iter Fs_compat.remove_tree (written_by_masc dir);
    Hashtbl.replace last_host dir host);
  { dir; host }
;;

(* None for a link: what it leads to is not this folder's. *)
let entries dir =
  match (Unix.lstat dir).Unix.st_kind = Unix.S_DIR with
  | true -> Sys.readdir dir |> Array.to_list |> List.map (Filename.concat dir)
  | false -> []
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> []
;;

let all_but_conversations dir =
  match
    let beside = List.filter (fun path -> not (String.equal path (cli dir))) (entries dir) in
    let inside =
      List.filter
        (fun path -> not (List.mem (Filename.basename path) conversations))
        (entries (cli dir))
    in
    beside @ inside
  with
  | paths -> paths
  | exception ((Sys_error _ | Unix.Unix_error _) as exn) ->
    Log.Runtime_agent.warn
      "the Antigravity folder %s cannot be listed: %s"
      dir
      (Printexc.to_string exn);
    written_by_masc dir
;;

let leave t remove =
  Eio.Cancel.protect (fun () ->
    Eio.Mutex.use_ro lock (fun () ->
      match Hashtbl.find_opt last_host t.dir with
      | Some host when host == t.host ->
        Hashtbl.remove last_host t.dir;
        remove (all_but_conversations t.dir)
      | Some _ | None -> remove []))
;;

let sweep dir =
  let left path =
    match Fs_compat.remove_tree path with
    | () -> None
    | exception ((Sys_error _ | Unix.Unix_error _) as exn) ->
      Some (path, Printexc.to_string exn)
  in
  Eio.Mutex.use_ro lock (fun () ->
    if Hashtbl.mem last_host dir
    then []
    else List.filter_map left (all_but_conversations dir))
;;
