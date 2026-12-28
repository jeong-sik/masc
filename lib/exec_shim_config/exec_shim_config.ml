(* See exec_shim_config.mli for the contract. *)

let default_base_path = "/usr/local/bin:/usr/bin:/bin"
let default_payload_path = String.split_on_char ':' default_base_path

type t =
  { remote_root : string
  ; env_allowlist : string list
  ; payload_path : string list
  ; env_file : string option
  ; scratch_root : string
  ; read_roots : string list
  ; write_roots : string list
  }

let keys =
  [ "remote_root"; "env_allowlist"; "path"; "env_file"; "scratch_root"; "read_roots"; "write_roots" ]

(* An absolute path as the kernel would resolve it without following links:
   repeated slashes and [.] collapse and [..] climbs. A declared root may not
   exist yet when the config is read, so nothing here touches the filesystem. *)
let lexical_path path =
  let rec fold acc = function
    | [] -> List.rev acc
    | ("" | ".") :: rest -> fold acc rest
    | ".." :: rest -> fold (match acc with [] -> [] | _ :: tail -> tail) rest
    | name :: rest -> fold (name :: acc) rest
  in
  "/" ^ String.concat "/" (fold [] (String.split_on_char '/' path))

(* Whether [path] is [ancestor] or lies beneath it; both are lexical. *)
let is_beneath ~ancestor ~path =
  path = ancestor || ancestor = "/" || String.starts_with ~prefix:(ancestor ^ "/") path

(* Whether [path] is one of [ancestors] or lies beneath one; lexical, as
   {!is_beneath} is. *)
let beneath_any ancestors path =
  let path = lexical_path path in
  List.exists (fun ancestor -> is_beneath ~ancestor:(lexical_path ancestor) ~path) ancestors

(* What an Effect box opens besides the request root and /tmp, read-only (RFC
   effect-mode-stays-inside-the-keeper-root D2). One list serves the box and
   the check below, so the two cannot disagree. *)
let system_read_roots =
  [ "/usr"; "/bin"; "/sbin"; "/lib"; "/lib64"; "/etc"; "/opt"; "/proc"; "/sys" ]

(* An error names the key or the line number and says what is wrong, never
   text from the file: a line or a value in the wrong place may be a secret.
   The one key an error prints is a known one, a fixed name. *)
let parse content =
  let open Result.Syntax in
  let err fmt = Printf.ksprintf (fun m -> Error m) fmt in
  (* A NUL byte ends a path where the kernel reads it, so a value with one
     could pass every check here and name another path there. *)
  let holds_nul value = String.contains value '\000' in
  let absolute_path key = function
    | "" -> err "%s must not be empty" key
    | value when holds_nul value -> err "%s must not hold a NUL byte" key
    | value when not (String.starts_with ~prefix:"/" value) ->
      err "%s must be an absolute path" key
    | value -> Ok value in
  (* A [:-]separated list of absolute directories: [path] replaces the
     payload PATH outright, [read_roots] and [write_roots] are the endpoint's
     granted roots (RFC effect-mode-stays-inside-the-keeper-root D2). A
     [path] entry has to be absolute and non-empty on its own: an empty entry
     would be the current directory to execvp, and a relative one would
     resolve against the payload cwd -- the jail's inside, the kind of lookup
     the fixed default exists to rule out. A granted root has to be absolute
     because the overlap check below is defined on absolute paths. The
     config is endpoint-resident, so it is the endpoint operator's statement,
     never the wire's. *)
  let path_list key value =
    match String.split_on_char ':' value with
    | [] | [ "" ] -> err "%s must name at least one directory" key
    | entries ->
      (match
         List.find_opt
           (fun entry -> not (String.starts_with ~prefix:"/" entry) || holds_nul entry)
           entries
       with
       | Some "" -> err "%s has an empty entry" key
       | Some entry when holds_nul entry -> err "%s has an entry with a NUL byte" key
       | Some _ -> err "%s entries must be absolute" key
       | None -> Ok entries) in
  (* A key is judged on its own line, so an unknown one is reported by that
     line's number and a duplicate is always a known key. *)
  let parse_line n line acc =
    let line = String.trim line in
    if line = "" || String.starts_with ~prefix:"#" line
    then Ok acc
    else
      match String.index_opt line '=' with
      | None -> err "line %d is not key=value" (n + 1)
      | Some i ->
        let key = String.trim (String.sub line 0 i) in
        let value = String.trim (String.sub line (i + 1) (String.length line - i - 1)) in
        if not (List.mem key keys)
        then err "line %d has an unknown key" (n + 1)
        else if List.mem_assoc key acc
        then err "duplicate key %S (line %d)" key (n + 1)
        else Ok ((key, value) :: acc) in
  let* entries =
    List.fold_left
      (fun acc (n, line) -> Result.bind acc (parse_line n line))
      (Ok [])
      (List.mapi (fun i l -> (i, l)) (String.split_on_char '\n' content)) in
  let* remote_root =
    match List.assoc_opt "remote_root" entries with
    | None -> err "missing required key \"remote_root\""
    | Some root -> absolute_path "remote_root" root in
  (* RFC effect-mode-stays-inside-the-keeper-root D3. Landlock only grants, so
     a granted root cannot be taken back below where it was given. A root that
     is the jail, holds it or lies inside it would hand the payload the whole
     jail or one Keeper's part of it; a jail under a system read root would
     let every payload read every Keeper's tokens from there. Each overlap is
     refused here, when the config is read. *)
  let overlaps_jail root =
    let root = lexical_path root in
    let jail = lexical_path remote_root in
    is_beneath ~ancestor:root ~path:jail || is_beneath ~ancestor:jail ~path:root
  in
  let* () =
    match List.find_opt overlaps_jail system_read_roots with
    | Some _ -> err "remote_root must not be, contain or lie inside a system read root"
    | None -> Ok ()
  in
  let env_allowlist =
    match List.assoc_opt "env_allowlist" entries with
    | None -> []
    | Some v ->
      String.split_on_char ',' v
      |> List.map String.trim
      |> List.filter (fun s -> s <> "") in
  let* payload_path =
    match List.assoc_opt "path" entries with
    | None -> Ok default_payload_path
    | Some value -> path_list "path" value in
  let* env_file =
    match List.assoc_opt "env_file" entries with
    | None -> Ok None
    | Some file -> Result.map Option.some (absolute_path "env_file" file) in
  let* scratch_root =
    match List.assoc_opt "scratch_root" entries with
    | None -> Ok Exec_ssh_protocol.default_scratch_root
    | Some root -> absolute_path "scratch_root" root in
  let granted_roots key =
    match List.assoc_opt key entries with
    | None -> Ok []
    | Some value ->
      let* roots = path_list key value in
      (match List.find_opt overlaps_jail roots with
       | Some _ -> err "%s must not name, contain or lie inside remote_root" key
       | None -> Ok roots)
  in
  let* read_roots = granted_roots "read_roots" in
  let* write_roots = granted_roots "write_roots" in
  (* RFC effect-mode-stays-inside-the-keeper-root D2. The Effect box opens the
     shared tmp to every payload, and a write root is every Keeper's to
     change. A granted root, or a program in [path], that lies under either
     is a place where one Keeper replaces what the next payload runs or
     reads with its own token. Refused here, when the config is read. *)
  let* () =
    match
      List.find_opt
        (beneath_any [ Exec_ssh_protocol.effect_shared_tmp ])
        (read_roots @ write_roots)
    with
    | Some _ -> err "read_roots and write_roots must not lie inside the shared tmp directory"
    | None -> Ok ()
  in
  let* () =
    match List.find_opt (beneath_any write_roots) read_roots with
    | Some _ -> err "read_roots must not lie inside a write_roots entry"
    | None -> Ok ()
  in
  (* RFC effect-mode-stays-inside-the-keeper-root D2. A program in [path] is
     run by every payload of the endpoint with its own token, so it may not
     lie under a write root, wherever that root lies: a system read root
     above it would otherwise take the entry for granted. The env file is
     read for every payload, so one kept where a payload can write would let
     it hand the next payload its own environment. Refused when the config is
     read, by the entry's number; the env file's place is the operator's, so
     its message names no path. *)
  let* () =
    match
      List.find_mapi
        (fun index entry -> if beneath_any write_roots entry then Some index else None)
        payload_path
    with
    | None -> Ok ()
    | Some index -> err "path entry %d lies under a write_roots entry" (index + 1)
  in
  let* () =
    match env_file with
    | None -> Ok ()
    | Some file ->
      let beneath_tmp = beneath_any [ Exec_ssh_protocol.effect_shared_tmp ] file in
      let beneath_write = beneath_any write_roots file in
      if beneath_tmp then err "env_file must not lie inside the shared tmp directory"
      else if beneath_write then err "env_file must not lie inside a write_roots entry"
      else Ok ()
  in
  (* RFC effect-mode-stays-inside-the-keeper-root D3. A program in [path] has
     to be readable and executable inside the Effect box, or every request
     fails with EACCES before it starts. Known here, when the config is read,
     and by the entry's number. *)
  let* () =
    let granted entry = beneath_any (system_read_roots @ read_roots) entry in
    match
      List.find_mapi (fun index entry -> if granted entry then None else Some index) payload_path
    with
    | None -> Ok ()
    | Some index ->
      err "path entry %d is not under a system read root or a read_roots entry" (index + 1)
  in
  Ok { remote_root; env_allowlist; payload_path; env_file; scratch_root; read_roots; write_roots }

let render config =
  let roots_line key = function
    | [] -> []
    | roots -> [ key ^ "=" ^ String.concat ":" roots ]
  in
  String.concat "\n"
    ([ "remote_root=" ^ config.remote_root
     ; "env_allowlist=" ^ String.concat "," config.env_allowlist
     ; "path=" ^ String.concat ":" config.payload_path
     ; "scratch_root=" ^ config.scratch_root
     ]
     @ (match config.env_file with
        | None -> []
        | Some path -> [ "env_file=" ^ path ])
     @ roots_line "read_roots" config.read_roots
     @ roots_line "write_roots" config.write_roots
     @ [ "" ])
