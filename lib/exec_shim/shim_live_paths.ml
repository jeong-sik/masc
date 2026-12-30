type links =
  | Links of string list
  | Closed of string
  | Exited

type proc =
  { pids : unit -> int list
  ; owner : int -> int option
  ; parent_and_session : int -> (int * int) option
  ; links : int -> links
  }

let root_uid = 0

(* Search permission for group and others. *)
let shared_search_bits = 0o011

let entry pid name = Printf.sprintf "/proc/%d/%s" pid name

(* A process that exits while it is read answers ENOENT, or ESRCH when the
   read began before it was reaped. *)
let while_it_lives read =
  match read () with
  | value -> Some value
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ESRCH), _, _) -> None

let read_text path =
  let fd = Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
      let chunk = Bytes.create 4096 in
      let text = Buffer.create 512 in
      let rec go () =
        match Unix.read fd chunk 0 (Bytes.length chunk) with
        | 0 -> Buffer.contents text
        | n ->
          Buffer.add_subbytes text chunk 0 n;
          go ()
      in
      go ())

(* A process chooses its command name, parentheses included. The kernel's own
   fields start after the last ")": state, parent, process group, session. *)
let parent_and_session_of_stat text =
  match String.rindex_opt text ')' with
  | None -> None
  | Some close ->
    (match
       String.sub text (close + 1) (String.length text - close - 1)
       |> String.trim |> String.split_on_char ' '
     with
     | _state :: parent :: _group :: session :: _ ->
       (match int_of_string_opt parent, int_of_string_opt session with
        | Some parent, Some session -> Some (parent, session)
        | None, _ | _, None -> None)
     | _ -> None)

let read_links pid =
  let follow name = while_it_lives (fun () -> Unix.readlink (entry pid name)) in
  match
    while_it_lives (fun () ->
      let descriptors =
        Sys.readdir (entry pid "fd") |> Array.to_list
        |> List.map (fun descriptor -> "fd/" ^ descriptor)
      in
      List.filter_map follow ("cwd" :: "exe" :: descriptors))
  with
  | Some links -> Links links
  | None -> Exited
  | exception Unix.Unix_error (error, _, _) -> Closed (Unix.error_message error)
  | exception Sys_error message ->
    (* [Sys.readdir] names no error code. *)
    if Sys.file_exists (Printf.sprintf "/proc/%d" pid) then Closed message else Exited

let linux =
  { pids =
      (fun () -> Sys.readdir "/proc" |> Array.to_list |> List.filter_map int_of_string_opt)
  ; owner =
      (fun pid ->
        while_it_lives (fun () -> (Unix.stat (Printf.sprintf "/proc/%d" pid)).Unix.st_uid))
  ; parent_and_session =
      (fun pid ->
        Option.bind
          (while_it_lives (fun () -> read_text (entry pid "stat")))
          parent_and_session_of_stat)
  ; links = read_links
  }

(* A session's id is the PID of its leader, and the kernel hands that PID to no
   other process while the session has a member. Without a leader (it exited,
   or the id is 0 because it lives in another PID namespace) the answer is no. *)
let in_a_session_root_leads ~proc session =
  match proc.owner session with
  | Some uid -> uid = root_uid
  | None -> false

let belongs_to_the_connection ~proc ~me pid =
  match proc.parent_and_session pid with
  | None -> false
  | Some (parent, session) ->
    in_a_session_root_leads ~proc session
    || (proc.owner parent = Some me
        &&
        match proc.parent_and_session parent with
        | Some (_, session) -> in_a_session_root_leads ~proc session
        | None -> false)

let below ~proc ~me ~self ~root ~root_mode =
  let prefix = root ^ "/" in
  let only_mine = root_mode land shared_search_bits = 0 in
  let rec go found = function
    | [] -> Ok (List.sort_uniq String.compare found)
    | pid :: rest when pid = self -> go found rest
    | pid :: rest ->
      (match proc.owner pid with
       | None -> go found rest
       | Some owner when only_mine && owner <> me -> go found rest
       | Some owner ->
         (match proc.links pid with
          | Exited -> go found rest
          | Links links ->
            go (List.rev_append (List.filter (String.starts_with ~prefix) links) found) rest
          | Closed _ when owner = me && belongs_to_the_connection ~proc ~me pid -> go found rest
          (* It exited since: its parent or its session's leader went first. *)
          | Closed _ when Option.is_none (proc.owner pid) -> go found rest
          | Closed reason when owner = me -> Error (Printf.sprintf "process %d: %s" pid reason)
          | Closed reason ->
            Error
              (Printf.sprintf
                 "process %d: %s; %s has mode %04o, so another user's process can be inside \
                  it; rerun masc-exec-ssh-bootstrap for this Keeper or chmod go-rwx it"
                 pid reason root root_mode)))
  in
  go [] (proc.pids ())

(* Linux MAX_ARG_STRLEN on 4 KiB pages: exec refuses a longer NAME=value. *)
let longest_environment_entry = 131_072

let environment ~root =
  let name = Exec_ssh_protocol.live_paths_env_name in
  let render answer = Yojson.Safe.to_string (`Assoc [ answer ]) in
  let unreadable reason = render ("unreadable", `String reason) in
  let value =
    match
      let root = Unix.realpath root in
      below ~proc:linux ~me:(Unix.geteuid ()) ~self:(Unix.getpid ()) ~root
        ~root_mode:((Unix.stat root).Unix.st_perm land 0o7777)
    with
    | Ok paths ->
      let value = render ("paths", `List (List.map (fun path -> `String path) paths)) in
      if String.length name + String.length value + 2 > longest_environment_entry
      then
        unreadable
          (Printf.sprintf "%d paths in use are more than one environment entry holds"
             (List.length paths))
      else value
    | Error reason -> unreadable reason
    | exception Unix.Unix_error (error, call, path) ->
      unreadable (Printf.sprintf "%s %s: %s" call path (Unix.error_message error))
    | exception Sys_error message -> unreadable message
  in
  name, value
