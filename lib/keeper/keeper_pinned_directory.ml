(* See keeper_pinned_directory.mli for module rationale. *)

open Result.Syntax
module Scope = Agent_core.Tool_contract.Resource_scope

type path = Eio.Fs.dir_ty Eio.Path.t

type identity =
  { device : int64
  ; inode : int64
  }

type t =
  { capability : path
  ; components : string list
  ; identity : identity
  ; native_chain : (string * identity) list
  }

let capability directory = directory.capability
let components directory = directory.components
let identity_of (stat : Eio.File.Stat.t) = { device = stat.dev; inode = stat.ino }

let equal_identity left right =
  Int64.equal left.device right.device && Int64.equal left.inode right.inode
;;

let rec split_leaf = function
  | [] -> None
  | [ leaf ] -> Some ([], leaf)
  | component :: rest ->
    Option.map (fun (parents, leaf) -> component :: parents, leaf) (split_leaf rest)
;;

(* {1 Holding directories open} *)

(* A directory opened with [Eio.Path.open_dir] is closed when its switch ends.
   eio_posix gives it no [Close] handler, so [Eio.Resource.close] raises
   "Operation not supported" there (macOS); only eio_linux accepts it. A refused
   preparation has to give its directories back long before the caller's switch
   ends. They are therefore opened under a switch of their own, which a daemon
   fiber of the caller's switch keeps alive until [drop] ends it. *)
let hold ~sw pin =
  let ready, resolve_ready = Eio.Promise.create () in
  let dropped, drop = Eio.Promise.create () in
  let closed, resolve_closed = Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Switch.run (fun held ->
      (* Registered before any directory is opened, so it runs after their
         release hooks: [closed] means every descriptor is closed. *)
      Eio.Switch.on_release held (fun () -> Eio.Promise.resolve resolve_closed ());
      Eio.Promise.resolve resolve_ready held;
      Eio.Promise.await dropped);
    `Stop_daemon);
  (* [Fiber.fork_daemon] runs the daemon up to its first suspension before it
     returns, so [ready] is already resolved here and the await returns at once.
     When [sw] is already cancelled it starts nothing, [ready] stays unresolved,
     and the await raises [Cancelled]: the caller runs under [sw], so its cancel
     context is cancelled too. *)
  let held = Eio.Promise.await ready in
  let close () =
    Eio.Cancel.protect (fun () ->
      Eio.Promise.resolve drop ();
      Eio.Promise.await closed)
  in
  match pin held with
  | Ok (Some _) as pinned -> pinned
  | (Ok None | Error _) as refused ->
    close ();
    refused
  | exception error ->
    let backtrace = Printexc.get_raw_backtrace () in
    close ();
    Printexc.raise_with_backtrace error backtrace
;;

let open_dir ~sw path : path = Eio.Path.open_dir ~sw path

let open_below ~sw root components =
  List.fold_left
    (fun parent component -> open_dir ~sw Eio.Path.(parent / component))
    root
    components
;;

let open_nearest ~sw root components =
  let rec descend parent opened = function
    | [] -> parent, List.rev opened, []
    | component :: rest as missing ->
      (match open_dir ~sw Eio.Path.(parent / component) with
       | child -> descend child (component :: opened) rest
       | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) ->
         parent, List.rev opened, missing)
  in
  descend root [] components
;;

(* {1 Which directory it is} *)

let identity_at path =
  let stat = Eio.Path.stat ~follow:true path in
  match stat.kind with
  | `Directory -> Ok (identity_of stat)
  | _ -> Error "prepared file parent is no longer a directory"
;;

let rec with_ancestors path =
  let parent = Filename.dirname path in
  if String.equal parent path then [ path ] else path :: with_ancestors parent
;;

let pin ~fs ~components capability =
  match Eio.Path.native capability with
  | None -> Ok None
  | Some native ->
    let* native_chain =
      Fs_compat.realpath native
      |> with_ancestors
      |> Masc_result_list.map (fun path ->
        let+ identity = identity_at Eio.Path.(fs / path) in
        path, identity)
    in
    let* identity = identity_at capability in
    (match native_chain with
     | (_, named) :: _ when equal_identity identity named ->
       Ok (Some { capability; components; identity; native_chain })
     | [] | _ :: _ ->
       Error "prepared file native parent differs from its pinned capability")
;;

let still_there ~fs ~root directory =
  let* held = identity_at directory.capability in
  let* named =
    List.fold_left
      (fun path component -> Eio.Path.(path / component))
      root
      directory.components
    |> identity_at
  in
  if not (equal_identity directory.identity held && equal_identity held named)
  then Error "prepared file parent binding changed before execution"
  else
    Masc_result_list.iter
      (fun (path, pinned) ->
         let* now = identity_at Eio.Path.(fs / path) in
         if equal_identity now pinned
         then Ok ()
         else Error "prepared file physical ancestry changed before execution")
      directory.native_chain
;;

let is_within ~ancestor directory =
  List.exists
    (fun (_, identity) -> equal_identity ancestor.identity identity)
    directory.native_chain
;;

(* {1 What a call claims in it} *)

let resource ~namespace key =
  Scope.identity ~namespace ~key
  |> Result.map_error (function
    | Scope.Empty_namespace | Scope.Empty_key -> "prepared file resource has no identity")
;;

let inode_key { device; inode } = Printf.sprintf "%Ld:%Ld" device inode
let directory_resource identity = resource ~namespace:"filesystem-directory" (inode_key identity)

let claim ~access ~occupied ~below =
  let* occupied = occupied in
  let+ ancestors =
    Masc_result_list.map (fun (_, identity) -> directory_resource identity) below
  in
  Scope.create ~access ~occupied ~ancestors
;;

let claim_entry ~access directory leaf =
  claim
    ~access
    ~occupied:
      (resource
         ~namespace:"filesystem-entry"
         (inode_key directory.identity ^ ":" ^ leaf))
    ~below:directory.native_chain
;;

let claim_object ~access directory stat =
  claim
    ~access
    ~occupied:(resource ~namespace:"filesystem-object" (inode_key (identity_of stat)))
    ~below:directory.native_chain
;;

let claim_creation directory =
  claim
    ~access:Scope.Write
    ~occupied:(directory_resource directory.identity)
    ~below:
      (List.filter
         (fun (_, identity) -> not (equal_identity identity directory.identity))
         directory.native_chain)
;;
