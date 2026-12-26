(* The call of a person's account, lent by the server to the processes of two
   Keepers of that person and refused to a Keeper of another. The records are
   real ones, made by the writers that make them. The server of today starts no
   process for a person's Keeper, so this program starts itself as one and
   passes the messages over its input and output.

   Access is published once per process, so there is one case. *)
open Authz_types
module Access = Runtime_account_access
module Account_call = Runtime_account_call
module Borrowing = Server_keeper_borrowing
module Lending = Server_keeper_lending
module Layout = Runtime_account_home_layout
module Wire = Keeper_process_lending_wire
module Zone = Authz_zone

let get render = function
  | Ok value -> value
  | Error error -> Alcotest.fail (render error)
;;

let id result = get Authz_id.error_to_string result
let body result = get Authz_body.error_to_string result

(* {1 The process of a Keeper}

   Its arguments are the turn it runs. A line of its input is a message of the
   server, or [release]. A line of its output is a message to the server, or
   what became of the turn. *)

let keeper_role = "--keeper"
let release = "release"
let ran = "ran on "
let refused = "refused: "

let run_turn ~keeper_name ~base_path ~owner ~keeper_id ~runtime_id ~account ~account_home =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs env#fs;
  (match
     Access.publish
       (Operator_keeper_process { base_path; keeper_name; person_runtimes = (fun () -> []) })
   with
   | Ok _ -> ()
   | Error error -> failwith (Access.publish_error_to_string error));
  let line text = Eio.Flow.copy_string (text ^ "\n") env#stdout in
  let borrowing =
    Borrowing.install ~sw ~say:(fun message ->
      line (Yojson.Safe.to_string (Wire.to_server_to_yojson message)))
  in
  let released, let_go = Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let input = Eio.Buf_read.of_flow ~max_size:1_000_000 env#stdin in
    while true do
      let text = Eio.Buf_read.line input in
      if String.equal text release
      then Eio.Promise.resolve let_go ()
      else
        Yojson.Safe.from_string text |> Wire.to_keeper_of_yojson |> get Fun.id
        |> Borrowing.receive borrowing
    done;
    `Stop_daemon);
  let provider_account_id = id (Provider_account_id.of_string account) in
  let request =
    Access.Keeper_turn
      { owner = id (User_id.of_string owner)
      ; keeper_id = id (Keeper_id.of_string keeper_id)
      ; channel = Channel.Autonomous
      ; stored_scope = Authorization_scope.all
      ; pat = Pat_binding.Not_pat
      ; runtime_id
      }
  in
  let sealed =
    Access.seal_person ~client:Runtime_official_account.Claude_code ~provider_account_id
      ~integration_id:(id (Integration_id.of_string "claude_code")) ~account_home
  in
  (match Access.authorize request sealed with
   | Error _ -> ()
   | Ok _ -> failwith "the account was given without a grant");
  match
    Account_call.call_in_turn_of_with_timeout ~turn:request ~clock:env#clock ~timeout_s:120.
      provider_account_id (fun call ->
        match Access.authorize ?grant:(Account_call.grant call) request sealed with
        | Error refusal -> line (refused ^ Access.refusal_to_string refusal)
        | Ok authorized ->
          line (ran ^ Runtime_official_account.home (Access.account authorized));
          Eio.Promise.await released)
  with
  | Acquired () -> ()
  | Account_busy _ -> line (refused ^ "busy")
  | Not_authorized refusal ->
    line (refused ^ Keeper_account_refusal.to_wire refusal)
;;

(* {1 The records} *)

let start_ms = 1_700_000_000_000
let workspace = id (Workspace_id.of_string "workspace-1")

type person =
  { owner : User_id.t
  ; account : Provider_account_id.t
  ; runtime : Runtime_id.t
  ; home : string
  }

let commit zone ~author ~kind body =
  let (_ : Zone.committed) =
    Zone.commit zone { Zone.author; kind; body } |> get Zone.error_detail
  in
  ()
;;

let person zone ~base_path ~name ~hex =
  let owner = id (User_id.of_string (String.make 32 hex)) in
  let invite_id = id (Invite_id.of_string ("invite-" ^ name)) in
  let namespace = id (Account_home_namespace.of_string ("ns-" ^ name)) in
  commit zone ~author:Authz_records.Author.Local_operator ~kind:Authz_record.Kind.Invite
    (body
       (Authz_invite_event.to_body
          (Issued
             { invite_id
             ; token_digest = Authz_invite_event.Token_digest.of_token ("token-" ^ name)
             ; expires_at_ms = start_ms + 3_600_000
             ; role = Admin
             })));
  commit zone ~author:(Authz_records.Author.Authenticated (Principal.Human owner))
    ~kind:Authz_record.Kind.Admission
    (body
       (Authz_admission_event.to_body
          { user_id = owner
          ; identity = get Authz_external_identity.error_to_string (Authz_external_identity.google ~sub:name)
          ; through = Invite invite_id
          ; membership = { workspace_id = workspace; account_home_namespace = namespace }
          }));
  let account = id (Provider_account_id.of_string ("account-" ^ name)) in
  Authz_provider_account.link zone ~user_id:owner ~provider_account_id:account
    ~integration_id:(id (Integration_id.of_string "claude_code"))
  |> get Authz_provider_account.error_to_string;
  let runtime = id (Runtime_id.of_string ("account-" ^ name ^ ".model")) in
  let (_ : Grant_id.t) =
    Authz_runtime.make zone ~user_id:owner ~provider_account_id:account ~runtime_id:runtime
      ~asked:{ model = "model"; effort = None; thinking = None }
      ~self_effects:Effect.(Set.of_list [ Read_state; Invoke_model; Use_tool ])
      ~draw:(fun () -> "grant-" ^ name)
    |> get Authz_write.error_detail
  in
  let runtime_root = Layout.person_runtime_root ~base_path ~namespace in
  Fs_compat.mkdir_p runtime_root;
  let home =
    Layout.home ~runtime_root Layout.Claude_home
      ~account_id:(Provider_account_id.to_string account)
    |> get Fun.id
  in
  Fs_compat.mkdir_p home;
  { owner; account; runtime; home }
;;

let keeper zone { owner; runtime; _ } name =
  let keeper_id = id (Keeper_id.of_string name) in
  Authz_keeper.make zone ~user_id:owner ~keeper_id
    ~turn_scope:
      { Authorization_scope.runtimes = Runtime_scope.all
      ; channels = Channel_scope.only (Channel.Set.of_list Channel.[ Autonomous; Direct ])
      ; allowed_effects = Effect_scope.all
      }
    ~draw:(fun () -> "policy-" ^ name)
    ~draw_engine_name:(fun () -> "kp-" ^ name)
  |> get Authz_keeper.error_detail;
  Authz_keeper.assign zone ~user_id:owner ~keeper_id ~runtime_id:runtime
  |> get Authz_keeper.error_detail
;;

(* {1 The case} *)

type child =
  { pid : int
  ; tell : string -> unit
  ; mutable heard : string list  (** What became of its turn, the last first. *)
  ; ended : unit Eio.Promise.t
  }

let this_program = Unix.realpath Sys.executable_name

(* [as_keeper] is the Keeper whose process it is, and [keeper_id] the one its
   turn says it is. *)
let start ~sw ~lending ~base_path ~as_keeper ~keeper_id { owner; runtime; account; home } =
  let keeper_name = "kp-" ^ as_keeper in
  let ours, its = Unix.(socketpair ~cloexec:true PF_UNIX SOCK_STREAM 0) in
  let pid =
    Unix.create_process this_program
      [| this_program; keeper_role; keeper_name; base_path; User_id.to_string owner; keeper_id
       ; Runtime_id.to_string runtime; Provider_account_id.to_string account; home
      |]
      its its Unix.stderr
  in
  Unix.close its;
  Unix.set_nonblock ours;
  let ours = Eio_unix.Net.import_socket_stream ~sw ~close_unix:true ours in
  let tell text = Eio.Flow.copy_string (text ^ "\n") ours in
  Server_keeper_process_paths.prepare ~base_path ~keeper_name;
  let ended, end_ = Eio.Promise.create () in
  let child = { pid; tell; heard = []; ended } in
  let process = Lending.process lending ~keeper_name in
  Lending.connected process ~say:(fun message ->
    tell (Yojson.Safe.to_string (Wire.to_keeper_to_yojson message)));
  Lending.said_hello process { held = []; wanted = []; standings = [] };
  Eio.Fiber.fork ~sw (fun () ->
    let lines = Eio.Buf_read.of_flow ~max_size:1_000_000 ours in
    let rec hear () =
      match Eio.Buf_read.line lines with
      | exception End_of_file -> ()
      | text when String.starts_with ~prefix:"[" text ->
        Yojson.Safe.from_string text |> Wire.to_server_of_yojson |> get Fun.id
        |> Lending.receive process;
        hear ()
      | text ->
        child.heard <- text :: child.heard;
        hear ()
    in
    hear ();
    ignore (Unix.waitpid [] pid : int * Unix.process_status);
    Lending.disconnected process;
    Lending.ended process;
    Eio.Promise.resolve end_ ());
  child
;;

let test () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs env#fs;
  let root = Unix.realpath (Filename.temp_dir "masc-account-lending" "") in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) @@ fun () ->
  let base_path = root ^ "/base" in
  Unix.mkdir base_path 0o700;
  let store_path = root ^ "/store/external.jsonl" and now_ms () = start_ms in
  let (_ : Authz_bootstrap.completed) =
    Authz_bootstrap.fresh_bootstrap
      { base_path
      ; config_dir = Some (root ^ "/config")
      ; external_store = store_path
      ; workspace_id = workspace
      ; now_ms
      }
    |> get Authz_bootstrap.error_to_string
  in
  let zone =
    Zone.open_at_start ~changes:None ~now_ms ~log_path:(Authz_log.path_of_base_path ~base_path)
      ~store_path
    |> get Zone.open_error_to_string
  in
  let alice = person zone ~base_path ~name:"alice" ~hex:'a' in
  let bob = person zone ~base_path ~name:"bob" ~hex:'b' in
  keeper zone alice "one";
  keeper zone alice "two";
  keeper zone bob "other";
  ignore
    (Access.publish
       (Multi_account { zone; base_path; now = (fun () -> Float.of_int start_ms /. 1000.) })
     |> get Access.publish_error_to_string
     : Access.published);
  let lending = Lending.start ~sw ~base_path in
  let start = start ~sw ~lending ~base_path in
  let await what holds =
    let rec wait () =
      if not (holds ())
      then (
        Eio.Time.sleep env#clock 0.02;
        wait ())
    in
    match Eio.Time.with_timeout env#clock 60. (fun () -> Ok (wait ())) with
    | Ok () -> ()
    | Error `Timeout -> Alcotest.failf "still waiting for %s" what
  in
  let on_its_account = [ ran ^ alice.home ] in
  let slot () = Llm_provider.Slot_scheduler.snapshot (Account_call.lend alice.account) in
  let one = start ~as_keeper:"one" ~keeper_id:"one" alice in
  await "the first Keeper's turn" (fun () -> one.heard = on_its_account);
  Alcotest.(check bool) "the server's own call of the account finds it taken" true
    (Account_call.one_call_of alice.account ~busy:() (fun _ -> Ok ()) = Error ());
  let two = start ~as_keeper:"two" ~keeper_id:"two" alice in
  await "the second Keeper to wait" (fun () -> (slot ()).queue_length = 1);
  (* It says it is the Keeper of the person whose account it wants. *)
  let other = start ~as_keeper:"other" ~keeper_id:"one" alice in
  await "the third to wait" (fun () -> (slot ()).queue_length = 2);
  Unix.kill one.pid Sys.sigkill;
  await "the second Keeper's turn" (fun () -> two.heard = on_its_account);
  Alcotest.(check (list string)) "the third waits on" [] other.heard;
  two.tell release;
  await "the answer to the third" (fun () -> other.heard <> []);
  Alcotest.(check bool) "nobody runs on the account of another person" true
    (List.for_all (String.starts_with ~prefix:refused) other.heard);
  (* The person is disabled while the call runs. *)
  let again = start ~as_keeper:"one" ~keeper_id:"one" alice in
  await "the first Keeper's next turn" (fun () -> again.heard = on_its_account);
  commit zone ~author:(Authz_records.Author.Authenticated (Principal.Human bob.owner))
    ~kind:Authz_record.Kind.Principal
    (body (Authz_principal_event.to_body (Disabled { user_id = alice.owner })));
  await "the running call to end" (fun () -> List.length again.heard = 2);
  Alcotest.(check string) "the turn lost the account"
    (refused ^ Keeper_account_refusal.(to_wire Owner_inactive))
    (List.hd again.heard);
  List.iter (fun { ended; _ } -> Eio.Promise.await ended) [ one; two; other; again ];
  Alcotest.(check int) "the account is free" 0 (slot ()).active
;;

let () =
  match Sys.argv with
  | [| _; role; keeper_name; base_path; owner; keeper_id; runtime_id; account; account_home |]
    when String.equal role keeper_role ->
    run_turn ~keeper_name ~base_path ~owner ~keeper_id ~runtime_id ~account ~account_home
  | _ ->
    Alcotest.run "a person's account lent to Keeper processes"
      [ "account", [ Alcotest.test_case "one call at a time, for its owner and as long as they may" `Quick test ] ]
;;
